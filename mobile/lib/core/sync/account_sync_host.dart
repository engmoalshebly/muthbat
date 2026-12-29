import 'dart:async';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../database/app_database.dart';
import '../database/pending_settings.dart';
import '../config/supabase_config.dart';
import '../security/cloud_session.dart';
import '../services/push_notification_service.dart';
import 'realtime_wake.dart';
import 'routine_download.dart';
import 'settings_sync.dart';
import 'sync_engine.dart';
import 'saved_pages_refresh.dart';
import '../../features/auth/presentation/controllers/auth_controller.dart';
import '../../features/customer/data/customer_repository.dart';
import '../../features/customer/data/customer_disputes_repository.dart';
import '../../features/local_ledger/notebook_cloud_backup.dart';
import '../../features/notifications/notification_repository.dart';
import '../../features/shop_requests/data/shop_local_store.dart';
import '../../features/shop_requests/data/shop_request_repository.dart';

import '../../features/store_cash/data/store_cash_repository.dart';

/// Account-wide synchronization stays alive when switching workspaces.
/// Screens can open local projections without depending on this worker.
class AccountSyncHost extends ConsumerStatefulWidget {
  const AccountSyncHost({super.key, required this.child});
  final Widget child;

  /// How often what waits on this phone is sent.
  static const tick = Duration(minutes: 2);

  /// Shorter than the ticks they stand for: a download is counted from a
  /// moment after its tick, and must be due again on the tick it falls on.
  static const downloadEvery = Duration(seconds: 90);
  static const downloadEveryLive = Duration(minutes: 9, seconds: 30);

  @override
  ConsumerState<AccountSyncHost> createState() => _AccountSyncHostState();
}

class _AccountSyncHostState extends ConsumerState<AccountSyncHost>
    with WidgetsBindingObserver {
  Timer? _timer;
  StreamSubscription<List<ConnectivityResult>>? _connectivity;
  bool _busy = false;
  bool _requested = false;
  DateTime? _last;
  String? _lastOwner;

  /// The routine timer downloads only the customer ledgers that changed; any
  /// other reason, and the timer itself this often, downloads them all.
  static const _fullLedgerRefresh = Duration(minutes: 10);
  static const _fullLedgerRefreshLive = Duration(minutes: 30);
  bool _fullWanted = true;
  DateTime? _lastFull;
  String? _lastFullOwner;
  late final RealtimeWake _wake = RealtimeWake(onWake: _woken);

  /// The timer sends what waits on this phone every time it fires, but
  /// downloads only when this says so.
  final _routine = RoutineDownload(
    usual: AccountSyncHost.downloadEvery,
    whileLive: AccountSyncHost.downloadEveryLive,
  );
  bool _downloadWanted = true;
  bool _inboxWanted = false;

  /// Whether the account has debts at other stores, as last downloaded.
  bool _owesStores = false;

  @override
  void initState() {
    super.initState();
    if (!SupabaseConfig.cloudReady) return;
    WidgetsBinding.instance.addObserver(this);
    PushNotificationService.instance.changes.addListener(_request);
    PushNotificationService.instance.arrivals.addListener(_downloadLedger);
    _connectivity = Connectivity().onConnectivityChanged.listen((results) {
      if (results.any((r) => r != ConnectivityResult.none)) _request();
    });
    _timer = Timer.periodic(
      AccountSyncHost.tick,
      (_) => _request(full: false, download: false),
    );
    SyncEngine.instance.liveSince = _wake.liveSince;
    WidgetsBinding.instance.addPostFrameCallback((_) => _request());
  }

  /// The server reported a change. A ledger change or a new notification is
  /// downloaded by the merchant engine; what the account owes other stores,
  /// and the inbox, are downloaded here.
  void _woken(Set<WakeSource> sources) {
    if (!mounted) return;
    if (wakeDownloadsLedger(sources)) _downloadLedger();
    final storeOpen = ref.read(authControllerProvider).activeBusinessId != null;
    if (wakeDownloadsCustomerSide(sources, storeOpen: storeOpen)) {
      _request();
    } else if (sources.contains(WakeSource.inbox)) {
      _inboxWanted = true;
      _request(full: false, download: false);
    }
  }

  /// Also called when a push notification arrives while the app is open: the
  /// live connection may be down, and what it announces is on the server.
  void _downloadLedger() {
    if (mounted) unawaited(SyncEngine.instance.triggerSync());
  }

  /// The account whose session is on this device, for the live connection.
  String? get _liveOwner {
    final auth = ref.read(authControllerProvider);
    final owner = auth.userId;
    if (!auth.hasLocalAccess ||
        owner == null ||
        AppDatabase.instance.accountId != owner) {
      return null;
    }
    final session = Supabase.instance.client.auth.currentSession;
    return session != null && session.user.id == owner ? owner : null;
  }

  void _request({bool full = true, bool download = true}) {
    if (!mounted || !SupabaseConfig.cloudReady) return;
    if (full) _fullWanted = true;
    if (download) _downloadWanted = true;
    _wake.follow(_liveOwner);
    _requested = true;
    if (!_busy) unawaited(_sync());
  }

  Future<void> _sync() async {
    if (_busy || !mounted) return;
    final auth = ref.read(authControllerProvider);
    final owner = auth.userId;
    if (!auth.hasLocalAccess ||
        owner == null ||
        AppDatabase.instance.accountId != owner) {
      return;
    }
    final client = Supabase.instance.client;
    if (!canUseCloudSession(client.auth.currentSession, owner)) return;
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null && lifecycle != AppLifecycleState.resumed) return;
    _busy = true;
    _requested = false;
    bool current() =>
        mounted &&
        ref.read(authControllerProvider).userId == owner &&
        AppDatabase.instance.accountId == owner &&
        canUseCloudSession(client.auth.currentSession, owner);
    try {
      final results = await Connectivity().checkConnectivity();
      if (!current() || results.every((r) => r == ConnectivityResult.none)) {
        return;
      }
      final repo = CustomerRepository();
      // What is sent changes what the server holds.
      final sending = (await repo.pendingActions()).any(
        (action) => action['status'] == 'pending',
      );
      if (!current()) return;
      // From here until the requests are cleared nothing is awaited, so one
      // that arrives meanwhile is never cleared unseen.
      // A ledger change that arrives while a store is open is not downloaded
      // here, so an account that also owes other stores keeps asking.
      final storeOpen =
          ref.read(authControllerProvider).activeBusinessId != null;
      final liveSince = storeOpen && _owesStores
          ? null
          : _wake.liveSince(owner);
      final download =
          sending ||
          _downloadWanted ||
          _routine.due(owner, DateTime.now(), liveSince: liveSince);
      final inbox = download || _inboxWanted;
      _downloadWanted = false;
      _inboxWanted = false;
      if (download) _routine.started(owner, DateTime.now());
      var complete = true;
      // Independent streams: a failure to refresh an inbox cannot block finance.
      await Future.wait([
        () async {
          try {
            await NotificationRepository().sync(
              owner,
              client,
              sendOnly: !inbox,
            );
          } catch (e) {
            complete = false;
            // An announced change is not announced twice.
            if (inbox) _inboxWanted = true;
            debugPrint('[AccountSync] inbox deferred: $e');
          }
        }(),
        () async {
          final before = PendingSettings.changes.value;
          await SettingsSync.flush(owner);
          if (current() && before != PendingSettings.changes.value) {
            await ref.read(authControllerProvider.notifier).showSavedProfile();
          }
        }(),
        () async {
          try {
            await repo.flushOutbox();
            if (!current() || !download) return;
            try {
              await CustomerDisputesRepository().sync(owner);
            } catch (e) {
              complete = false;
              debugPrint('[AccountSync] disputes deferred: $e');
            }
            try {
              await repo.refreshPhoneLinks();
            } catch (_) {}
            if (!current()) return;
            final home = await repo.fetchHomeSnapshot();
            if (!current()) return;
            _owesStores = home.summaries.isNotEmpty;
            final full =
                _fullWanted ||
                _lastFullOwner != owner ||
                _lastFull == null ||
                DateTime.now().difference(_lastFull!) >=
                    (liveSince == null
                        ? _fullLedgerRefresh
                        : _fullLedgerRefreshLive);
            _fullWanted = false;
            try {
              await repo.syncLocalLedgers(home, changedOnly: !full);
            } catch (_) {
              // What was not downloaded is asked for again next time.
              if (full) _fullWanted = true;
              rethrow;
            }
            if (full && current()) {
              _lastFull = DateTime.now();
              _lastFullOwner = owner;
            }
            if (!current() || home.customerId == null) return;
            await ShopLocalStore().sync(owner, ShopRequestRepository());
          } catch (e) {
            complete = false;
            debugPrint('[AccountSync] customer refresh deferred: $e');
          }
        }(),
      ]);
      if (!current()) return;
      if (download && complete) _routine.completed();
      // Permission validation runs independently of local navigation.
      if (_lastOwner != owner ||
          _last == null ||
          DateTime.now().difference(_last!) > const Duration(minutes: 5)) {
        await ref
            .read(authControllerProvider.notifier)
            .refreshCloudBusinessAccess();
        if (current()) {
          _lastOwner = owner;
          _last = DateTime.now();
        }
      }
      if (!current()) return;
      final access = ref.read(authControllerProvider);
      if (download) {
        await StoreCashRepository.instance.syncQuietly(
          owner,
          access.activeBusinessId,
          access.businessRole,
        );
      } else {
        await StoreCashRepository.instance.flush(owner);
      }
      if (!current()) return;
      // Settings pages open offline with their last answer; read them once in
      // a while so a page never opened before has one too.
      final auth = ref.read(authControllerProvider);
      await SavedPagesRefresh.run(
        owner,
        client,
        businessId: auth.activeBusinessId,
        role: auth.businessRole,
        isCurrent: current,
      );
      if (current()) await NotebookCloudBackup.instance.runQuietly(owner);
    } catch (e) {
      debugPrint('[AccountSync] deferred: $e');
    } finally {
      _busy = false;
      if (_requested && mounted) {
        scheduleMicrotask(() => _request(full: false, download: false));
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _request();
  }

  @override
  Widget build(BuildContext context) {
    if (!SupabaseConfig.cloudReady) return widget.child;
    ref.listen(
      authControllerProvider.select((s) => (s.userId, s.status)),
      (_, next) =>
          WidgetsBinding.instance.addPostFrameCallback((_) => _request()),
    );
    return widget.child;
  }

  @override
  void dispose() {
    _timer?.cancel();
    _connectivity?.cancel();
    if (SupabaseConfig.cloudReady) {
      SyncEngine.instance.liveSince = null;
      _wake.dispose();
    }
    WidgetsBinding.instance.removeObserver(this);
    PushNotificationService.instance.changes.removeListener(_request);
    PushNotificationService.instance.arrivals.removeListener(_downloadLedger);
    super.dispose();
  }
}
