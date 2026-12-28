import 'dart:async';
import 'dart:convert';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
// Comes with flutter_local_notifications, whose scheduling API takes it.
// ignore: depend_on_referenced_packages
import 'package:timezone/timezone.dart' as tz;
import 'package:uuid/uuid.dart';
import '../../firebase_options.dart';
import '../database/app_database.dart';
import '../../features/expenses/data/expense_reminders.dart';
import '../../features/notifications/notification_repository.dart';

@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  // Android displays the notification payload; never display it twice.
}

class PushNotificationService with WidgetsBindingObserver {
  PushNotificationService._();
  static final instance = PushNotificationService._();
  static const channelId = 'muthbat_updates';
  static const _channel = AndroidNotificationChannel(
    channelId,
    'إشعارات الحساب',
    description: 'الديون والسداد والاعتراضات وطلبات الربط',
    importance: Importance.high,
  );
  final _local = FlutterLocalNotificationsPlugin();
  final opened = ValueNotifier<Map<String, dynamic>?>(null);
  final changes = ValueNotifier<int>(0);

  /// Counts push notifications that arrived while the app was open. [changes]
  /// also counts what this phone did itself (marking one read), which is no
  /// reason to download the ledger again.
  final arrivals = ValueNotifier<int>(0);

  void noticeArrived() {
    changes.value++;
    arrivals.value++;
  }

  bool _initialized = false;
  bool _localReady = false;

  static const backupReminderId = 0x4d42;
  static const _backupChannel = AndroidNotificationChannel(
    'muthbat_backup',
    'تذكير النسخ الاحتياطي',
    description: 'تذكير أسبوعي عند وجود عمليات محلية بلا نسخة احتياطية',
    importance: Importance.defaultImportance,
  );

  /// Keeps one weekly reminder armed while the local notebooks hold work
  /// that no backup contains, and removes it once a backup covers them. The
  /// reminder is scheduled on the device, so it works without any account or
  /// connection. Never throws: a reminder must not break saving or backup.
  /// The first reminder comes when the notebook screen turns its warning
  /// red: a week after [lastBackupAt] (see [backupReminderDue]), then weekly.
  Future<void> syncBackupReminder({
    required bool needed,
    DateTime? lastBackupAt,
  }) async {
    if (!supported || !_localReady) return;
    try {
      if (!needed) {
        await _local.cancel(id: backupReminderId);
        return;
      }
      final pending = (await _local.pendingNotificationRequests())
          .where((request) => request.id == backupReminderId)
          .toList();
      String? armedDue;
      if (pending.isNotEmpty) {
        try {
          armedDue = (jsonDecode(pending.first.payload ?? '') as Map)['due']
              ?.toString();
        } catch (_) {}
      }
      // Never backed up: keep an armed reminder rather than pushing it back.
      if (lastBackupAt == null && pending.isNotEmpty) return;
      final due = backupReminderDue(lastBackupAt, DateTime.now());
      if (armedDue == due.toIso8601String()) return;
      await _local.cancel(id: backupReminderId);
      final android = _local
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >();
      await android?.createNotificationChannel(_backupChannel);
      // A local-only user was never asked; without this Android 13+ would
      // silently drop the reminder. The system asks at most once.
      await android?.requestNotificationsPermission();
      await _local.zonedSchedule(
        id: backupReminderId,
        scheduledDate: tz.TZDateTime.from(due, tz.UTC),
        matchDateTimeComponents: DateTimeComponents.dayOfWeekAndTime,
        title: 'احفظ نسخة احتياطية من دفترك',
        body:
            'لديك عمليات محفوظة على هذا الهاتف فقط. احفظ نسخة احتياطية حتى لا تفقدها إن تعطل الهاتف أو ضاع.',
        notificationDetails: const NotificationDetails(
          android: AndroidNotificationDetails(
            'muthbat_backup',
            'تذكير النسخ الاحتياطي',
            importance: Importance.defaultImportance,
            priority: Priority.defaultPriority,
            icon: 'ic_stat_notification',
            color: _accent,
          ),
        ),
        androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
        payload: jsonEncode({
          'type': 'backup_reminder',
          'due': due.toIso8601String(),
        }),
      );
    } catch (error) {
      debugPrint('[Backup] reminder not updated: $error');
    }
  }

  /// When the next backup reminder is due, in UTC: a week after the last
  /// backup, the moment the screen's warning turns red. Once that is past,
  /// the next same time of day after [now], so opening the app does not keep
  /// pushing it back. Never backed up: a week from [now].
  @visibleForTesting
  static DateTime backupReminderDue(DateTime? lastBackupAt, DateTime now) {
    final current = now.toUtc();
    if (lastBackupAt == null) return current.add(const Duration(days: 7));
    var due = lastBackupAt.toUtc().add(const Duration(days: 7));
    while (!due.isAfter(current)) {
      due = due.add(const Duration(days: 1));
    }
    return due;
  }

  /// A tapped expense reminder, waiting for the app to be ready to show the
  /// section. It belongs to the phone, not to an account.
  final expensesOpened = ValueNotifier<bool>(false);

  /// What to remind about now, for whoever is using the phone.
  Future<List<ExpenseReminder>> Function()? expenseReminderSource;

  /// `notification_accent` in the Android resources.
  static const _accent = Color(0xFF006F56);

  static const _expenseReminderType = 'expense_reminder';
  static const _firstExpenseId = 0x4d500000, _expenseIds = 0x100000;
  static const _expenseChannel = AndroidNotificationChannel(
    'muthbat_expenses',
    'تذكير الالتزامات',
    description: 'مواعيد التزاماتك الشخصية ودخلك الثابت',
    importance: Importance.defaultImportance,
  );
  Future<void> _expenseQueue = Future.value();

  /// Replaces the scheduled expense reminders with the ones due now. One at
  /// a time, so the last change always wins. Never throws. [askPermission]
  /// only after the person adds a bill or a regular income.
  Future<void> syncExpenseReminders({bool askPermission = false}) {
    if (!supported) return Future.value();
    return _expenseQueue = _expenseQueue.then((_) async {
      final source = expenseReminderSource;
      if (!_localReady || source == null) return;
      try {
        final android = _local
            .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin
            >();
        if (askPermission) await android?.requestNotificationsPermission();
        // The number comes from the reminder itself, not from its place in
        // the list: cancelling one that moved would also take away another
        // that is already on the screen.
        final wanted = <int, (ExpenseReminder, String)>{};
        for (final notice in await source()) {
          final payload = jsonEncode({
            'type': _expenseReminderType,
            'at': notice.at.toUtc().toIso8601String(),
            'text': '${notice.title}\n${notice.body}',
          });
          var key = payload.codeUnits.fold(
            0,
            (hash, unit) => (hash * 31 + unit) % _expenseIds,
          );
          while (wanted.containsKey(_firstExpenseId + key)) {
            key = (key + 1) % _expenseIds;
          }
          wanted[_firstExpenseId + key] = (notice, payload);
        }
        final armed = <int>{};
        for (final request in await _local.pendingNotificationRequests()) {
          if (request.id < _firstExpenseId ||
              request.id >= _firstExpenseId + _expenseIds) {
            continue;
          }
          if (wanted[request.id]?.$2 == request.payload) {
            armed.add(request.id);
          } else {
            await _local.cancel(id: request.id);
          }
        }
        if (wanted.length == armed.length) return;
        await android?.createNotificationChannel(_expenseChannel);
        for (final MapEntry(key: id, value: (notice, payload))
            in wanted.entries) {
          if (armed.contains(id)) continue;
          await _local.zonedSchedule(
            id: id,
            scheduledDate: tz.TZDateTime.from(notice.at, tz.UTC),
            title: notice.title,
            body: notice.body,
            notificationDetails: const NotificationDetails(
              android: AndroidNotificationDetails(
                'muthbat_expenses',
                'تذكير الالتزامات',
                importance: Importance.defaultImportance,
                priority: Priority.defaultPriority,
                icon: 'ic_stat_notification',
                color: _accent,
              ),
            ),
            androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
            payload: payload,
          );
        }
      } catch (error) {
        debugPrint('[Expenses] reminders not updated: ${error.runtimeType}');
      }
    });
  }

  /// Whether the phone shows this app's own reminders; null when it cannot
  /// be told.
  Future<bool?> remindersAllowed() async {
    if (!supported || !_localReady) return null;
    try {
      return await _local
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >()
          ?.areNotificationsEnabled();
    } catch (_) {
      return null;
    }
  }

  bool _signingOut = false;
  String? _token;
  Future<void> _syncQueue = Future.value();
  bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  Future<void> init() async {
    if (_initialized || !supported) return;
    try {
      await _local.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('ic_stat_notification'),
        ),
        onDidReceiveNotificationResponse: (response) {
          try {
            _open(
              Map<String, dynamic>.from(jsonDecode(response.payload ?? '{}')),
            );
          } catch (_) {}
        },
      );
      _localReady = true;
      unawaited(syncExpenseReminders());
      await _local
          .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin
          >()
          ?.createNotificationChannel(_channel);
      final launch = await _local.getNotificationAppLaunchDetails();
      if (launch?.didNotificationLaunchApp == true) {
        try {
          _open(
            Map<String, dynamic>.from(
              jsonDecode(launch!.notificationResponse?.payload ?? '{}'),
            ),
          );
        } catch (_) {}
      }
      FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);
      FirebaseMessaging.onMessage.listen((message) async {
        final user = Supabase.instance.client.auth.currentUser;
        if (user == null || message.data['user_id'] != user.id) return;
        final notice = message.notification;
        if (notice == null) return;
        final data = _messageData(message);
        try {
          if (AppDatabase.instance.accountId == user.id) {
            await NotificationRepository().cachePush(user.id, data);
          }
        } catch (e) {
          debugPrint('[Push] local persistence deferred: $e');
        }
        if (Supabase.instance.client.auth.currentUser?.id != user.id ||
            AppDatabase.instance.accountId != user.id ||
            _signingOut) {
          return;
        }
        noticeArrived();
        await _local.show(
          id:
              (message.data['notification_id'] ?? message.messageId ?? '')
                  .hashCode &
              0x7fffffff,
          title: notice.title,
          body: notice.body,
          notificationDetails: const NotificationDetails(
            android: AndroidNotificationDetails(
              channelId,
              'إشعارات الحساب',
              importance: Importance.high,
              priority: Priority.high,
              icon: 'ic_stat_notification',
              color: _accent,
              visibility: NotificationVisibility.private,
            ),
          ),
          payload: jsonEncode(data),
        );
      });
      FirebaseMessaging.onMessageOpenedApp.listen(
        (message) => _open(_messageData(message)),
      );
      final initial = await FirebaseMessaging.instance.getInitialMessage();
      if (initial != null) _open(_messageData(initial));
      // HTTP v1 sends to registration tokens; keep the token API until the
      // backend migrates to Firebase's newer installation-ID send protocol.
      // ignore: deprecated_member_use
      FirebaseMessaging.instance.onTokenRefresh.listen((token) {
        _token = token;
        unawaited(syncDeviceToken());
      });
      Supabase.instance.client.auth.onAuthStateChange.listen((event) {
        if (event.event == AuthChangeEvent.signedIn ||
            event.event == AuthChangeEvent.tokenRefreshed) {
          _signingOut = false;
          unawaited(syncDeviceToken());
        } else if (event.event == AuthChangeEvent.signedOut) {
          opened.value = null;
          unawaited(_local.cancelAll().then((_) => syncExpenseReminders()));
        }
        // A token refresh that fails offline arrives here as an error; the
        // account controller already keeps the local session for it.
      }, onError: (Object _) {});
      _initialized = true;
      WidgetsBinding.instance.addObserver(this);
      unawaited(retryPendingTokenDeletion());
      unawaited(syncDeviceToken());
    } catch (error) {
      debugPrint('[Push] Initialization failed: $error');
    }
  }

  void _open(Map<String, dynamic> data) {
    if (data['type'] == _expenseReminderType) {
      expensesOpened.value = true;
      return;
    }
    if (data['notification_id'] is String && data['user_id'] is String) {
      opened.value = data;
    }
  }

  Map<String, dynamic> _messageData(RemoteMessage message) => {
    ...message.data,
    '_title': message.notification?.title ?? 'إشعار الحساب',
    '_body': message.notification?.body ?? '',
    '_sent_at': (message.sentTime ?? DateTime.now()).toUtc().toIso8601String(),
  };

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(retryPendingTokenDeletion());
      unawaited(syncDeviceToken());
      unawaited(syncExpenseReminders());
    }
  }

  /// Whether the phone lets this app show notifications; null when it cannot
  /// be told (unsupported platform or messaging unavailable).
  Future<bool?> notificationsAllowed() async {
    if (!supported) return null;
    try {
      final settings = await FirebaseMessaging.instance
          .getNotificationSettings();
      return settings.authorizationStatus == AuthorizationStatus.authorized ||
          settings.authorizationStatus == AuthorizationStatus.provisional;
    } catch (_) {
      return null;
    }
  }

  /// Asks the phone for permission again; Android shows the prompt only if
  /// the user has not turned it off for good.
  Future<bool?> requestNotificationPermission() async {
    if (!supported) return null;
    try {
      final settings = await FirebaseMessaging.instance.requestPermission();
      final allowed =
          settings.authorizationStatus == AuthorizationStatus.authorized;
      if (allowed) unawaited(syncDeviceToken());
      return allowed;
    } catch (_) {
      return null;
    }
  }

  static const _tokenDeletionPendingKey = 'muthbat_push_token_delete_pending';

  /// A sign-out made offline could not delete this device's FCM token, so
  /// notifications for the signed-out account (with their amounts) kept
  /// arriving. Deleting the token needs no session: once it succeeds, the
  /// server's next send fails as unregistered and deactivates the row.
  Future<void> retryPendingTokenDeletion() async {
    if (!supported) return;
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(_tokenDeletionPendingKey) != true) return;
    try {
      // ignore: deprecated_member_use
      await FirebaseMessaging.instance.deleteToken().timeout(
        const Duration(seconds: 10),
      );
      await prefs.remove(_tokenDeletionPendingKey);
    } catch (error) {
      debugPrint('[Push] Pending token deletion still failing: $error');
    }
  }

  Future<String> _deviceId() async {
    final prefs = await SharedPreferences.getInstance();
    final existing = prefs.getString('muthbat_push_device_id');
    if (existing != null) return existing;
    final id = const Uuid().v4();
    await prefs.setString('muthbat_push_device_id', id);
    return id;
  }

  Future<void> syncDeviceToken() {
    if (!supported) return Future.value();
    return _syncQueue = _syncQueue.then((_) async {
      final client = Supabase.instance.client;
      final user = client.auth.currentUser;
      if (user == null || _signingOut) return;
      // Drop a token left over from an offline sign-out before this account
      // registers, so it cannot keep the previous account's registration.
      await retryPendingTokenDeletion();
      try {
        final permission = await FirebaseMessaging.instance.requestPermission();
        if (permission.authorizationStatus != AuthorizationStatus.authorized) {
          return;
        }
        // ignore: deprecated_member_use
        _token = await FirebaseMessaging.instance.getToken();
        if (_token == null ||
            _signingOut ||
            client.auth.currentUser?.id != user.id) {
          return;
        }
        final device = await _deviceId();
        if (_signingOut || client.auth.currentUser?.id != user.id) return;
        await client
            .rpc(
              'register_android_push_token',
              params: {'p_device_id': device, 'p_token': _token},
            )
            .timeout(const Duration(seconds: 15));
      } catch (error) {
        debugPrint('[Push] Device registration failed: $error');
      }
    });
  }

  // Called before signOut, while RLS can still authorize the update.
  Future<void> deactivateDeviceToken() async {
    if (!supported) return;
    _signingOut = true;
    await _syncQueue;
    try {
      if (_token != null) {
        await Supabase.instance.client
            .from('device_push_tokens')
            .update({'is_active': false})
            .eq('push_token', _token!)
            .timeout(const Duration(seconds: 10));
      }
    } catch (error) {
      debugPrint('[Push] Token deactivation failed: $error');
    }
    final prefs = await SharedPreferences.getInstance();
    try {
      // ignore: deprecated_member_use
      await FirebaseMessaging.instance.deleteToken().timeout(
        const Duration(seconds: 10),
      );
      await prefs.remove(_tokenDeletionPendingKey);
    } catch (error) {
      debugPrint('[Push] Token deletion failed: $error');
      // Retried on the next start, resume and sign-in.
      await prefs.setBool(_tokenDeletionPendingKey, true);
    }
    _token = null;
    opened.value = null;
    await _local.cancelAll();
    await syncExpenseReminders();
  }
}
