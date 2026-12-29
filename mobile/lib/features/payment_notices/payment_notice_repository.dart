import 'dart:async';
import 'dart:convert';

import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../../core/config/supabase_config.dart';
import '../../core/database/app_database.dart';
import '../../core/database/saved_pages.dart';
import '../../core/security/cloud_session.dart';
import '../../core/services/cloud_error_text.dart';
import '../../core/sync/document_upload.dart';
import '../customer/data/customer_outbox.dart';

/// A customer's word that they paid. It moves no money: the store confirms it
/// by recording the payment under the notice's own id.
class PaymentNotice {
  const PaymentNotice({
    required this.id,
    required this.requestId,
    required this.businessCustomerId,
    required this.amount,
    required this.currencyCode,
    required this.paymentMethod,
    required this.createdAt,
    this.referenceNumber,
    this.note,
    this.hasReceipt = false,
    this.receiptFileId,
    this.status = 'pending',
    this.rejectReason,
    this.outboxId,
    this.sendError,
  });

  factory PaymentNotice.fromMap(Map<String, dynamic> map) => PaymentNotice(
    id: map['id'] as String,
    requestId: map['client_request_id'] as String,
    businessCustomerId: map['business_customer_id'] as String,
    amount: num.parse('${map['amount']}').toDouble(),
    currencyCode: '${map['currency_code']}'.toUpperCase(),
    paymentMethod: map['payment_method'] as String? ?? 'cash',
    createdAt: DateTime.parse(map['created_at'] as String).toLocal(),
    referenceNumber: map['reference_number'] as String?,
    note: map['note'] as String?,
    hasReceipt: map['has_receipt'] == true,
    receiptFileId: map['receipt_file_id'] as String?,
    status: map['status'] as String? ?? 'pending',
    rejectReason: map['reject_reason'] as String?,
  );

  /// One still in this device's outbox.
  factory PaymentNotice.fromOutbox(Map<String, dynamic> action) {
    final payload = jsonDecode(action['payload'] as String) as Map;
    return PaymentNotice(
      id: payload['target_id'] as String,
      requestId: payload['target_id'] as String,
      businessCustomerId: payload['business_customer_id'] as String,
      amount: num.parse('${payload['amount']}').toDouble(),
      currencyCode: payload['currency_code'] as String,
      paymentMethod: payload['payment_method'] as String,
      createdAt: DateTime.parse(action['created_at'] as String).toLocal(),
      referenceNumber: payload['reference_number'] as String?,
      note: payload['note'] as String?,
      hasReceipt: payload['image_path'] != null,
      status: action['status'] == 'failed' ? unsent : queued,
      outboxId: action['id'] as String,
      sendError: action['error'] as String?,
    );
  }

  static const queued = 'queued';
  static const unsent = 'unsent';

  final String id, requestId, businessCustomerId, currencyCode, paymentMethod;
  final double amount;
  final DateTime createdAt;
  final String? referenceNumber, note, receiptFileId, rejectReason;
  final bool hasReceipt;
  final String status;

  /// Set while something of it still waits on this device.
  final String? outboxId, sendError;

  bool get isPending => status == 'pending';

  String get methodLabel => switch (paymentMethod) {
    'bank_transfer' => 'تحويل',
    'cheque' => 'شيك',
    _ => 'نقدًا',
  };

  String get statusLabel => switch (status) {
    queued => 'بانتظار الإرسال',
    unsent => 'لم يُرسل',
    'confirmed' => 'أكّده المتجر',
    'rejected' => 'لم يقبله المتجر',
    _ => 'بانتظار تأكيد المتجر',
  };

  PaymentNotice waiting({required String outboxId, String? sendError}) =>
      PaymentNotice(
        id: id,
        requestId: requestId,
        businessCustomerId: businessCustomerId,
        amount: amount,
        currencyCode: currencyCode,
        paymentMethod: paymentMethod,
        createdAt: createdAt,
        referenceNumber: referenceNumber,
        note: note,
        hasReceipt: hasReceipt,
        receiptFileId: receiptFileId,
        status: status,
        rejectReason: rejectReason,
        outboxId: outboxId,
        sendError: sendError,
      );
}

/// A payment recorded for a notice on this device: kept, or refused by the
/// server and waiting under the customer's failed entries.
enum LocalPayment { saved, refused }

/// The notice reached the store, but its photo never will.
class ReceiptRefused implements Exception {
  const ReceiptRefused(this.message);
  final String message;
}

class PaymentNoticeRepository {
  PaymentNoticeRepository({SupabaseClient? client}) : _injected = client;

  final SupabaseClient? _injected;
  static const kind = 'payment_notice';
  static const _timeout = Duration(seconds: 15);

  /// Server words with an Arabic explanation, for both sides.
  static const known = {
    'too_many_pending_notices':
        'لديك 5 بلاغات بانتظار تأكيد المتجر. انتظر ردّه قبل إرسال بلاغ جديد.',
    'payment_notice_account_archived':
        'حسابك لدى هذا المتجر مؤرشف، فلا يستقبل بلاغات سداد.',
    'payment_notice_already_confirmed':
        'سُجلت هذه الدفعة من قبل، فلا يمكن رفض البلاغ.',
    'Currency not allowed': 'المتجر لا يتعامل بهذه العملة.',
    'Invalid amount': 'المبلغ غير صحيح.',
  };

  SupabaseClient? get _client =>
      _injected ??
      (SupabaseConfig.cloudReady ? Supabase.instance.client : null);

  /// Renews an expired session first: a notice is often opened from a
  /// notification, hours after the app was last used.
  Future<SupabaseClient> _open() async {
    final client = _client;
    if (client == null) throw CloudSessionRequired();
    if (_injected == null) await openCloudSession();
    requireCloudSession(client, AppDatabase.instance.accountId);
    return client;
  }

  // ---------- Customer ----------

  /// Saves the notice on this device; the outbox sends it when online.
  Future<void> submit({
    required String businessCustomerId,
    required String amount,
    required String currencyCode,
    required String paymentMethod,
    String? referenceNumber,
    String? note,
    String? imagePath,
  }) async {
    final store = AppDatabase.instance;
    final owner = store.accountId;
    if (owner == null) throw StateError('افتح حسابك أولًا');
    // The picker's file may be cleared by the system before it is sent.
    final kept = imagePath == null
        ? null
        : await store.persistAttachment(imagePath);
    var saved = false;
    try {
      await CustomerOutbox().enqueue(owner, {
        'kind': kind,
        'target_id': const Uuid().v4(),
        'business_customer_id': businessCustomerId,
        'amount': amount,
        'currency_code': currencyCode,
        'payment_method': paymentMethod,
        'reference_number': referenceNumber,
        'note': note,
        'image_path': kept,
      });
      saved = true;
    } finally {
      if (kept != null) await store.finishAttachmentSave(kept, saved: saved);
    }
  }

  /// Sends one queued notice, then its photo. Repeating it is harmless: the
  /// server knows the request id, and a photo already there is not sent again.
  static Future<void> send(
    SupabaseClient client,
    Map<String, dynamic> payload,
  ) async {
    final path = payload['image_path'] as String?;
    final id =
        await client
                .rpc(
                  'submit_payment_notice',
                  params: {
                    'p_client_request_id': payload['target_id'],
                    'p_business_customer_id': payload['business_customer_id'],
                    'p_amount': payload['amount'],
                    'p_currency_code': payload['currency_code'],
                    'p_payment_method': payload['payment_method'],
                    'p_reference_number': payload['reference_number'],
                    'p_note': payload['note'],
                    'p_has_receipt': path != null,
                  },
                )
                .timeout(const Duration(seconds: 8))
            as String;
    if (path == null) return;

    Future<bool> arrived() async {
      final row = await client
          .from('payment_notices')
          .select('receipt_file_id')
          .eq('id', id)
          .maybeSingle()
          .timeout(const Duration(seconds: 8));
      return row?['receipt_file_id'] != null;
    }

    if (await arrived()) return;
    try {
      await uploadDocument(
        client,
        entityType: kind,
        entityId: id,
        path: path,
      ).timeout(const Duration(seconds: 60));
    } catch (e) {
      final refusal = _receiptRefusal(e);
      if (refusal == null) rethrow;
      // Another send may have delivered it a moment ago.
      if (await arrived()) return;
      throw ReceiptRefused(refusal);
    }
  }

  /// Why the photo can never be stored, or null when trying again may help.
  static String? _receiptRefusal(Object error) {
    const arrivedWithout = 'وصل البلاغ إلى المتجر دون الصورة';
    if (error is StateError && error.message == 'attachment_file_missing') {
      return '$arrivedWithout: لم تعد الصورة على هذا الجهاز.';
    }
    if (error is FunctionException) {
      return switch (error.status) {
        402 => '$arrivedWithout: مساحة المرفقات لدى المتجر ممتلئة.',
        403 || 413 || 422 => '$arrivedWithout: لم يقبلها الخادم.',
        _ => null,
      };
    }
    return null;
  }

  static String sendErrorText(Object error) => cloudErrorText(
    error,
    known: known,
    fallback: 'لم يقبل الخادم البلاغ. راجع البيانات وأرسله من جديد.',
  );

  /// This account's notices to one store, newest first: what waits here and
  /// what the server last said. [refresh] asks the server first.
  Future<List<PaymentNotice>> mine(
    String businessCustomerId, {
    bool refresh = true,
  }) => _mine(businessCustomerId, refresh);

  /// The same for every store this account is linked to.
  Future<List<PaymentNotice>> mineAll({bool refresh = true}) =>
      _mine(null, refresh);

  Future<List<PaymentNotice>> _mine(
    String? businessCustomerId,
    bool refresh,
  ) async {
    final owner = AppDatabase.instance.accountId;
    if (owner == null) return const [];
    final key = 'payment_notices:mine:${businessCustomerId ?? 'all'}';
    var rows = SavedPages.rows((await SavedPages.read(key))?['rows']);
    if (refresh) {
      try {
        final client = await _open();
        PostgrestFilterBuilder<PostgrestList> query() {
          final all = client
              .from('payment_notices')
              .select()
              .eq('customer_user_id', owner);
          return businessCustomerId == null
              ? all
              : all.eq('business_customer_id', businessCustomerId);
        }

        // Those still waiting are read apart from the history, so an old one
        // is never pushed out of sight by newer, settled notices.
        final (waiting, latest) = await (
          query()
              .eq('status', 'pending')
              .order('created_at', ascending: false)
              .limit(200),
          query()
              .order('created_at', ascending: false)
              .limit(businessCustomerId == null ? 50 : 20),
        ).wait.timeout(_timeout);
        final seen = <Object?>{};
        rows = [
          for (final row in [...waiting, ...latest])
            if (seen.add(row['id'])) row,
        ];
        await SavedPages.write(owner, key, {'rows': rows});
      } catch (_) {
        // The saved answer stays.
      }
    }
    final local = <String, PaymentNotice>{};
    for (final action in await CustomerOutbox().list(owner)) {
      final payload = jsonDecode(action['payload'] as String) as Map;
      if (payload['kind'] != kind ||
          (businessCustomerId != null &&
              payload['business_customer_id'] != businessCustomerId)) {
        continue;
      }
      local[payload['target_id'] as String] = PaymentNotice.fromOutbox(action);
    }
    final sent = <PaymentNotice>[];
    for (final row in rows) {
      final notice = PaymentNotice.fromMap(row);
      final left = local.remove(notice.requestId);
      sent.add(
        left == null
            ? notice
            : notice.waiting(
                outboxId: left.outboxId!,
                sendError: left.sendError,
              ),
      );
    }
    return [...local.values, ...sent]
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  }

  // ---------- Store ----------

  /// Notices waiting for the store, newest first, without those this device
  /// has already recorded. [businessId] may be the local or the server id.
  Future<List<PaymentNotice>> waiting(String businessId) async {
    final store = AppDatabase.instance;
    final owner = store.accountId;
    if (owner == null || businessId.isEmpty) return const [];
    final serverId = await store.getServerId(businessId) ?? businessId;
    final key = 'payment_notices:store:$serverId';
    List<Map<String, dynamic>> rows;
    try {
      rows = await (await _open())
          .from('payment_notices')
          .select()
          .eq('business_id', serverId)
          .eq('status', 'pending')
          .order('created_at', ascending: false)
          .limit(200)
          .timeout(_timeout);
      await SavedPages.write(owner, key, {'rows': rows});
    } catch (_) {
      rows = SavedPages.rows((await SavedPages.read(key))?['rows']);
    }
    final local = await _localStatuses([
      for (final r in rows) r['id'] as String,
    ]);
    return [
      for (final row in rows)
        // One the server refused still waits for the store to act.
        if ((local[row['id']] ?? 'dead_letter') == 'dead_letter')
          PaymentNotice.fromMap(row),
    ];
  }

  /// Notices the store has answered, latest first.
  Future<List<PaymentNotice>> answered(String businessId) async {
    final store = AppDatabase.instance;
    final owner = store.accountId;
    if (owner == null || businessId.isEmpty) return const [];
    final serverId = await store.getServerId(businessId) ?? businessId;
    final key = 'payment_notices:answered:$serverId';
    List<Map<String, dynamic>> rows;
    try {
      rows = await (await _open())
          .from('payment_notices')
          .select()
          .eq('business_id', serverId)
          .neq('status', 'pending')
          .order('decided_at', ascending: false)
          .limit(100)
          .timeout(_timeout);
      await SavedPages.write(owner, key, {'rows': rows});
    } catch (_) {
      rows = SavedPages.rows((await SavedPages.read(key))?['rows']);
    }
    return rows.map(PaymentNotice.fromMap).toList();
  }

  /// One notice as the server has it now; null when it is not visible.
  Future<PaymentNotice?> byId(String id) async {
    final row = await (await _open())
        .from('payment_notices')
        .select()
        .eq('id', id)
        .maybeSingle()
        .timeout(_timeout);
    return row == null ? null : PaymentNotice.fromMap(row);
  }

  /// What became of the payment for [id] in this device's books; null when
  /// none was recorded here.
  Future<LocalPayment?> localPayment(String id) async {
    final status = (await _localStatuses([id]))[id];
    if (status == null) return null;
    return status == 'dead_letter' ? LocalPayment.refused : LocalPayment.saved;
  }

  Future<Map<String, String>> _localStatuses(List<String> ids) async {
    if (ids.isEmpty) return const {};
    final rows = await (await AppDatabase.instance.database).query(
      'local_ledger_entries',
      columns: ['client_request_id', 'sync_status'],
      where: 'client_request_id IN (${List.filled(ids.length, '?').join(',')})',
      whereArgs: ids,
    );
    return {
      for (final row in rows)
        row['client_request_id'] as String: '${row['sync_status']}',
    };
  }

  /// This device's id for the customer the server knows as [serverId].
  Future<String?> localCustomerId(String serverId) async {
    final db = await AppDatabase.instance.database;
    final rows = await db.rawQuery(
      'SELECT id FROM local_business_customers WHERE id = ? '
      'OR id IN (SELECT local_id FROM local_id_map WHERE server_id = ?) '
      'ORDER BY id = ? DESC LIMIT 1',
      [serverId, serverId, serverId],
    );
    return rows.isEmpty ? null : rows.single['id'] as String;
  }

  Future<void> reject(String id, String reason) async => (await _open())
      .rpc(
        'reject_payment_notice',
        params: {'p_notice_id': id, 'p_reason': reason.trim()},
      )
      .timeout(_timeout);

  /// A short-lived address of the receipt, or null when there is none yet.
  Future<String?> receiptUrl(PaymentNotice notice) async {
    if (notice.receiptFileId == null) return null;
    final client = await _open();
    final file = await client
        .from('files')
        .select('bucket_id,object_path')
        .eq('id', notice.receiptFileId!)
        .single()
        .timeout(_timeout);
    return client.storage
        .from(file['bucket_id'] as String)
        .createSignedUrl(file['object_path'] as String, 900)
        .timeout(_timeout);
  }
}
