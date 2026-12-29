import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/widgets.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../database/app_database.dart';
import '../security/cloud_session.dart';
import '../services/app_version_gate.dart';
import '../services/cloud_error_text.dart';
import 'routine_download.dart';
import 'sync_policy.dart';
export 'sync_policy.dart' show overpaymentPolicyKey;
import 'business_logo_upload.dart';
import 'document_upload.dart';

enum SyncState { idle, syncing, synced, offline, error }

/// تصنيف خطأ المزامنة: دائم (dead_letter فوراً) / مؤقت (backoff) / غامض.
enum SyncErrorClass { permanent, transient, unknown }

class SyncErrorClassification {
  final SyncErrorClass kind;
  final String message;
  final String? code;

  const SyncErrorClassification(this.kind, this.message, {this.code});
}

class SyncProgress {
  final SyncState state;
  final int pendingCount;
  final int failedCount;
  final int deadLetterCount;
  final String? lastMessage;
  final DateTime? lastSyncAt;
  final bool dataChanged;

  /// Creation time of the oldest command still waiting to reach the server.
  final DateTime? oldestUnsyncedAt;

  const SyncProgress({
    this.state = SyncState.idle,
    this.pendingCount = 0,
    this.failedCount = 0,
    this.deadLetterCount = 0,
    this.lastMessage,
    this.lastSyncAt,
    this.dataChanged = false,
    this.oldestUnsyncedAt,
  });

  /// Unsynced work this old exists only on this device and is at risk if the
  /// device is lost, so the merchant is warned prominently.
  static const Duration staleAfter = Duration(hours: 24);

  bool isStale(DateTime now) =>
      pendingCount > 0 &&
      oldestUnsyncedAt != null &&
      now.difference(oldestUnsyncedAt!) >= staleAfter;
}

/// How many times a command that refers to something the server does not have
/// (23503) is tried before it goes to review. A network or server outage has
/// no limit: see [syncAttemptLimit].
const int kMaxSyncAttempts = 8;

/// الحد الأقصى لمحاولات الأخطاء غامضة التصنيف (احتياطي).
const int kMaxUnknownErrorAttempts = 3;

/// تصنيف أخطاء المزامنة إلى دائم/مؤقت/غامض (خطة 05 — سادساً).
///
/// دائم: PGRST202 (دالة غير موجودة)، HTTP 4xx عدا 401 (جلسة)، errcodes 42501/22023/55000/23505،
/// ورسائل الحراسة المالية — dead_letter فوراً بلا إعادة آلية.
/// مؤقت: أخطاء الشبكة/المهلة/429/5xx/23503 (اعتمادية لم تُزامن) — backoff أسّي
/// بلا حد للمحاولات، عدا 23503 (انظر [syncAttemptLimit]).
/// غامض: أي خطأ آخر — يُعامل كمؤقت لكن يُحوَّل dead_letter بعد 3 محاولات.
SyncErrorClassification classifySyncError(Object error) {
  if (error is PostgrestException) {
    final code = error.code ?? '';
    final message = error.message;

    const permanentCodes = {
      'PGRST202', // الدالة غير موجودة — إعادة المحاولة لن تفيد
      '42501', // Not authorized
      '22023', // validation
      '55000', // state
      '23505', // unique_violation
      '23514', // check_violation (e.g. disabling a currency that has entries)
      'PLN01', // plan_limit_reached — waiting will not raise the limit
      '400', '403', '404', '409', '422',
    };
    // The session was not accepted (expired, or ended on the server). That
    // says nothing about the command: it waits for a renewed session.
    if (_isSessionCode(code)) {
      return SyncErrorClassification(
        SyncErrorClass.transient,
        message,
        code: code,
      );
    }
    if (permanentCodes.contains(code) ||
        // Sent with the code of a serialization failure (40001), which is
        // retried without a limit, but this refusal never changes.
        message.contains('Entry changed or already corrected')) {
      return SyncErrorClassification(
        SyncErrorClass.permanent,
        message,
        code: code,
      );
    }
    // 23503 foreign_key_violation: اعتمادية (عميل/قيد) لم تُزامن بعد — مؤقت
    if (code == '23503' || _isTemporaryServerCode(code)) {
      return SyncErrorClassification(
        SyncErrorClass.transient,
        message,
        code: code,
      );
    }
    if (_isPermanentGuardMessage(message)) {
      return SyncErrorClassification(
        SyncErrorClass.permanent,
        message,
        code: code,
      );
    }
    return SyncErrorClassification(SyncErrorClass.unknown, message, code: code);
  }

  if (error is FunctionException) {
    final status = error.status;
    final message = error.toString();
    {
      // 401: the session was not accepted, not the command.
      if (status == 401 || status == 408 || status == 429 || status >= 500) {
        return SyncErrorClassification(
          SyncErrorClass.transient,
          message,
          code: '$status',
        );
      }
      if (status >= 400 && status < 500) {
        return SyncErrorClassification(
          SyncErrorClass.permanent,
          message,
          code: '$status',
        );
      }
    }
    return SyncErrorClassification(SyncErrorClass.unknown, message);
  }

  if (error is AuthException) {
    // انتهاء الجلسة: عميل supabase_flutter يجددها تلقائياً — مؤقت
    return SyncErrorClassification(
      SyncErrorClass.transient,
      error.message,
      code: error.statusCode,
    );
  }

  final text = error.toString();
  if (error is SocketException ||
      error is TimeoutException ||
      error is HandshakeException) {
    return SyncErrorClassification(SyncErrorClass.transient, text);
  }

  // The file store answered the upload itself with a status.
  final uploadStatus = RegExp(
    r'attachment_upload_(\d{3})',
  ).firstMatch(text)?.group(1);
  if (uploadStatus != null && _isTemporaryServerCode(uploadStatus)) {
    return SyncErrorClassification(
      SyncErrorClass.transient,
      text,
      code: uploadStatus,
    );
  }

  if (text.startsWith('unknown_command:') || _isPermanentGuardMessage(text)) {
    return SyncErrorClassification(SyncErrorClass.permanent, text);
  }
  if (_isNetworkErrorText(text)) {
    return SyncErrorClassification(SyncErrorClass.transient, text);
  }
  return SyncErrorClassification(SyncErrorClass.unknown, text);
}

bool _isNetworkErrorText(String text) =>
    text.contains('SocketException') ||
    text.contains('TimeoutException') ||
    text.contains('HandshakeException') ||
    text.contains('ClientException') ||
    text.contains('Connection refused') ||
    text.contains('Network is unreachable');

/// How many failures of this kind a command may collect before it needs the
/// merchant's review, or null when waiting is always the right answer.
///
/// An unreachable or overloaded server says nothing about the entry itself, so
/// a debt recorded during a long outage must stay in the balance and keep
/// waiting. The other limits stop a command that can never succeed from
/// holding back the rest of its customer's entries forever.
int? syncAttemptLimit(SyncErrorClassification error) => switch (error.kind) {
  SyncErrorClass.permanent => 1,
  SyncErrorClass.unknown => kMaxUnknownErrorAttempts,
  SyncErrorClass.transient => error.code == '23503' ? kMaxSyncAttempts : null,
};

/// Whether a stored failure was only the network or the server being away.
bool _wasOutage(String? code, String? message) => code == null || code.isEmpty
    ? _isNetworkErrorText(message ?? '')
    : _isTemporaryServerCode(code);

/// Errors that say the server is briefly unavailable, not that it refused the
/// command, so the command is retried with backoff instead of being sent to
/// review after a few attempts.
///
/// - HTTP statuses: a gateway or proxy answered without a PostgREST error
///   body (timeouts, rate limits and every 5xx), or the session was not
///   accepted (401 and PostgREST's JWT errors).
/// - PGRST000-003: PostgREST could not reach the database or timed out.
/// - Postgres classes 08 (connection) and 53 (insufficient resources),
///   serialization failure, deadlock, statement timeout and shutdown.
bool _isTemporaryServerCode(String code) {
  const exact = {
    '401', '408', '429', //
    ..._sessionCodes,
    'PGRST000', 'PGRST001', 'PGRST002', 'PGRST003',
    '40001', '40P01', '57014', '57P01', '57P02', '57P03',
  };
  return exact.contains(code) ||
      (code.length == 3 && code.startsWith('5')) ||
      (code.length == 5 && (code.startsWith('08') || code.startsWith('53')));
}

/// What the server answers when it does not accept the session itself: HTTP
/// 401 from a gateway or a function, and PostgREST's JWT errors.
const _sessionCodes = {'PGRST301', 'PGRST302', 'PGRST303'};

bool _isSessionCode(String code) =>
    code == '401' || _sessionCodes.contains(code);

/// رسائل الحراسة المالية/التخويلية في الباكند = فشل دائم لا تفيد معه إعادة الإرسال.
bool _isPermanentGuardMessage(String message) {
  const patterns = [
    'Credit limit exceeded',
    'Payment exceeds current balance',
    'Entry already reversed',
    'Entry is already cancelled',
    'Discount cannot exceed the outstanding debit balance',
    'would push the customer balance below zero',
    'Not authorized',
    'not a member',
    'invalid input syntax',
    'violates check constraint',
  ];
  for (final pattern in patterns) {
    if (message.contains(pattern)) return true;
  }
  return false;
}

/// محرك المزامنة الذاتية في الخلفية (Background Synchronization Engine)
///
/// دورة حياة الطابور: pending → syncing → (نجاح: تسوية المعرّف + حذف)
/// أو (خطأ مؤقت: failed + backoff أسّي 1د→30د حتى ينجح، ويُرسل فورًا عند
/// عودة الشبكة أو الضغط على المزامنة)
/// أو (خطأ دائم: dead_letter فوراً بلا حذف صامت).
class SyncEngine with WidgetsBindingObserver {
  SyncEngine._()
    : _injectedClient = null,
      _isOnline = null,
      _now = DateTime.now,
      _commandTimeoutOverride = null,
      _snapshotPageTimeoutOverride = null;

  @visibleForTesting
  SyncEngine.forTesting({
    required SupabaseClient client,
    required Future<bool> Function() isOnline,
    DateTime Function()? now,
    Duration? commandTimeout,
    Duration? snapshotPageTimeout,
  }) : _injectedClient = client,
       _isOnline = isOnline,
       _now = now ?? DateTime.now,
       _commandTimeoutOverride = commandTimeout,
       _snapshotPageTimeoutOverride = snapshotPageTimeout;

  /// How long one queued command may take before it counts as a temporary
  /// failure. Without a limit, a request stuck on a weak network holds up
  /// every other command. Giving up is safe: each command carries its request
  /// id, so the server returns the same result if it already applied it.
  static const Duration kCommandTimeout = Duration(seconds: 45);

  /// Commands that send a file or build a document get longer.
  static const Duration kLongCommandTimeout = Duration(minutes: 3);

  final Duration? _commandTimeoutOverride;

  /// Page sizes for downloading a snapshot, tried in this order. A page that
  /// does not arrive in time on a slow connection is asked for again smaller,
  /// from the same place, instead of the whole download starting over; the
  /// size that worked is kept for the pages after it.
  static const List<int> kSnapshotPageSizes = [500, 150, 50];

  /// How long the first attempt at a page may take. Each smaller attempt gets
  /// this much longer.
  static const Duration kSnapshotPageTimeout = Duration(seconds: 20);

  final Duration? _snapshotPageTimeoutOverride;

  Duration _timeoutFor(String commandType) =>
      _commandTimeoutOverride ??
      (const {
            'upload_attachment',
            'upload_business_logo',
            'generate_statement',
          }.contains(commandType)
          ? kLongCommandTimeout
          : kCommandTimeout);

  final SupabaseClient? _injectedClient;
  final Future<bool> Function()? _isOnline;
  final DateTime Function() _now;
  SupabaseClient get _client => _injectedClient ?? Supabase.instance.client;
  static final SyncEngine instance = SyncEngine._();

  static const _uuid = Uuid();
  static final _random = Random();

  final _progressController = StreamController<SyncProgress>.broadcast();
  Stream<SyncProgress> get progressStream => _progressController.stream;
  SyncProgress? _latestProgress;
  SyncProgress? get latestProgress => _latestProgress;

  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  Timer? _periodicTimer;
  bool _isProcessing = false;

  /// A sync is running now, and whatever is queued may still be sent by it.
  bool get isBusy => _isProcessing;
  bool _syncRequested = false;
  bool _retryNowRequested = false;
  bool _paused = false;
  Completer<void>? _drained;

  /// How many commands in a row may fail because the network or the server
  /// is away before the rest of the round is left for the next one. On a weak
  /// network each further command would wait out its whole time limit, and
  /// the app would show "syncing" for minutes. One failure alone does not
  /// stop the round: a single slow command must not hold the others back.
  static const int kOutagesBeforeStop = 2;

  /// The last round stopped early because the server could not be reached.
  bool _stoppedByOutage = false;

  Future<void> pauseAndDrain() async {
    _paused = true;
    // Asked for during the sync being stopped; it is not run again after it.
    final wanted = _syncRequested;
    _syncRequested = false;
    _retryNowRequested = false;
    await _drained?.future;
    _latestProgress = null;
    // The schedule belongs to its account, so the next one starts afresh. The
    // same account comes through here every few minutes and keeps its own.
    _routinePull.interrupted(wanted: wanted);
  }

  void resume() {
    _paused = false;
  }

  DateTime? _lastSyncAt;

  /// How often the periodic timer looks for queued work to send. Checking is
  /// a local query; nothing goes over the network unless a command is due.
  static const Duration kPeriodicTick = Duration(seconds: 30);

  /// How often the periodic timer downloads account updates. Opening the
  /// app, the network coming back, saving, and tapping sync still download
  /// at once; only the background refresh while the app sits open waits.
  static const Duration kPeriodicPullInterval = Duration(minutes: 3);

  /// The same while the server announces every ledger change as it happens.
  static const Duration kLivePullInterval = Duration(minutes: 10);

  /// Since when the server announces an account's changes to this phone, or
  /// null while it does not. Set by whoever holds the live connection.
  DateTime? Function(String owner)? liveSince;

  /// The currency catalog rarely changes, so it is refreshed this often.
  static const Duration kCurrencyCatalogRefresh = Duration(hours: 6);
  static const String _currencyCatalogPulledAtKey =
      'currency_catalog_pulled_at';

  /// Dispute ids per conversation request, kept short enough for the URL.
  static const int _disputeMessageBatch = 50;

  /// Counts downloads from their start, successful or not, so a failing
  /// server is not asked again on every periodic tick.
  final _routinePull = RoutineDownload(
    usual: kPeriodicPullInterval,
    whileLive: kLivePullInterval,
  );

  /// Periodic work runs only while the app is on screen.
  bool _inForeground = true;

  /// بدء الاستماع لشبكة الإنترنت والمزامنة الدورية
  void init() {
    WidgetsBinding.instance.addObserver(this);
    _connectivitySub = Connectivity().onConnectivityChanged.listen((results) {
      final isOnline = results.any((r) => r != ConnectivityResult.none);
      if (isOnline) {
        debugPrint(
          '[SyncEngine] Network restored. Triggering automatic sync...',
        );
        triggerSync(retryNow: true);
      } else {
        _notify(SyncState.offline, 'لا يوجد اتصال بالإنترنت (العمل محلياً)');
      }
    });

    // كل 30 ثانية: إرسال ما استحق من الطابور فقط؛ السحب الكامل كل 3 دقائق
    // (عناصر backoff/dead_letter لا تُرسل في كل جولة)
    _periodicTimer = Timer.periodic(kPeriodicTick, (_) {
      unawaited(runPeriodicTick());
    });
  }

  /// One periodic tick: sends due commands, and downloads updates only when
  /// the last download is older than [kPeriodicPullInterval], or than
  /// [kLivePullInterval] while the server announces changes.
  @visibleForTesting
  Future<bool> runPeriodicTick() async {
    if (!_inForeground) return false;
    final owner = AppDatabase.instance.accountId;
    final pullDue =
        owner == null ||
        _routinePull.due(owner, _now(), liveSince: liveSince?.call(owner));
    return triggerSync(pull: pullDue);
  }

  void dispose() {
    _paused = true;
    _syncRequested = false;
    WidgetsBinding.instance.removeObserver(this);
    _connectivitySub?.cancel();
    _periodicTimer?.cancel();
    _progressController.close();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _inForeground =
        state == AppLifecycleState.resumed ||
        state == AppLifecycleState.inactive;
    // The network may have come back while the app was in the background.
    if (state == AppLifecycleState.resumed) triggerSync(retryNow: true);
  }

  Future<void> _notify(
    SyncState state,
    String? message, {
    bool dataChanged = false,
  }) async {
    final accountId = AppDatabase.instance.accountId;
    if (accountId == null || _progressController.isClosed) return;
    Map<String, int> counts;
    DateTime? oldestUnsyncedAt;
    try {
      counts = await AppDatabase.instance.getMutationStatusCounts();
      oldestUnsyncedAt = await AppDatabase.instance
          .getOldestUnsyncedMutationAt();
    } catch (error) {
      // Reporting a sync failure must never throw a second unhandled error
      // when sign-out or account switching closes the cache concurrently.
      debugPrint('[SyncEngine] Progress unavailable: $error');
      return;
    }
    if (AppDatabase.instance.accountId != accountId ||
        _progressController.isClosed) {
      return;
    }
    final progress = SyncProgress(
      state: state,
      pendingCount:
          (counts['pending'] ?? 0) +
          (counts['syncing'] ?? 0) +
          (counts['failed'] ?? 0),
      failedCount: counts['failed'] ?? 0,
      deadLetterCount: counts['dead_letter'] ?? 0,
      lastMessage: message,
      lastSyncAt: _lastSyncAt,
      dataChanged: dataChanged,
      oldestUnsyncedAt: oldestUnsyncedAt,
    );
    _latestProgress = progress;
    _progressController.add(progress);
  }

  /// Returns true only after all required data pulls and pending work succeed.
  ///
  /// With [pull] false only due queued commands are sent, and nothing at all
  /// happens when none is due. Updates are still downloaded afterwards if a
  /// command reached the server, so the cached balances follow it.
  ///
  /// With [retryNow] commands still waiting out a temporary failure are sent
  /// too. Used when the merchant asks for a sync and when the network returns:
  /// a wait of up to half an hour makes no sense then.
  Future<bool> triggerSync({bool pull = true, bool retryNow = false}) async {
    // Whoever asks may know of a change that is not announced again. Should
    // this request end early, the next periodic download must not wait long.
    if (pull) _routinePull.outdated();
    if (_paused) return false;
    if (_isProcessing) {
      // A save during a pull must not wait for the next periodic timer.
      // A send-only tick has nothing to add to the sync already running.
      if (pull) _syncRequested = true;
      if (retryNow) _syncRequested = _retryNowRequested = true;
      return false;
    }
    if (_client.auth.currentSession == null) {
      return false;
    }
    if (AppDatabase.instance.accountId != _client.auth.currentUser?.id) {
      return false;
    }
    if (AppVersionGate.instance.syncBlocked) {
      // A build the server no longer accepts keeps recording on the device;
      // what it queues goes out after the update. Said as often as updates
      // are normally downloaded, not on every send-only timer tick.
      // The app may stay open for days: ask again here (the gate spaces the
      // reads), so a build refused by mistake is let through without a restart.
      unawaited(AppVersionGate.instance.refresh());
      if (pull || retryNow) {
        _routinePull.started(AppDatabase.instance.accountId!, _now());
        await _notify(SyncState.error, AppVersionGate.syncBlockedMessage);
      }
      return false;
    }
    final syncAccountId = AppDatabase.instance.accountId!;
    var sent = 0;
    _syncRequested = false;
    _retryNowRequested = false;
    _isProcessing = true;
    _drained = Completer<void>();

    try {
      if (!pull &&
          (await AppDatabase.instance.getDueMutations(
            DateTime.now(),
            includeWaiting: retryNow,
          )).isEmpty) {
        return false;
      }
      final isOnline = _isOnline != null
          ? await _isOnline()
          : (await Connectivity().checkConnectivity()).any(
              (r) => r != ConnectivityResult.none,
            );
      if (!isOnline) {
        await _notify(
          SyncState.offline,
          'لا يوجد اتصال بالإنترنت (العمل محلياً)',
        );
        return false;
      }

      // An offline-expired access token is recoverable with the securely
      // persisted refresh token. Retry when connectivity returns rather than
      // requiring a password for every offline interval.
      if (_client.auth.currentSession?.isExpired == true) {
        await _client.auth.refreshSession().timeout(
          const Duration(seconds: 15),
        );
      }
      requireCloudSession(_client, syncAccountId);
      assertSyncAccount(
        expected: syncAccountId,
        current: AppDatabase.instance.accountId,
      );

      if (pull) await _recoverDeploymentFailures(syncAccountId);
      final pendingCount = await AppDatabase.instance
          .getPendingMutationsCount();
      if (pendingCount > 0) {
        await _notify(
          SyncState.syncing,
          'جاري مزامنة $pendingCount عملية معلقة...',
        );
      } else {
        await _notify(SyncState.syncing, 'جاري جلب تحديثات الحساب...');
      }

      // 1. معالجة العمليات غير المرسلة في الطابور (Push Queue)
      sent = await _processPendingMutations(syncAccountId, retryNow: retryNow);
      if (_paused) return false;
      if (_stoppedByOutage) {
        // Downloading would only wait out its own time limits as well.
        await _notify(
          SyncState.offline,
          'الاتصال ضعيف الآن. بياناتك محفوظة على الهاتف وستُرسل تلقائيًا.',
          // Commands sent before the stop changed what the screens show.
          dataChanged: sent > 0,
        );
        return false;
      }

      // 2. سحب البيانات المحدثة من السحابة (Pull Updates)
      final pulled = pull || sent > 0;
      if (pulled) {
        requireCloudSession(_client, syncAccountId);
        assertSyncAccount(
          expected: syncAccountId,
          current: AppDatabase.instance.accountId,
        );
        _routinePull.started(syncAccountId, _now());
        await _pullRemoteUpdates(syncAccountId);
        if (_paused) return false;
        _routinePull.completed();
      }

      final remaining = await AppDatabase.instance.getPendingMutationsCount();
      final deadLetter = await AppDatabase.instance.getDeadLetterCount();
      requireCloudSession(_client, syncAccountId);
      assertSyncAccount(
        expected: syncAccountId,
        current: AppDatabase.instance.accountId,
      );
      if (remaining == 0 && deadLetter == 0) {
        if (pulled) _lastSyncAt = _now();
        await _notify(
          SyncState.synced,
          'تمت المزامنة بنجاح وكل البيانات موثقة',
        );
        return true;
      } else if (deadLetter > 0) {
        await _notify(SyncState.error, '$deadLetter عملية تحتاج مراجعة');
      } else {
        await _notify(SyncState.idle, '$remaining عمليات متبقية');
      }
      return false;
    } catch (e) {
      debugPrint('[SyncEngine] Sync error: $e');
      if (isNetworkError(e)) {
        // Connected to a network that leads nowhere is still offline. When
        // commands did get through, the connection is slow, not absent.
        await _notify(
          SyncState.offline,
          sent > 0
              ? 'الاتصال ضعيف: أُرسلت عملياتك، وتُنزَّل التحديثات تلقائيًا عند تحسّنه'
              : 'لا يوجد اتصال بالإنترنت (العمل محلياً)',
        );
        return false;
      }
      if (e is CloudSessionRequired) {
        // The token ran out during the run and renews by itself; nothing was
        // refused and nothing needs the merchant's attention.
        await _notify(
          SyncState.idle,
          'تُجدَّد جلسة الدخول وتُستكمل المزامنة تلقائيًا',
        );
        return false;
      }
      final classification = classifySyncError(e);
      final message = e is AuthException
          ? 'انتهت جلسة الدخول. افتح حسابك وأعد المحاولة.'
          : classification.kind == SyncErrorClass.transient
          ? 'تعذر الاتصال حاليًا. بياناتك محفوظة محليًا وستُعاد المحاولة تلقائيًا.'
          : 'تعذرت المزامنة. راجع حالة العمليات المعلقة وحاول مجددًا.';
      await _notify(SyncState.error, message);
      return false;
    } finally {
      _isProcessing = false;
      _drained?.complete();
      _drained = null;
      final rerun = _syncRequested;
      final rerunRetryNow = _retryNowRequested;
      _syncRequested = false;
      _retryNowRequested = false;
      if (rerun &&
          !_paused &&
          AppDatabase.instance.accountId == syncAccountId) {
        unawaited(triggerSync(retryNow: rerunRetryNow));
      }
    }
  }

  // ==================== Push: إرسال الأوامر المعلقة ====================

  Future<void> _recoverDeploymentFailures(String owner) async {
    final store = AppDatabase.instance;
    final db = await store.database;
    final candidates = await db.rawQuery(
      '''SELECT q.id FROM offline_mutations_queue q
      WHERE q.status='dead_letter' AND (
        (q.command_type='add_dispute_message' AND q.last_error_code='PGRST202') OR
        (q.command_type='update_business_profile' AND q.last_error_code='42501'
          AND q.last_error LIKE '%permission denied for table businesses%'))
      AND NOT EXISTS(SELECT 1 FROM local_sync_state s
        WHERE s.key='contract-repair-20261022:'||q.client_request_id) LIMIT 1''',
    );
    if (candidates.isEmpty) return;
    try {
      final result = await _client
          .rpc('client_sync_contract')
          .timeout(const Duration(seconds: 8));
      requireCloudSession(_client, owner);
      assertSyncAccount(expected: owner, current: store.accountId);
      if (result is Map &&
          result['version'] == '20261022-profile-disputes-v1') {
        await store.recoverDeploymentContractFailures();
      }
    } catch (error) {
      // Keep durable failures visible until the server confirms deployment.
      debugPrint(
        '[SyncEngine] Contract recovery deferred: ${error.runtimeType}',
      );
    }
  }

  /// Sends due commands in order; returns how many the server accepted.
  Future<int> _processPendingMutations(
    String syncAccountId, {
    bool retryNow = false,
  }) async {
    final client = _client;
    _stoppedByOutage = false;
    if (!canUseCloudSession(client.auth.currentSession, syncAccountId)) {
      return 0;
    }
    var sent = 0;
    var outagesInARow = 0;

    final db = AppDatabase.instance;

    // استرجاع العناصر العالقة في syncing بعد إغلاق مفاجئ سابق
    await db.recoverStuckSyncingMutations();

    final mutations = await db.getDueMutations(
      DateTime.now(),
      includeWaiting: retryNow,
    );

    for (final snapshot in mutations) {
      if (_paused) return sent;
      // Earlier commands may have rewritten this command's payload or blocked
      // it. Never dispatch a stale in-memory snapshot of the queue.
      final mutation = await db.getMutationByClientRequestId(
        snapshot['client_request_id'] as String,
      );
      if (mutation == null ||
          !['pending', 'failed'].contains(mutation['status'])) {
        continue;
      }
      requireCloudSession(_client, syncAccountId);
      assertSyncAccount(
        expected: syncAccountId,
        current: AppDatabase.instance.accountId,
      );
      final String clientRequestId = mutation['client_request_id'];
      final String commandType = mutation['command_type'];
      final int attemptCount =
          (mutation['attempt_count'] as num?)?.toInt() ?? 0;
      Map<String, dynamic> payload =
          jsonDecode(mutation['payload_json']) as Map<String, dynamic>;
      payload = await db.resolveMutationReferences(payload);
      if (commandType == 'mutate_customer_profile' &&
          payload['p_action'] == 'archive' &&
          await db.hasEarlierCustomerWork(
            payload['p_business_customer_id'] as String,
            (mutation['id'] as num).toInt(),
          )) {
        continue;
      }

      // قاعدة الاعتمادية: لا يُرسل أمر قبل نجاح الأمر الذي يعتمد عليه
      final dependsOn = mutation['depends_on_client_request_id'] as String?;
      if (dependsOn != null && dependsOn.isNotEmpty) {
        if (await db.hasMutation(dependsOn)) continue;
      }

      // حارس إضافي: أي معرّف محلي (cust-*/entry-*) غير مُسوَّى في الحمولة
      // يعني أن الاعتمادية لم تُزامن بعد — يُؤجَّل الإرسال لهذه الجولة
      if (await _hasUnresolvedLocalIds(payload)) continue;

      // One customer's entries are sent in the order they were recorded; a
      // later entry waits while an earlier one is still retrying.
      if (isSentInCustomerOrder(commandType) &&
          await db.hasEarlierUnsentEntryForCustomer(
            clientRequestId,
            (mutation['id'] as num).toInt(),
          )) {
        continue;
      }

      if (isFinancialSyncCommand(commandType) &&
          await db.hasEarlierUnsentCurrencyChange(
            (mutation['id'] as num).toInt(),
          )) {
        continue;
      }

      // The merchant may have cancelled this command since it was read.
      if (!await db.markMutationSyncing(clientRequestId)) continue;

      try {
        if (commandType == 'customer_directory' ||
            commandType == 'pending_directory' ||
            commandType == 'add_business_customer') {
          payload['requestId'] = clientRequestId;
        }
        if (commandType == 'mutate_customer_profile') {
          payload['p_request_id'] = clientRequestId;
        }
        if (commandType == 'apply_customer_discount') {
          payload = withDiscountDate(payload, mutation['created_at']);
        }
        if (commandType == 'create_business') {
          payload['p_request_id'] = clientRequestId;
        }
        if (commandType == 'generate_statement') {
          // A retry after a lost response must return the same statement.
          payload['clientRequestId'] = clientRequestId;
        }
        if (commandType == 'upload_business_logo') {
          payload['requestId'] = clientRequestId;
        }
        if (commandType == 'update_business_currencies_idempotent') {
          payload['p_request_id'] = clientRequestId;
        }
        final serverEntityId = await _dispatchCommand(
          client,
          commandType,
          payload,
        ).timeout(_timeoutFor(commandType));
        requireCloudSession(_client, syncAccountId);
        assertSyncAccount(
          expected: syncAccountId,
          current: AppDatabase.instance.accountId,
        );
        await _reconcileSuccess(mutation, serverEntityId);
        sent++;
        outagesInARow = 0;
      } catch (error) {
        // A session that ran out while the command was on its way says
        // nothing about the command: the run ends and it is sent again.
        if (error is SyncAccountChanged ||
            error is AuthException ||
            error is CloudSessionRequired) {
          rethrow;
        }
        final classification = classifySyncError(error);
        final limit = syncAttemptLimit(classification);
        // Sent before its turn: failing again so soon proves nothing new, so
        // tapping sync repeatedly never uses up a command's attempts.
        final scheduledRetry = DateTime.tryParse(
          mutation['next_retry_at'] as String? ?? '',
        );
        final waiting =
            scheduledRetry != null && scheduledRetry.isAfter(DateTime.now());
        // Attempts spent on an outage do not count toward a limit.
        final restart =
            limit != null &&
            _wasOutage(
              mutation['last_error_code'] as String?,
              mutation['last_error'] as String?,
            );
        final newAttemptCount = restart
            ? 1
            : waiting
            ? attemptCount
            : attemptCount + 1;
        debugPrint(
          '[SyncEngine] Mutation $clientRequestId failed '
          '(${classification.kind.name}, code=${classification.code}): '
          '${classification.message}',
        );

        if (limit != null && newAttemptCount >= limit) {
          await db.markMutationDeadLetter(
            clientRequestId,
            attemptCount: newAttemptCount,
            error: classification.message,
            errorCode: classification.code,
          );
          if (commandType == 'update_business_currencies_idempotent') {
            await db.rollbackRejectedBusinessCurrencies(
              payload['p_business_id'] as String,
              jsonEncode(payload['p_additional_currencies']),
              payload['previous'] as String,
            );
          }
        } else {
          await db.markMutationFailed(
            clientRequestId,
            attemptCount: newAttemptCount,
            error: classification.message,
            errorCode: classification.code,
            nextRetryAt: waiting && !restart
                ? scheduledRetry
                : computeNextRetryAt(
                    newAttemptCount,
                    // Nothing reached the server: only the connection can
                    // have changed, so it is worth trying again soon.
                    maxMinutes:
                        (classification.code ?? '').isEmpty &&
                            _isNetworkErrorText(classification.message)
                        ? kOutageRetryMinutes
                        : 30,
                  ),
          );
        }
        // A missing reference (23503) and a session that was not accepted are
        // answers from the server, not signs of a weak network.
        final outage =
            classification.kind == SyncErrorClass.transient &&
            classification.code != '23503' &&
            !_isSessionCode(classification.code ?? '');
        outagesInARow = outage ? outagesInARow + 1 : 0;
        if (outagesInARow >= kOutagesBeforeStop) {
          _stoppedByOutage = true;
          return sent;
        }
      }
    }
    return sent;
  }

  /// The longest wait after a command that never reached the server (a
  /// timeout or a dropped connection). A weak signal can improve without the
  /// phone reporting any change, and a recorded debt must not then sit for
  /// half an hour. A server that answered with an error keeps the long wait.
  static const int kOutageRetryMinutes = 2;

  /// Backoff أسّي: 2^(attempt-1) دقيقة بحد أقصى 30 دقيقة مع jitter ±20%
  /// (1د، 2د، 4د، 8د، 16د، 30د...) — نفس نمط الباكند للإشعارات.
  @visibleForTesting
  static DateTime computeNextRetryAt(
    int attemptCount, {
    DateTime? now,
    int maxMinutes = 30,
  }) {
    final exponent = (attemptCount - 1).clamp(0, 10);
    final baseMinutes = min(maxMinutes, 1 << exponent);
    final jitterFactor = 0.8 + _random.nextDouble() * 0.4;
    final delayMs = (baseMinutes * 60 * 1000 * jitterFactor).round();
    return (now ?? DateTime.now()).add(Duration(milliseconds: delayMs));
  }

  /// فحص وجود معرّفات محلية غير مُسوَّاة في الحمولة (اعتمادية ضمنية).
  Future<bool> _hasUnresolvedLocalIds(Map<String, dynamic> payload) async {
    for (final item in payload.entries) {
      // هذا معرّف مرجعي للتسوية بعد نجاح إنشاء العميل، وليس FK يُرسل للخادم.
      if (item.key == 'localCustomerId') continue;
      final value = item.value;
      if (value is String &&
          (value.startsWith('cust-') ||
              value.startsWith('entry-') ||
              value.startsWith('biz-'))) {
        final serverId = await AppDatabase.instance.getServerId(value);
        if (serverId == null) return true;
      }
    }
    return false;
  }

  /// توجيه الأمر إلى RPC العام أو Edge Function حسب العقد الموحد.
  /// يعيد معرّف الكيان الخادمي عند توفره (لتسوية المعرّفات).
  Future<String?> _dispatchCommand(
    SupabaseClient client,
    String commandType,
    Map<String, dynamic> payload,
  ) async {
    switch (commandType) {
      case 'update_business_currencies_idempotent':
        final saved = await client.rpc(
          'update_business_currencies_idempotent',
          params: {
            'p_business_id': payload['p_business_id'],
            'p_additional_currencies': payload['p_additional_currencies'],
            'p_request_id': payload['p_request_id'],
          },
        );
        if (saved is! List) throw StateError('currency_update_unconfirmed');
        return payload['p_business_id'] as String;
      case 'mutate_customer_profile':
        final result = await client.rpc(
          'mutate_customer_profile',
          params: payload,
        );
        if (result is! Map ||
            (result['updated'] != true &&
                result['archived'] != true &&
                result['restored'] != true)) {
          throw StateError('لم يؤكد الخادم تعديل العميل');
        }
        return payload['p_business_customer_id'] as String;
      case 'create_business':
        // Upgrade queued legacy commands to the same receipt contract.
        final profile =
            payload['p_profile'] ??
            {
              'name': payload['p_name'],
              'business_type': payload['p_business_type'],
              'currency_code': payload['p_currency_code'],
              'additional_currencies': payload['p_additional_currencies'] ?? [],
              'country_code': payload['p_country_code'] ?? 'YE',
              'city': payload['p_city'],
              'address': payload['p_address'],
            };
        final result = await client.rpc(
          'create_business_idempotent',
          params: {
            'p_request_id': payload['p_request_id'],
            'p_profile': profile,
          },
        );
        if (result is! String ||
            !RegExp(
              r'^[0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$',
            ).hasMatch(result)) {
          throw StateError('لم يؤكد الخادم إنشاء النشاط');
        }
        return result as String?;
      case 'upload_business_logo':
        final businessId = payload['businessId'] as String;
        final logo = await uploadBusinessLogo(
          client,
          businessId: businessId,
          requestId: payload['requestId'] as String,
          bytes: base64Decode(payload['bytes'] as String),
          extension: payload['extension'] as String? ?? 'jpg',
        );
        // The bucket is public: a replaced logo must not stay reachable.
        unawaited(
          removeReplacedLogos(client, businessId: businessId, keep: logo),
        );
        return logo;

      case 'create_ledger_entry':
        // المرفقات تسلك مسار upload_sessions بعد المزامنة (قرار 19) —
        // تُسقط من الحمولة دفاعاً عن الحمولات القديمة أيضاً
        final cleanPayload = Map<String, dynamic>.from(payload)
          ..remove('p_attachment_path');
        final result = await client.rpc(
          'create_ledger_entry',
          params: cleanPayload,
        );
        return result as String?;

      case 'apply_customer_discount':
        final result = await client.rpc(
          'apply_customer_discount',
          params: payload,
        );
        return result as String?;

      case 'reverse_ledger_entry':
        // توحيد اسم المعامل: p_entry_id (توافق مع الحمولات القديمة)
        final cleanPayload = Map<String, dynamic>.from(payload);
        if (cleanPayload.containsKey('p_original_entry_id') &&
            !cleanPayload.containsKey('p_entry_id')) {
          cleanPayload['p_entry_id'] = cleanPayload.remove(
            'p_original_entry_id',
          );
        }
        final result = await client.rpc(
          'reverse_ledger_entry',
          params: cleanPayload,
        );
        return result as String?;

      case amendEntryCommand:
        final result = await client.rpc('amend_ledger_entry', params: payload);
        if (result is! Map ||
            result['replacement_id'] is! String ||
            result['reversal_id'] is! String) {
          throw StateError('لم يؤكد الخادم حفظ تعديل القيد.');
        }
        return jsonEncode(result);

      case 'confirm_ledger_entry':
        await client.rpc('confirm_ledger_entry', params: payload);
        return null;

      case 'open_dispute':
        final result = await client.rpc('open_dispute', params: payload);
        return result as String?;

      case 'resolve_dispute':
        final result = await client.rpc('resolve_dispute', params: payload);
        if (payload['p_resolution'] != 'rejected' &&
            (result is! String ||
                !RegExp(
                  r'^[0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$',
                ).hasMatch(result))) {
          throw StateError('لم يؤكد الخادم حفظ التصحيح المالي للاعتراض.');
        }
        return result as String?;

      case 'add_dispute_message':
        final result = await client.rpc(
          'add_dispute_message',
          params: {
            'p_dispute_id': payload['p_dispute_id'],
            'p_message': payload['p_message'],
            'p_client_request_id': payload['p_client_request_id'],
            'p_sender_workspace': payload['p_sender_workspace'] ?? 'merchant',
          },
        );
        if (result is! String ||
            !RegExp(
              r'^[0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$',
            ).hasMatch(result)) {
          throw StateError('لم يؤكد الخادم حفظ رد الاعتراض.');
        }
        return result;

      case 'add_business_customer':
      case 'pending_directory':
      case 'customer_directory':
        // إضافة العميل عبر Edge Function customer-directory (قرار 4):
        // تطبيع E164 + إنشاء customers + تشفير الهاتف + ربط العلاقة ذرّياً
        final response = await client.functions.invoke(
          'customer-directory',
          body: payload,
        );
        final data = response.data;
        if (data is Map &&
            data['businessCustomerId'] is String &&
            (data['businessCustomerId'] as String).isNotEmpty) {
          return jsonEncode({
            'id': data['businessCustomerId'],
            'alreadyExisted': data['alreadyExisted'] == true,
          });
        }
        throw StateError(
          'لم يؤكد الخادم إنشاء العميل. سيبقى الطلب محفوظًا للمراجعة.',
        );

      case 'generate_statement':
        final statementId = await client.rpc(
          'create_statement',
          params: {
            'p_scope': 'business_customer',
            'p_business_customer_id': payload['businessCustomerId'],
            'p_period_from': payload['periodFrom'],
            'p_period_to': payload['periodTo'],
            'p_currency_code': payload['currencyCode'],
            if (payload['clientRequestId'] != null)
              'p_client_request_id': payload['clientRequestId'],
          },
        );
        final response = await client.functions.invoke(
          'generate-statement',
          body: {'statementId': statementId},
        );
        final data = response.data;
        if (data is Map && data['statementId'] != null) {
          return data['statementId'].toString();
        }
        return statementId?.toString();

      case 'upload_attachment':
        final localPath = payload['localPath']?.toString();
        final entityId = payload['entityId']?.toString();
        final filename = payload['filename']?.toString();
        final mimeType = payload['mimeType']?.toString();
        if (localPath == null ||
            entityId == null ||
            filename == null ||
            mimeType == null) {
          throw StateError('invalid_attachment_payload');
        }
        return uploadDocument(
          client,
          entityType: 'ledger_entry',
          entityId: entityId,
          path: localPath,
          filename: filename,
          mimeType: mimeType,
        );

      case 'update_business_profile':
        final businessId = payload['businessId']?.toString();
        if (businessId == null || businessId.isEmpty) {
          throw StateError('missing_business_id');
        }
        // Old device queues include updated_at, which is server-owned and
        // deliberately has no authenticated column UPDATE grant.
        const editable = {
          'name',
          'business_type',
          'country_code',
          'city',
          'address',
          'contact_phone_display',
          'timezone',
        };
        final values = <String, dynamic>{
          for (final key in editable)
            if (payload.containsKey(key)) key: payload[key],
        };
        if (values.isEmpty) throw StateError('empty_business_profile');
        final updated = await client
            .from('businesses')
            .update(values)
            .eq('id', businessId)
            .select('id')
            .maybeSingle();
        if (updated?['id'] != businessId) {
          throw const PostgrestException(
            message: 'Business update not authorized or unavailable',
            code: '42501',
          );
        }
        return businessId;

      default:
        throw StateError('unknown_command:$commandType');
    }
  }

  /// بعد نجاح الإرسال: تسوية المعرّفات المحلية + حذف الأمر من الطابور.
  Future<void> _reconcileSuccess(
    Map<String, dynamic> mutation,
    String? serverEntityId,
  ) async {
    final db = AppDatabase.instance;
    final String clientRequestId = mutation['client_request_id'];
    final String commandType = mutation['command_type'];
    final String? localRefId = mutation['local_ref_id'] as String?;
    if (commandType == 'mutate_customer_profile' && localRefId != null) {
      await db.completeCustomerProfileMutation(clientRequestId, localRefId);
      return;
    }
    if (commandType == amendEntryCommand) {
      final payload = jsonDecode(mutation['payload_json'] as String) as Map;
      final posted = jsonDecode(serverEntityId!) as Map;
      await db.completeEntryAmendment(
        clientRequestId: clientRequestId,
        reversalRequestId: payload['p_reversal_request_id'] as String,
        replacementServerId: posted['replacement_id'] as String,
        reversalServerId: posted['reversal_id'] as String,
      );
      return;
    }
    if (commandType == disputeDecisionCommand) {
      final payload = jsonDecode(mutation['payload_json'] as String) as Map;
      await db.completeDisputeDecision(
        clientRequestId: clientRequestId,
        resolution: payload['p_resolution'] as String,
        serverEntryId: serverEntityId,
      );
      return;
    }

    if (commandType == 'create_business') {
      if (serverEntityId != null && localRefId != null) {
        await db.reconcileBusinessId(
          localId: localRefId,
          serverId: serverEntityId,
        );
      }
    } else if (isCustomerCreationCommand(commandType)) {
      if (serverEntityId != null && localRefId != null) {
        final customer = jsonDecode(serverEntityId) as Map;
        await db.reconcileCustomerId(
          localId: localRefId,
          serverId: customer['id'] as String,
          alreadyExisted: customer['alreadyExisted'] == true,
        );
      }
    } else if (commandType == 'create_ledger_entry' ||
        commandType == 'apply_customer_discount' ||
        commandType == 'reverse_ledger_entry') {
      if (serverEntityId != null && localRefId != null) {
        await db.reconcileEntryId(
          localId: localRefId,
          serverId: serverEntityId,
        );
      } else {
        await db.markLedgerEntrySynced(clientRequestId);
      }
    } else if (commandType == 'upload_business_logo' &&
        serverEntityId != null &&
        localRefId != null) {
      final local = await db.database;
      await local.update(
        'local_businesses',
        {'logo_path': serverEntityId},
        where: 'id=?',
        whereArgs: [localRefId],
      );
    } else if (commandType == 'add_dispute_message' && serverEntityId != null) {
      await db.reconcileDisputeMessage(clientRequestId, serverEntityId);
    }

    // نجحت العملية -> إزالة من الطابور (الأوامر المعتمدة تتحرر تلقائياً)
    await db.removeMutation(clientRequestId);
  }

  // ==================== Pull: سحب البيانات من السحابة ====================

  Future<void> _pullRemoteUpdates(String syncAccountId) async {
    final client = _client;
    requireCloudSession(client, syncAccountId);
    final user = client.auth.currentUser;
    if (user == null) throw StateError('انتهت الجلسة أثناء جلب البيانات.');

    try {
      if (await _currencyCatalogDue()) {
        final currencyRows = await collectAllPages<Map<String, dynamic>>(
          fetchPage: (from, to) async => await client
              .from('currencies')
              .select('code,name,symbol,decimal_scale,is_active,updated_at')
              .eq('is_active', true)
              .order('code')
              .range(from, to)
              .timeout(const Duration(seconds: 15)),
        );
        await AppDatabase.instance.upsertCurrencies(
          currencyRows.map((row) => Map<String, dynamic>.from(row)).toList(),
        );
        assertSyncAccount(
          expected: syncAccountId,
          current: AppDatabase.instance.accountId,
        );
        await AppDatabase.instance.setSyncStateValue(
          _currencyCatalogPulledAtKey,
          _now().toUtc().toIso8601String(),
        );
      }

      // 1. سحب بيانات المحلات التي ينتمي إليها المستخدم
      if (_paused) return;
      final memberBusinesses = await collectAllPages<Map<String, dynamic>>(
        fetchPage: (from, to) async => await client
            .from('business_members')
            .select('businesses(*)')
            .eq('user_id', user.id)
            .eq('status', 'active')
            .order('business_id')
            .range(from, to)
            .timeout(const Duration(seconds: 15)),
      );

      Object? storeError;
      StackTrace? storeStack;
      for (final row in memberBusinesses) {
        if (_paused) return;
        try {
          requireCloudSession(_client, syncAccountId);
          assertSyncAccount(
            expected: syncAccountId,
            current: AppDatabase.instance.accountId,
          );
          final b = row['businesses'] as Map<String, dynamic>?;
          if (b == null) {
            throw StateError('تعذر جلب بيانات نشاط مرتبط بالحساب.');
          }

          final businessId = b['id'] as String;
          await AppDatabase.instance.saveBusiness({
            'id': businessId,
            'owner_user_id': b['owner_user_id'],
            'name': b['name'],
            'business_type': b['business_type'],
            'currency_code': b['currency_code'] ?? 'YER',
            'additional_currencies': jsonEncode(
              (b['additional_currencies'] as List?)
                      ?.map((e) => e.toString().toUpperCase())
                      .toList() ??
                  const [],
            ),
            'country_code': b['country_code'] ?? 'YE',
            'city': b['city'],
            // Written whole (replace): a column left out here is wiped locally
            // and the next profile save would push that blank to the server.
            'address': b['address'],
            'timezone': b['timezone'] ?? 'Asia/Aden',
            'contact_phone': b['contact_phone_display'],
            'logo_path': b['logo_path'],
            'is_active': 1,
            'created_at': b['created_at'],
          });

          await _pullOverpaymentPolicy(client, businessId);

          // Apply one financial snapshot atomically, then hydrate private contacts and disputes.
          await _pullMerchantSnapshot(client, businessId, syncAccountId);
          if (_paused) return;
          await _pullDisputes(client, businessId);
          if (_paused) return;
          await _pullCustomerContacts(client, businessId, syncAccountId);
        } catch (error, stack) {
          // A lost connection or session fails every store alike. Anything
          // else is this store's own: the others are still downloaded, and
          // the run is reported as failed once they are.
          if (error is SyncAccountChanged ||
              error is CloudSessionRequired ||
              error is AuthException ||
              isNetworkError(error)) {
            rethrow;
          }
          debugPrint('[SyncEngine] Store pull failed: $error');
          storeError ??= error;
          storeStack ??= stack;
        }
      }
      try {
        await AppDatabase.instance.pruneOrphanAttachments();
      } catch (e) {
        debugPrint('[SyncEngine] Attachment cleanup skipped: $e');
      }
      if (storeError != null) {
        Error.throwWithStackTrace(storeError, storeStack!);
      }
    } catch (e) {
      debugPrint('[SyncEngine] Pull update error: $e');
      rethrow;
    }
  }

  /// Whether the server can leave unchanged customers and balances out of a
  /// snapshot. Turned off for the rest of the session the first time the
  /// server turns out not to support it.
  bool _serverSendsChangesOnly = true;

  /// Whether the server can send a large store in parts. Turned off the same way.
  bool _serverSendsParts = true;

  /// Changes-only snapshots trust the cached customers and balances, so a
  /// complete set is still requested this often to correct any drift.
  static const Duration kFullSnapshotRefresh = Duration(hours: 24);

  bool _isRecent(String? iso) {
    final at = iso == null ? null : DateTime.tryParse(iso);
    if (at == null) return false;
    final age = _now().difference(at);
    return !age.isNegative && age < kFullSnapshotRefresh;
  }

  /// True when this account has never downloaded the currency catalog or
  /// last did so more than [kCurrencyCatalogRefresh] ago.
  Future<bool> _currencyCatalogDue() async {
    final raw = await AppDatabase.instance.getSyncStateValue(
      _currencyCatalogPulledAtKey,
    );
    final last = raw == null ? null : DateTime.tryParse(raw);
    if (last == null) return true;
    final age = _now().difference(last);
    // A clock moved backwards must not postpone the refresh indefinitely.
    return age.isNegative || age >= kCurrencyCatalogRefresh;
  }

  /// Caches whether the business lets a payment exceed the balance, so the
  /// same rule can be applied before saving while offline. Advisory only: the
  /// server stays the authority, so a failed read never fails the sync.
  Future<void> _pullOverpaymentPolicy(
    SupabaseClient client,
    String businessId,
  ) async {
    try {
      final row = await client
          .from('business_accounting_settings')
          .select('allow_customer_credit_balance')
          .eq('business_id', businessId)
          .maybeSingle()
          .timeout(const Duration(seconds: 15));
      await AppDatabase.instance.setSyncStateValue(
        overpaymentPolicyKey(businessId),
        (row?['allow_customer_credit_balance'] as bool? ?? true) ? '1' : '0',
      );
    } catch (e) {
      debugPrint('[SyncEngine] Overpayment policy pull failed: $e');
    }
  }

  /// سحب العملاء + أرصدتهم المسطحة باستعلام مجمّع واحد (إصلاح N+1)،
  /// مع حماية السجلات pending من الكتابة الفوقية.
  Future<void> _pullMerchantSnapshot(
    SupabaseClient client,
    String businessId,
    String accountId,
  ) async {
    // A large store arrives in parts, the newest entries first. Each part is
    // saved before the next is asked for, so a download that stops halfway
    // continues from there.
    var first = true;
    while (await _pullMerchantSnapshotPart(
      client,
      businessId,
      accountId,
      first: first,
    )) {
      if (_paused) return;
      first = false;
    }
  }

  /// Downloads and saves one part; true when the server has more waiting.
  Future<bool> _pullMerchantSnapshotPart(
    SupabaseClient client,
    String businessId,
    String accountId, {
    required bool first,
  }) async {
    final db = AppDatabase.instance;
    final local = await db.database;
    final pending = await local.query(
      'local_ledger_entries',
      columns: ['client_request_id'],
      where: "business_id=? AND sync_status != 'synced'",
      whereArgs: [businessId],
    );
    final requestIds = pending
        .map((r) => r['client_request_id'] as String)
        .where((id) => RegExp(r'^[0-9a-fA-F-]{36}$').hasMatch(id))
        .toList();
    final params = <String, dynamic>{
      'p_business_id': businessId,
      'p_cursor': await db.getLocalCheckpoint(businessId),
      // These are repeated even when this device already has them. Asking once
      // leaves every later part to entries it does not have.
      'p_pending_requests': first ? requestIds : const <String>[],
      'p_device_id': await _getOrCreateDeviceId(db),
      'p_previous_snapshot_id': await db.getSyncStateValue(
        'snapshot:$businessId',
      ),
    };
    final fullKey = fullSnapshotKey(businessId);
    final changesOnly =
        _serverSendsChangesOnly &&
        _isRecent(await db.getSyncStateValue(fullKey));
    Future<dynamic> begin(Map<String, dynamic> params) => client
        .rpc('begin_merchant_sync_snapshot', params: params)
        .timeout(const Duration(seconds: 30));
    dynamic result;
    try {
      final request = {...params, if (changesOnly) 'p_changes_only': true};
      try {
        result = await begin({
          ...request,
          if (_serverSendsParts) 'p_in_parts': true,
        });
      } on PostgrestException catch (error) {
        // A server without parts sends the whole store at once.
        if (!_serverSendsParts || error.code != 'PGRST202') rethrow;
        _serverSendsParts = false;
        result = await begin(request);
      }
    } on PostgrestException catch (error) {
      // A server without the changes-only option does not know the extra
      // parameter; it still serves the complete snapshot.
      if (!changesOnly || error.code != 'PGRST202') rethrow;
      _serverSendsChangesOnly = false;
      result = await begin(params);
    }
    if (result is! Map ||
        result['snapshot_id'] is! String ||
        result['item_count'] is! num) {
      throw StateError('Invalid snapshot');
    }
    // Older servers always send every customer and balance and say nothing.
    final complete = result['complete'] != false;
    final count = (result['item_count'] as num).toInt();
    // A part with nothing in it cannot move the download forward.
    final hasMore = result['has_more'] == true && count > 0;
    final items = <Map<String, dynamic>>[];
    var after = 0;
    var size = 0;
    final pageTimeout = _snapshotPageTimeoutOverride ?? kSnapshotPageTimeout;
    while (items.length < count) {
      if (_paused) return false;
      dynamic page;
      while (true) {
        try {
          page = await client
              .rpc(
                'read_merchant_sync_snapshot',
                params: {
                  'p_snapshot_id': result['snapshot_id'],
                  'p_after': after,
                  'p_limit': kSnapshotPageSizes[size],
                },
              )
              .timeout(pageTimeout * (size + 1));
          break;
        } on TimeoutException {
          // The server keeps the snapshot, so the same place can be read
          // again in a smaller piece.
          if (_paused || size == kSnapshotPageSizes.length - 1) rethrow;
          size++;
        }
      }
      if (page is! List || page.isEmpty) {
        throw StateError('Incomplete snapshot');
      }
      for (final raw in page) {
        final row = Map<String, dynamic>.from(raw as Map);
        final ordinal = (row['ordinal'] as num).toInt();
        if (ordinal != after + 1 ||
            !['entry', 'state', 'customer', 'balance'].contains(row['kind']) ||
            row['payload'] is! Map) {
          throw StateError('Invalid snapshot page');
        }
        after = ordinal;
        items.add(row);
      }
    }
    if (items.length != count) throw StateError('Invalid snapshot size');
    if (_paused) return false;
    requireCloudSession(client, accountId);
    assertSyncAccount(expected: accountId, current: db.accountId);
    await db.applyMerchantSnapshot(
      businessId,
      items,
      snapshotId: result['snapshot_id'] as String,
      complete: complete,
      hasMore: hasMore,
    );
    if (complete) {
      await db.setSyncStateValue(fullKey, _now().toUtc().toIso8601String());
    }
    await _notify(
      SyncState.syncing,
      'تم تحديث بيانات الدفتر',
      // A changes-only snapshot with nothing in it changes nothing on screen.
      dataChanged: count > 0,
    );
    unawaited(() async {
      try {
        await client
            .rpc(
              'release_merchant_sync_snapshot',
              params: {'p_snapshot_id': result['snapshot_id']},
            )
            .timeout(const Duration(seconds: 5));
      } catch (_) {
        // An expired/disposable server copy never invalidates an applied snapshot.
      }
    }());
    return hasMore;
  }

  Future<void> _pullDisputes(SupabaseClient client, String businessId) async {
    final owner = AppDatabase.instance.accountId;
    if (owner == null) return;
    try {
      final rows = await collectAllPages<Map<String, dynamic>>(
        fetchPage: (from, to) async => await client
            .from('disputes')
            .select(
              'id, entry_id, business_id, customer_id, reason, description, '
              'created_at, dispute_state(status, resolution_note)',
            )
            .eq('business_id', businessId)
            .order('id')
            .range(from, to)
            .timeout(const Duration(seconds: 15)),
      );

      for (final row in rows) {
        if (_paused) return;
        assertSyncAccount(
          expected: owner,
          current: AppDatabase.instance.accountId,
        );
        final state = row['dispute_state'];
        String status = 'open';
        String? resolutionNote;
        if (state is Map) {
          status = (state['status'] as String?) ?? 'open';
          resolutionNote = state['resolution_note'] as String?;
        } else if (state is List && state.isNotEmpty) {
          status = (state.first['status'] as String?) ?? 'open';
          resolutionNote = state.first['resolution_note'] as String?;
        }

        await AppDatabase.instance.upsertLocalDispute({
          'id': row['id'],
          'entry_id': row['entry_id'],
          'business_id': row['business_id'],
          'customer_id': row['customer_id'],
          'reason': row['reason'] ?? '',
          'description': row['description'] ?? '',
          'status': status,
          'resolution_note': resolutionNote,
          'created_at': row['created_at'],
        });
      }
      // Publish every dispute before requesting any conversation. A failed
      // message page must not hide subsequent disputes from this merchant.
      await _notify(
        SyncState.syncing,
        'تم تحديث قائمة الاعتراضات',
        dataChanged: true,
      );
      Object? messageError;
      StackTrace? messageStack;
      // Conversations are downloaded for many disputes per request rather
      // than one request per dispute.
      final disputeIds = rows.map((row) => row['id'] as String).toList();
      for (
        var offset = 0;
        offset < disputeIds.length;
        offset += _disputeMessageBatch
      ) {
        if (_paused) return;
        final batch = disputeIds.sublist(
          offset,
          min(offset + _disputeMessageBatch, disputeIds.length),
        );
        try {
          final messages = await collectAllPages<Map<String, dynamic>>(
            fetchPage: (from, to) async => await client
                .from('dispute_messages')
                .select(
                  'id,dispute_id,sender_user_id,sender_workspace,message,created_at',
                )
                .inFilter('dispute_id', batch)
                .order('id')
                .range(from, to)
                .timeout(const Duration(seconds: 15)),
          );
          assertSyncAccount(
            expected: owner,
            current: AppDatabase.instance.accountId,
          );
          for (final message in messages) {
            await AppDatabase.instance.saveDisputeMessage({
              ...message,
              'sync_status': 'synced',
              'client_request_id': null,
            });
          }
        } catch (error, stack) {
          assertSyncAccount(
            expected: owner,
            current: AppDatabase.instance.accountId,
          );
          messageError ??= error;
          messageStack ??= stack;
        }
      }
      if (messageError != null) {
        Error.throwWithStackTrace(messageError, messageStack!);
      }
    } catch (e) {
      debugPrint('[SyncEngine] Disputes pull failed: $e');
      rethrow;
    }
  }

  // ==================== نقاط التحقق (sync_checkpoints) ====================

  /// معرّف جهاز ثابت (UUID) يُولَّد مرة واحدة ويُخزَّن محلياً.
  Future<String> _getOrCreateDeviceId(AppDatabase db) async {
    final existingId = await db.getSyncStateValue('device_id');
    if (existingId != null && existingId.isNotEmpty) {
      return existingId;
    }
    final newId = _uuid.v4();
    await db.setSyncStateValue('device_id', newId);
    return newId;
  }

  Future<void> _pullCustomerContacts(
    SupabaseClient client,
    String businessId,
    String accountId,
  ) async {
    final db = AppDatabase.instance;
    final rows = await db.getContactsNeedingRefresh(businessId);
    if (rows.isEmpty) return;
    final deviceId = await _getOrCreateDeviceId(db);
    await client
        .rpc(
          'register_customer_contact_device',
          params: {
            'p_device_id': deviceId,
            'p_platform': kIsWeb
                ? 'web'
                : defaultTargetPlatform == TargetPlatform.iOS
                ? 'ios'
                : 'android',
          },
        )
        .timeout(const Duration(seconds: 15));
    for (var offset = 0; offset < rows.length; offset += 100) {
      if (_paused) return;
      final batch = rows.sublist(offset, min(offset + 100, rows.length));
      final response = await client.functions
          .invoke(
            'customer-contacts',
            body: {
              'deviceId': deviceId,
              'businessId': businessId,
              'customerIds': batch.map((r) => r['id']).toList(),
            },
          )
          .timeout(const Duration(seconds: 30));
      requireCloudSession(client, accountId);
      assertSyncAccount(expected: accountId, current: db.accountId);
      final data = response.data;
      if (data is! Map || data['contacts'] is! List) {
        throw StateError('Invalid contact response');
      }
      final requestedIds = batch.map((r) => r['id']).toSet();
      final phones = <String, String>{};
      for (final item in data['contacts'] as List) {
        if (item is! Map ||
            !requestedIds.contains(item['businessCustomerId']) ||
            item['phone'] is! String) {
          throw StateError('Invalid contact response');
        }
        phones[item['businessCustomerId'] as String] = item['phone'] as String;
      }
      await db.cacheCustomerContacts(businessId, batch, phones);
    }
  }
}
