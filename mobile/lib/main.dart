import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:firebase_core/firebase_core.dart';
import 'package:sentry_flutter/sentry_flutter.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'app/app.dart';
import 'app/theme/app_colors.dart';
import 'core/config/supabase_config.dart';
import 'core/telemetry/crash_reporting.dart';
import 'core/services/app_build_info.dart';
import 'core/services/app_version_gate.dart';
import 'core/services/push_notification_service.dart';
import 'core/sync/sync_engine.dart';
import 'core/sync/background_sync.dart';
import 'core/security/app_lock_service.dart';
import 'core/security/secure_auth_storage.dart';
import 'features/expenses/data/expense_reminders.dart';
import 'features/expenses/data/expense_store.dart';
import 'features/local_ledger/local_ledger_store.dart';
import 'firebase_options.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (CrashReporting.enabled) {
    await SentryFlutter.init(CrashReporting.configure, appRunner: _bootstrap);
  } else {
    await _bootstrap();
  }
}

Future<void> _bootstrap() async {
  // Amounts use Western digits; keep Arabic dates in the same digits.
  DateFormat.useNativeDigitsByDefaultFor('ar', false);

  // First, before anything writes preferences: a lock PIN left in the iOS
  // Keychain by an earlier installation must not lock this fresh one.
  try {
    await AppLockService.instance.forgetLockFromPreviousInstall();
  } catch (e) {
    debugPrint('[Main] App lock install check failed: $e');
  }

  // تهيئة Firebase دون تعطيل الدفتر المحلي في حال عدم توفره
  try {
    if (defaultTargetPlatform == TargetPlatform.android || kIsWeb) {
      await Firebase.initializeApp(
        options: DefaultFirebaseOptions.currentPlatform,
      );
    }
  } catch (e) {
    debugPrint('[Main] Firebase initialization failed: $e');
  }

  try {
    await LocalLedgerStore.instance.database;
  } catch (e, stackTrace) {
    // Not fatal: accounts do not depend on the device notebook, and the
    // notebook screen offers retry and recovery for an unreadable file.
    debugPrint('[Main] Local notebook failed to open: $e\n$stackTrace');
  }

  // Which build is installed, asked from the device, and the version policy
  // remembered from the last answer: both are ready before the first request
  // and the first sync. Neither throws.
  final build = await AppBuildInfo.load();
  await AppVersionGate.instance.load();

  // Reminders of the person's own bills, scheduled by the phone itself.
  final push = PushNotificationService.instance;
  push.expenseReminderSource = () async =>
      expenseReminders(await ExpenseStore.instance.books(), DateTime.now());
  ExpenseStore.changes.addListener(push.syncExpenseReminders);

  try {
    // Cloud failure must not prevent opening the independent local notebook.
    await SupabaseConfig.init();

    // 2. تهيئة عميل Supabase
    await Supabase.initialize(
      url: SupabaseConfig.effectiveUrl,
      publishableKey: SupabaseConfig.effectiveAnonKey,
      // Every request says which build sent it (X-App-Build, X-App-Version).
      headers: build.requestHeaders,
      authOptions: secureAuthOptions(SupabaseConfig.effectiveUrl),
    );
    SupabaseConfig.cloudReady = true;

    // Another person may be using the phone now: every open page, card and
    // reminder reads again what they may see.
    Supabase.instance.client.auth.onAuthStateChange.listen((change) {
      if (change.event == AuthChangeEvent.signedIn ||
          change.event == AuthChangeEvent.signedOut) {
        ExpenseStore.changes.value++;
      }
    }, onError: (Object _) {});

    // 3. تهيئة خدمة إشعارات الدفع (FCM)
    await PushNotificationService.instance.init();
  } catch (e) {
    debugPrint('[Main] Bootstrap failed: $e');
  }

  // 3. تشغيل محرك المزامنة الخلفي
  if (SupabaseConfig.cloudReady) {
    SyncEngine.instance.init();
    try {
      await configureBackgroundSync();
    } catch (e) {
      debugPrint('[Main] Background sync scheduling unavailable: $e');
    }
  }

  // ضبط شريط الحالة الافتراضي للواجهة
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: AppColors.transparent,
      statusBarIconBrightness: Brightness.light,
      statusBarBrightness: Brightness.dark,
      systemNavigationBarColor: AppColors.backgroundLight,
      systemNavigationBarIconBrightness: Brightness.dark,
    ),
  );

  runApp(const ProviderScope(child: MuthbatApp()));
}
