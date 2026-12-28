import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'models/customer_summary_model.dart';
import 'customer_outbox.dart';
import 'customer_local_store.dart';
import '../../../core/services/cloud_error_text.dart';
import '../../../core/database/app_database.dart';
import '../../../core/config/env.dart';
import '../../../core/security/cloud_session.dart';
import '../../../core/sync/user_contact_bootstrap.dart';
import '../../payment_notices/payment_notice_repository.dart';
import '../../shop_requests/data/shop_local_store.dart';
import '../../shop_requests/data/shop_request_repository.dart';

/// طبقة بيانات شاشة العميل — قراءة مباشرة من عروض Supabase العامة المحمية بـ RLS
/// (`customer_business_summary`, `customer_link_requests`, `ledger_timeline`)
/// وأوامر العميل العامة (`respond_link_request`, `confirm_ledger_entry`).
///
/// ممنوع الابتلاع الصامت للأخطاء: كل فشل يُرمى برسالة عربية واضحة تعرضها الواجهة.
class CustomerPhoneVerificationRequired implements Exception {
  const CustomerPhoneVerificationRequired();
  @override
  String toString() =>
      'وثّق ملكية رقمك عبر استعادة الحساب برمز التحقق لإظهار حساباتك لدى البقالات.';
}

class CustomerReadSnapshot {
  const CustomerReadSnapshot({
    required this.customerId,
    required this.updatedAt,
    required this.summaries,
    required this.requests,
    required this.entries,
  });
  final String? customerId;
  final String updatedAt;
  final List<CustomerBusinessSummary> summaries;
  final List<CustomerLinkRequestModel> requests;
  final List<Map<String, dynamic>> entries;
}

class CustomerRepository {
  CustomerRepository({SupabaseClient? client}) : _injectedClient = client;
  final SupabaseClient? _injectedClient;
  final _outbox = CustomerOutbox();
  bool _flushing = false;

  /// How long one queued action may take to send. A slow connection needs
  /// more than a few seconds, and each action carries its own id, so a late
  /// answer after giving up is harmless: the same request is sent again.
  static const _sendTimeout = Duration(seconds: 20);

  /// Payment notices on their way, across every instance: several parts of the
  /// app send the same outbox, and two at once would each store the photo.
  static final _sendingNotices = <String>{};
  final local = CustomerLocalStore();

  /// Sync all relationships sequentially; navigation never waits for this.
  ///
  /// Ledgers the server describes differently from the stored copy come
  /// first, so on a connection that fails part-way what changed is already in.
  /// With [changedOnly] the others are not downloaded at all: the routine
  /// refresh then costs one small request while nothing has happened. A
  /// confirmation or a dispute decision changes no count or balance, so the
  /// caller still asks for everything when the server reports an event, and
  /// every so often.
  ///
  /// A ledger that fails does not hold back the others, unless the connection
  /// itself is gone; the first failure is thrown once the rest are done.
  Future<void> syncLocalLedgers(
    CustomerReadSnapshot home, {
    bool changedOnly = false,
  }) async {
    final owner = userId;
    if (owner == null) return;
    await local.saveHome(owner, home);
    final changed = <CustomerBusinessSummary>[];
    final same = <CustomerBusinessSummary>[];
    for (final summary in home.summaries) {
      (await local.ledgerMatches(owner, summary) ? same : changed).add(summary);
    }
    Object? firstError;
    StackTrace? firstStack;
    for (final summary in [...changed, if (!changedOnly) ...same]) {
      if (userId != owner) return;
      try {
        // Each completed ledger is atomic.
        final snapshot = await fetchCompleteLedger(
          businessCustomerId: summary.businessCustomerId,
          currency: summary.currencyCode,
        );
        if (userId != owner) return;
        await local.saveLedger(
          owner,
          snapshot,
          relationship: summary.businessCustomerId,
          currency: summary.currencyCode,
        );
      } catch (error, stack) {
        if (userId != owner ||
            error is CloudSessionRequired ||
            isNetworkError(error)) {
          rethrow;
        }
        debugPrint('[CustomerRead] ledger skipped: ${error.runtimeType}');
        firstError ??= error;
        firstStack ??= stack;
      }
    }
    if (firstError != null) Error.throwWithStackTrace(firstError, firstStack!);
  }

  Future<List<Map<String, dynamic>>> pendingActions() async =>
      userId == null ? [] : _outbox.list(userId!);

  Future<void> retryAction(String id) async {
    if (userId != null) await _outbox.retry(userId!, id);
  }

  /// Rewrites the description of an objection the server refused and sends
  /// it again.
  Future<void> reviseDispute(String id, String description) async {
    final owner = userId;
    if (owner == null) throw StateError('افتح حسابك أولًا');
    final text = description.trim();
    if (text.length < 5 || text.length > 2000) {
      throw ArgumentError('اكتب توضيحًا بين 5 و2000 حرف');
    }
    final action = (await _outbox.list(
      owner,
    )).where((row) => row['id'] == id).firstOrNull;
    if (action == null) return;
    final payload = Map<String, dynamic>.from(
      jsonDecode(action['payload'] as String) as Map,
    );
    if (payload['kind'] != 'dispute') return;
    await _outbox.revise(owner, id, {...payload, 'description': text});
  }

  /// Whether [error] means the request itself was refused, so sending it
  /// again unchanged can never succeed.
  static bool isFinalRefusal(String? error) =>
      error != null && error.startsWith(shortObjectionError);

  static const shortObjectionError = 'وصف الاعتراض قصير جدًا.';

  /// Removes a failed request from this device; nothing reached the server.
  Future<void> discardAction(String id) async {
    final owner = userId;
    if (owner == null) return;
    final action = (await _outbox.list(
      owner,
    )).where((row) => row['id'] == id && row['status'] == 'failed').firstOrNull;
    await _outbox.discard(owner, id);
    if (action != null) await _deleteImage(action['payload'] as String);
  }

  /// The photo of a payment notice is of no use once its request is gone.
  Future<void> _deleteImage(String payload) async {
    final path = (jsonDecode(payload) as Map)['image_path'];
    if (path is String) await AppDatabase.instance.deleteStoredAttachment(path);
  }

  Future<void> replyToDispute(String id, String message) async {
    final text = message.trim();
    if (text.isEmpty || text.length > 4000) {
      throw ArgumentError('اكتب رسالة بين 1 و4000 حرف');
    }
    await _enqueue({'kind': 'dispute_reply', 'target_id': id, 'message': text});
  }

  Future<void> flushOutbox() async {
    if (_flushing) return;
    final owner = userId;
    if (owner == null) return;
    try {
      _requireOnlineSession();
    } catch (_) {
      return;
    }
    _flushing = true;
    try {
      final pending = await _outbox.list(owner);
      final elapsed = Stopwatch()..start();
      // Store requests with an earlier message still here. Their later ones
      // wait for it; every other action goes on.
      final held = <Object?>{};
      var sent = 0;
      for (final action in pending) {
        final payload = Map<String, dynamic>.from(
          jsonDecode(action['payload'] as String) as Map,
        );
        final shop = payload['kind'] == ShopLocalStore.kind;
        final notice = payload['kind'] == PaymentNoticeRepository.kind;
        if (shop && held.contains(payload['request_id'])) continue;
        if (action['status'] != 'pending') {
          // Without its first message the request does not exist.
          if (shop && payload['business_customer_id'] != null) {
            held.add(payload['request_id']);
          }
          continue;
        }
        if (sent++ >= 50) return;
        if (elapsed.elapsed >= const Duration(seconds: 20)) return;
        if (userId != owner) return;
        final id = action['id'] as String;
        if (notice && !_sendingNotices.add(id)) continue;
        try {
          // Another sender may have finished it since the list was read.
          if (notice &&
              !(await _outbox.list(
                owner,
              )).any((row) => row['id'] == id && row['status'] == 'pending')) {
            continue;
          }
          if (shop) {
            await _sendShopMessage(payload);
          } else if (notice) {
            await PaymentNoticeRepository.send(_client, payload);
          } else {
            final result = await _client
                .rpc(
                  'submit_customer_action',
                  params: {'p_request_id': action['id'], 'p_payload': payload},
                )
                .timeout(_sendTimeout);
            if (result is! Map || result['completed'] != true) {
              throw StateError('لم يؤكد الخادم اكتمال الطلب');
            }
          }
          if (userId != owner) return;
          await _outbox.complete(owner, action['id'] as String);
          if (notice) await _deleteImage(action['payload'] as String);
        } on ReceiptRefused catch (e) {
          if (userId != owner) return;
          await _outbox.fail(owner, action['id'] as String, e.message);
        } on PostgrestException catch (e) {
          // Missing deployment, rate limits and auth errors remain retryable.
          if (userId != owner) return;
          if ((notice && e.code == '54000') ||
              [
                'P0001',
                '22023',
                '22P02',
                '23505',
                // A check constraint refuses the data itself; resending the same
                // request can never succeed, and waiting would hold back every
                // later request.
                '23514',
                '42501',
                '55000',
              ].contains(e.code)) {
            if (shop && payload['business_customer_id'] != null) {
              held.add(payload['request_id']);
            }
            await _outbox.fail(
              owner,
              action['id'] as String,
              shop
                  ? ShopRequestRepository.sendErrorText(e)
                  : notice
                  ? PaymentNoticeRepository.sendErrorText(e)
                  : friendlyError(e),
            );
            continue;
          }
          // Too many messages in one conversation says nothing of the rest.
          if (shop && e.code == '54000') {
            held.add(payload['request_id']);
            continue;
          }
          // A photo or notice that cannot go now holds nobody else back.
          if (notice) continue;
          return;
        } catch (_) {
          if (notice && userId == owner) continue;
          return; // Keep the same request id after uncertain delivery.
        } finally {
          if (notice) _sendingNotices.remove(id);
        }
      }
    } finally {
      _flushing = false;
    }
  }

  /// The first message of a request names the account and so creates it. The
  /// message id is fixed, which makes a repeated send harmless.
  Future<void> _sendShopMessage(Map<String, dynamic> payload) => _client
      .rpc(
        'send_shop_chat_message',
        params: {
          'p_request_id': payload['request_id'],
          'p_message_id': payload['target_id'],
          'p_workspace': 'customer',
          'p_body': payload['body'],
          'p_business_customer_id': payload['business_customer_id'],
          'p_reply_to': payload['reply_to'],
          'p_entry_id': (payload['entry'] as Map?)?['id'],
        },
      )
      .timeout(_sendTimeout);

  Future<void> discardShopRequest(String requestId) async {
    if (userId != null) await _outbox.discardShopRequest(userId!, requestId);
  }

  Future<void> _enqueue(Map<String, dynamic> payload) async {
    final owner = userId;
    if (owner == null) throw StateError('افتح حسابك أولًا');
    await _outbox.enqueue(owner, payload);
  }

  String? get userId => AppDatabase.instance.accountId;

  Future<CustomerReadSnapshot> fetchHomeSnapshot() => _fetchSnapshot('home');
  Future<CustomerReadSnapshot> fetchCompleteLedger({
    required String businessCustomerId,
    required String currency,
  }) => _fetchSnapshot(
    'ledger',
    businessCustomerId: businessCustomerId,
    currency: currency,
  );

  Future<CustomerReadSnapshot> _fetchSnapshot(
    String scope, {
    String? businessCustomerId,
    String? currency,
  }) async {
    _requireOnlineSession();
    final owner = userId;
    final elapsed = Stopwatch()..start();
    String? snapshotId;
    void checkAccount() {
      if (owner != userId) throw StateError('تغير الحساب أثناء تحميل البيانات');
      _requireOnlineSession();
    }

    try {
      final result = await _client
          .rpc(
            'begin_customer_read_snapshot',
            params: {
              'p_scope': scope,
              'p_business_customer_id': businessCustomerId,
              'p_currency_code': currency,
            },
          )
          .timeout(const Duration(seconds: 30));
      checkAccount();
      if (result is! Map ||
          result['snapshot_id'] is! String ||
          result['item_count'] is! num) {
        throw StateError('استجابة لقطة الحساب غير مكتملة');
      }
      snapshotId = result['snapshot_id'] as String;
      final count = (result['item_count'] as num).toInt();
      final items = <Map<String, dynamic>>[];
      var after = 0;
      while (items.length < count) {
        final response = await _client
            .rpc(
              'read_customer_read_snapshot',
              params: {
                'p_snapshot_id': snapshotId,
                'p_after': after,
                'p_limit': 250,
              },
            )
            .timeout(const Duration(seconds: 30));
        checkAccount();
        final page = List<Map<String, dynamic>>.from(response as List);
        if (page.isEmpty) {
          throw StateError('لم يكتمل تحميل الحساب. أعد المحاولة');
        }
        for (final item in page) {
          final ordinal = (item['ordinal'] as num).toInt();
          if (ordinal != after + 1) {
            throw StateError('ترتيب صفحات الحساب غير مكتمل');
          }
          after = ordinal;
          items.add(item);
        }
        if (items.length > count) {
          throw StateError('عدد عناصر الحساب غير متطابق');
        }
      }
      final metadata = Map<String, dynamic>.from(
        items.singleWhere((e) => e['kind'] == 'metadata')['payload'] as Map,
      );
      final summaries = items
          .where((e) => e['kind'] == 'summary')
          .map(
            (e) => CustomerBusinessSummary.fromMap(
              Map<String, dynamic>.from(e['payload'] as Map),
            ),
          )
          .toList();
      final entries = items
          .where((e) => e['kind'] == 'entry')
          .map((e) => Map<String, dynamic>.from(e['payload'] as Map))
          .toList();
      entries.sort((a, b) {
        final order = DateTime.parse(
          b['occurred_at'] as String,
        ).compareTo(DateTime.parse(a['occurred_at'] as String));
        return order != 0
            ? order
            : (b['id'] as String).compareTo(a['id'] as String);
      });
      final snapshot = CustomerReadSnapshot(
        customerId: metadata['customer_id'] as String?,
        updatedAt: metadata['updated_at'] as String,
        summaries: summaries,
        requests: items
            .where((e) => e['kind'] == 'request')
            .map(
              (e) => CustomerLinkRequestModel.fromMap(
                Map<String, dynamic>.from(e['payload'] as Map),
              ),
            )
            .toList(),
        entries: entries,
      );
      debugPrint(
        '[CustomerRead] $scope completed: ${items.length} items in '
        '${elapsed.elapsedMilliseconds}ms',
      );
      return snapshot;
    } catch (error) {
      debugPrint(
        '[CustomerRead] $scope deferred after ${elapsed.elapsedMilliseconds}ms: '
        '${error.runtimeType}',
      );
      rethrow;
    } finally {
      if (snapshotId != null && owner == userId) {
        // Cleanup is disposable and must not delay a completed financial read.
        unawaited(() async {
          try {
            await _client
                .rpc(
                  'release_customer_read_snapshot',
                  params: {'p_snapshot_id': snapshotId},
                )
                .timeout(const Duration(seconds: 5));
          } catch (_) {
            /* Expiry job removes abandoned snapshots. */
          }
        }());
      }
    }
  }

  void _requireOnlineSession() {
    final session = _client.auth.currentSession;
    if (!canUseCloudSession(session, userId)) {
      throw CloudSessionRequired(
        'بياناتك المحفوظة متاحة. اتصل بالإنترنت وسجّل الدخول لاستكمال التحديث أو إرسال العمليات.',
      );
    }
  }

  Future<void> refreshPhoneLinks() async {
    _requireOnlineSession();
    final user = _client.auth.currentUser;
    if ((user?.appMetadata['phone_verification_bypassed'] == true &&
            !EnvConfig.allowStagingUnverifiedPhoneLinks) ||
        user?.phoneConfirmedAt == null) {
      throw const CustomerPhoneVerificationRequired();
    }
    try {
      final response = await bootstrapUserContact(_client);
      if (response.data is! Map || response.data['customerId'] is! String) {
        throw StateError(
          'لم يؤكد الخادم ربط رقم الهاتف. ستتم إعادة المحاولة تلقائيًا.',
        );
      }
    } on FunctionException catch (e) {
      if (isNetworkError(e)) rethrow;
      if (e.status == 403 || e.status == 422) {
        throw const CustomerPhoneVerificationRequired();
      }
      if (e.status == 409) {
        throw Exception(
          'يوجد تعارض في ملكية الرقم أو سجل سابق. تواصل مع الدعم؛ لم تُدمج الحسابات تلقائيًا.',
        );
      }
      throw Exception(friendlyError(e));
    }
  }

  Future<List<Map<String, dynamic>>> fetchLedgerPage({
    required String businessCustomerId,
    required String currency,
    required int offset,
  }) async {
    _requireOnlineSession();
    if (offset < 0) throw ArgumentError.value(offset);
    final result = await _client
        .from('ledger_timeline')
        .select(
          'id,business_customer_id,entry_type,direction,amount,currency_code,description,occurred_at,confirmation_status,dispute_status,is_reversed,dispute_resolution_note,dispute_resolved_at',
        )
        .eq('business_customer_id', businessCustomerId)
        .eq('currency_code', currency)
        .order('occurred_at', ascending: false)
        .order('id', ascending: false)
        .range(offset, offset + 49)
        .timeout(const Duration(seconds: 15));
    return List<Map<String, dynamic>>.from(result);
  }

  SupabaseClient get _client => _injectedClient ?? Supabase.instance.client;

  /// ترجمة أخطاء PostgREST/الشبكة إلى رسائل عربية مفهومة للمستخدم
  String friendlyError(Object e) {
    final raw = e.toString();
    if (raw.contains('active dispute already exists')) {
      return 'لديك اعتراض سابق على هذه العملية. افتح «اعتراضاتي وردود المتاجر» لمتابعته.';
    }
    if (raw.contains('Dispute is already resolved')) {
      return 'تم إغلاق الاعتراض. حدّث الصفحة لعرض النتيجة؛ لم يُرسل الرد.';
    }
    if (raw.contains('Cannot dispute a reversed entry')) {
      return 'تم تصحيح هذه العملية وعكس أثرها. حدّث الكشف لمراجعة القيد التصحيحي.';
    }
    if (raw.contains('disputes_description_check') ||
        (raw.contains('23514') && raw.contains('disputes'))) {
      return '$shortObjectionError عدّله ليكون 5 أحرف على الأقل.';
    }
    if (raw.contains('Dispute not found')) {
      return 'لم نجد هذا الاعتراض. حدّث الصفحة للتحقق من حالته.';
    }
    if (raw.contains('Invalid dispute description')) {
      return 'اكتب سبب الاعتراض بوضوح (من 3 أحرف على الأقل).';
    }
    if (raw.contains('Not authorized or entry unavailable')) {
      return 'تغير ارتباط الحساب أو لم تعد العملية متاحة. حدّث بياناتك قبل إعادة المحاولة.';
    }
    if (e is TimeoutException) {
      return 'انتهت مهلة الاتصال. حدّث البيانات للتحقق من النتيجة قبل إعادة العملية.';
    }
    final msg = e.toString();
    if (msg.contains('PGRST202')) {
      return 'عقد غير متطابق مع الخادم — حدّث التطبيق أو تواصل مع الدعم';
    }
    if (msg.contains('42501')) {
      return 'ليست لديك صلاحية لتنفيذ هذه العملية';
    }
    if (msg.contains('42703')) {
      return 'البيانات غير متزامنة مع الخادم — أعد المحاولة بعد المزامنة';
    }
    if (msg.contains('SocketException') ||
        msg.contains('Failed host lookup') ||
        msg.contains('ClientException')) {
      return 'تعذر الاتصال بالخادم — تحقق من اتصالك بالإنترنت';
    }
    if (e is FunctionException) {
      return 'تعذر تنفيذ العملية على الخادم — حاول مرة أخرى';
    }
    // Only Arabic text is shown as is; server or framework text in English
    // gets a plain Arabic message instead.
    final text = switch (e) {
      PostgrestException(:final message) => message,
      StateError(:final message) => message,
      ArgumentError(:final message) => '${message ?? ''}',
      FormatException(:final message) => message,
      _ => msg,
    };
    if (RegExp(r'[\u0600-\u06FF]').hasMatch(text)) {
      return text.length > 180 ? '${text.substring(0, 180)}…' : text;
    }
    return 'تعذر إكمال الطلب الآن. حاول مرة أخرى بعد قليل.';
  }

  /// حل هوية العميل: سجل `customers` المرتبط بالمستخدم الحالي.
  /// يعيد null عند غياب السجل (حالة «لا حساب عميل مرتبط» وليست خطأً).
  Future<String?> resolveCustomerId() async {
    _requireOnlineSession();
    final user = _client.auth.currentUser;
    if (user == null) return null;
    try {
      final row = await _client
          .from('customers')
          .select('id')
          .eq('user_id', user.id)
          .maybeSingle()
          .timeout(const Duration(seconds: 15));
      return row?['id'] as String?;
    } catch (e) {
      throw Exception(friendlyError(e));
    }
  }

  /// الملخص المالي الحقيقي: صفوف المحلات المرتبطة مفصولة بالعملة.
  /// RLS على العرض تضمن أن العميل يرى روابطه `linked` فقط.
  Future<List<CustomerBusinessSummary>> fetchBusinessSummaries(
    String customerId,
  ) async => (await fetchHomeSnapshot()).summaries;
  Future<List<CustomerLinkRequestModel>> fetchPendingLinkRequests(
    String customerId,
  ) async => (await fetchHomeSnapshot()).requests;
  Future<List<CustomerPendingEntry>> fetchPendingEntries(
    String customerId,
  ) async => (await fetchHomeSnapshot()).entries
      .map(CustomerPendingEntry.fromMap)
      .toList();
  Future<void> respondLinkRequest({
    required String requestId,
    required bool accept,
  }) async {
    await _enqueue({'kind': 'link', 'target_id': requestId, 'accept': accept});
  }

  /// حفظ طلب التأكيد محليًا؛ لا يتغير التأكيد النهائي قبل قبول الخادم.
  Future<void> confirmEntry(String entryId) async {
    await _enqueue({'kind': 'confirm', 'target_id': entryId});
  }

  /// فتح اعتراض على قيد مالي. لا يغيّر القيد أو الرصيد؛ دورة الاعتراض
  /// وحلّه تتم عبر أوامر الخادم وسجل الأحداث غير القابل للمحو.
  Future<void> openDispute({
    required String entryId,
    required String reason,
    required String description,
  }) async {
    // Matches the server's check on disputes.description.
    final length = description.trim().length;
    if (length < 5 || length > 2000) {
      throw ArgumentError('اكتب توضيحًا بين 5 و2000 حرف');
    }
    await _enqueue({
      'kind': 'dispute',
      'target_id': entryId,
      'reason': reason,
      'description': description.trim(),
    });
  }
}
