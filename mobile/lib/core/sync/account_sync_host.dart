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
  bool _fullWanted = true;
  DateTime? _lastFull;
  String? _lastFullOwner;
  late final RealtimeWake _wake = RealtimeWake(onWake: _woken);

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
      const Duration(minutes: 2),
      (_) => _request(full: false),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) => _request());
  }

  /// The server reported a change. A ledger change or a new notification is
  /// downloaded by the merchant engine; the inbox drives the rest.
  void _woken(Set<WakeSource> sources) {
    if (!mounted) return;
    if (wakeDownloadsLedger(sources)) _downloadLedger();
    final customerOnly =
        ref.read(authControllerProvider).activeBusinessId == null;
    if (sources.contains(WakeSource.inbox)) {
      PushNotificationService.instance.changes.value++;
    } else if (customerOnly) {
      _request();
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

  void _request({bool full = true}) {
    if (!mounted || !SupabaseConfig.cloudReady) return;
    if (full) _fullWanted = true;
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
      // Independent streams: a failure to refresh an inbox cannot block finance.
      await Future.wait([
        () async {
          try {
            await NotificationRepository().sync(owner, client);
          } catch (e) {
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
            final repo = CustomerRepository();
            await repo.flushOutbox();
            if (!current()) return;
            try {
              await CustomerDisputesRepository().sync(owner);
            } catch (e) {
              debugPrint('[AccountSync] disputes deferred: $e');
            }
            try {
              await repo.refreshPhoneLinks();
            } catch (_) {}
            if (!current()) return;
            final home = await repo.fetchHomeSnapshot();
            if (!current()) return;
            final full =
                _fullWanted ||
                _lastFullOwner != owner ||
                _lastFull == null ||
                DateTime.now().difference(_lastFull!) >= _fullLedgerRefresh;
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
            debugPrint('[AccountSync] customer refresh deferred: $e');
          }
        }(),
      ]);
      if (!current()) return;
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
      await StoreCashRepository.instance.syncQuietly(
        owner,
        access.activeBusinessId,
        access.businessRole,
      );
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
      if (_requested && mounted) scheduleMicrotask(() => _request(full: false));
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
    if (SupabaseConfig.cloudReady) _wake.dispose();
    WidgetsBinding.instance.removeObserver(this);
    PushNotificationService.instance.changes.removeListener(_request);
    PushNotificationService.instance.arrivals.removeListener(_downloadLedger);
    super.dispose();
  }
}
