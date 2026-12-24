import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:muthbat/app/router/app_routes.dart';
import 'package:muthbat/app/router/auth_route_guard.dart';
import 'package:muthbat/app/theme/app_colors.dart';
import 'package:muthbat/app/theme/app_theme.dart';
import 'package:muthbat/core/config/supabase_config.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/core/database/saved_pages.dart';
import 'package:muthbat/core/services/network_status.dart';
import 'package:muthbat/features/auth/presentation/controllers/auth_controller.dart'
    as app;
import 'package:muthbat/features/auth/presentation/screens/change_password_screen.dart';
import 'package:muthbat/features/customer/data/models/customer_summary_model.dart';
import 'package:muthbat/features/customer/presentation/screens/customer_account_ledger_screen.dart';
import 'package:muthbat/features/customer/presentation/screens/customer_disputes_screen.dart';
import 'package:muthbat/features/customer/presentation/screens/customer_home_screen.dart';
import 'package:muthbat/features/local_ledger/local_ledger_screen.dart';
import 'package:muthbat/features/local_ledger/local_ledger_store.dart';
import 'package:muthbat/features/merchant/presentation/controllers/merchant_controller.dart';
import 'package:muthbat/features/merchant/presentation/screens/advanced_accounting_screen.dart';
import 'package:muthbat/features/merchant/presentation/screens/automation_settings_screen.dart';
import 'package:muthbat/features/merchant/presentation/screens/business_profile_edit_screen.dart';
import 'package:muthbat/features/auth/presentation/widgets/personal_profile_sheet.dart';
import 'package:muthbat/features/merchant/presentation/screens/currency_settings_screen.dart';
import 'package:muthbat/features/sync/presentation/rejected_operations_screen.dart';
import 'package:muthbat/shared/widgets/legal_support_sheets.dart';
import 'package:muthbat/shared/widgets/offline_note.dart';
import 'package:muthbat/core/database/pending_settings.dart';
import 'package:muthbat/core/sync/settings_sync.dart';
import 'package:muthbat/features/notifications/notifications_screen.dart';
import 'package:muthbat/features/shop_requests/data/shop_local_store.dart';
import 'package:muthbat/features/shop_requests/data/shop_request_repository.dart';
import 'package:muthbat/features/shop_requests/presentation/shop_request_chat_screen.dart';
import 'package:muthbat/features/shop_requests/presentation/shop_requests_screen.dart';
import 'package:muthbat/features/store_cash/presentation/store_cash_screen.dart';
import 'package:muthbat/features/store_team/presentation/store_invites_screen.dart';
import 'package:muthbat/features/store_team/presentation/store_team_screen.dart';
import 'package:muthbat/features/subscription/presentation/my_plan_screen.dart';
import 'package:muthbat/features/support/presentation/account_services_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _user = 'f3300000-0000-0000-0000-000000000001';
const _empty = 'f3300000-0000-0000-0000-000000000002';
const _biz = 'f3300000-0000-0000-0000-0000000000b1';

class _Auth extends StateNotifier<app.AuthState> implements app.AuthController {
  _Auth(super.state);
  @override
  bool get canRenewSession => true;
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

class _Merchant extends StateNotifier<MerchantDashboardState>
    implements MerchantController {
  _Merchant()
    : super(
        const MerchantDashboardState(
          businessId: _biz,
          businessName: 'بقالتي',
          isBusinessOwner: true,
        ),
      );
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

final _request = {
  'id': 'r1',
  'business_customer_id': 'c1',
  'business_id': _biz,
  'customer_user_id': _user,
  'subject': 'طلب سكر',
  'status': 'pending',
  'created_at': '2026-12-01T10:00:00Z',
  'updated_at': '2026-12-01T10:00:00Z',
};

String _session() {
  String enc(Object v) =>
      base64Url.encode(utf8.encode(jsonEncode(v))).replaceAll('=', '');
  final exp = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600;
  return jsonEncode({
    'access_token':
        '${enc({'alg': 'HS256', 'typ': 'JWT'})}.${enc({'sub': _user, 'exp': exp})}.test',
    'refresh_token': 'test-refresh',
    'expires_in': 3600,
    'expires_at': exp,
    'token_type': 'bearer',
    'user': {
      'id': _user,
      'aud': 'authenticated',
      'role': 'authenticated',
      'phone': '+12025550173',
      'phone_confirmed_at': '2026-01-01T00:00:00Z',
      'created_at': '2026-01-01T00:00:00Z',
      'app_metadata': <String, Object>{},
      'user_metadata': <String, Object>{},
    },
  });
}

/// Opens a sheet the way its settings row does.
class _Opens extends StatefulWidget {
  const _Opens(this.open);
  final Future<void> Function(BuildContext) open;
  @override
  State<_Opens> createState() => _OpensState();
}

class _OpensState extends State<_Opens> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => widget.open(context));
  }

  @override
  Widget build(BuildContext context) => const Scaffold();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await initializeDateFormatting('ar');
    // The default test font is far wider than the app's.
    final font = FontLoader('Tajawal');
    for (final weight in ['Regular', 'Medium', 'Bold']) {
      final file = File('assets/fonts/Tajawal-$weight.ttf');
      font.addFont(file.readAsBytes().then(ByteData.sublistView));
    }
    await font.load();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    for (final channel in const [
      'dev.fluttercommunity.plus/connectivity',
      'dev.fluttercommunity.plus/connectivity_status',
    ]) {
      messenger.setMockMethodCallHandler(
        MethodChannel(channel),
        (call) async => call.method == 'check' ? ['none'] : null,
      );
    }
    sqfliteFfiInit();
    AppDatabase.debugDatabaseFactory = databaseFactoryFfi;
    final folder = await Directory.systemTemp.createTemp('muthbat-offline-');
    await databaseFactoryFfi.setDatabasesPath(folder.path);
    await Supabase.initialize(
      url: 'http://localhost:54321',
      anonKey: 'test-key',
      authOptions: const FlutterAuthClientOptions(
        autoRefreshToken: false,
        detectSessionInUri: false,
        localStorage: EmptyLocalStorage(),
      ),
      httpClient: MockClient((_) => throw const SocketException('offline')),
    );
    final db = AppDatabase.instance;
    await db.bindAccount(_user);
    await SavedPages.write(_user, 'automation:$_biz', {
      'settings': {'allow_push': true},
      'rules': [
        {
          'id': 'rule-1',
          'business_id': _biz,
          'trigger_type': 'on_due',
          'offset_days': 0,
          'is_active': true,
          'message_template': 'نص التذكير',
        },
      ],
    });
    await SavedPages.write(_user, 'accounting:$_biz', {
      'trial': [
        {
          'account_code': '1100',
          'account_name': 'ذمم العملاء',
          'currency_code': 'YER',
        },
      ],
      'reconciliation': <Object>[],
      'journals': <Object>[],
      'accounts': <Object>[],
      'periods': <Object>[],
    });
    await SavedPages.write(_user, 'store_team:$_biz', {
      'members': [
        {
          'user_id': _empty,
          'role': 'cashier',
          'status': 'active',
          'name': 'سعيد',
        },
      ],
      'invites': <Object>[],
    });
    await SavedPages.write(_user, 'my_plan', {
      'plan_code': 'free',
      'plan_name_ar': 'الخطة المجانية',
      'limits': <String, Object>{},
    });
    await SavedPages.write(_user, 'shop_requests:$_biz', {
      'rows': [_request],
    });
    await ShopLocalStore().saveRequests(_user, [ShopRequest.fromMap(_request)]);
    await SavedPages.write(_user, 'shop_thread:r1', {'rows': <Object>[]});
    await SavedPages.write(_user, 'support_requests', {'rows': <Object>[]});
  });

  setUp(() {
    SupabaseConfig.cloudReady = true;
    NetworkStatus.debugOnline = () async => false;
  });
  tearDown(() {
    SupabaseConfig.cloudReady = false;
    NetworkStatus.debugOnline = null;
  });

  final screens = <String, (WidgetBuilder, String?)>{
    'reminders': (
      (_) => const AutomationSettingsScreen(),
      'تفعيل التذكير التلقائي',
    ),
    'accounting': ((_) => const AdvancedAccountingScreen(), null),
    'plan': ((_) => const MyPlanScreen(), 'الخطة المجانية'),
    'support': ((_) => const AccountServicesScreen(), 'لم ترسل أي طلب بعد.'),
    'shop inbox': (
      (_) => const ShopRequestsScreen.merchant(businessId: _biz),
      'طلب سكر',
    ),
    'customer messages': (
      (_) => const ShopRequestsScreen.customer(
        targets: [ShopRequestTarget(businessCustomerId: 'c1', name: 'متجر')],
      ),
      'طلب سكر',
    ),
    'conversation': (
      (_) => const ShopRequestChatScreen(
        requestId: 'r1',
        workspace: 'merchant',
        businessId: _biz,
      ),
      'طلب سكر',
    ),
    'objections': ((_) => const CustomerDisputesScreen(), null),
    'customer home': ((_) => const CustomerHomeScreen(), null),
    'store profile': ((_) => const BusinessProfileEditScreen(), null),
    'currencies': ((_) => const CurrencySettingsScreen(), null),
    'personal profile': (
      (_) => _Opens(
        (context) =>
            PersonalProfileSheet.open(context, customerWorkspace: false),
      ),
      'حفظ التعديلات',
    ),
    'support sheet': ((_) => const _Opens(openSupportSheet), 'نسخ بريد الدعم'),
    'legal sheet': (
      (_) => const _Opens(openLegalAndPrivacySheet),
      'سياسة الخصوصية',
    ),
    'expenses': ((_) => const StoreCashScreen(), 'عملية جديدة'),
    'team': ((_) => const StoreTeamScreen(businessId: _biz), 'سعيد'),
    'invitations': ((_) => const StoreInvitesScreen(), null),
    'rejected operations': ((_) => const RejectedOperationsScreen(), null),
    'notifications': ((_) => const NotificationsScreen(), null),
    'password': ((_) => const ChangePasswordScreen(), 'يحتاج إنترنت'),
    'merchant notices': (
      (_) => const NotificationSettingsScreen(workspace: 'merchant'),
      null,
    ),
    'customer notices': (
      (_) => const NotificationSettingsScreen(workspace: 'customer'),
      null,
    ),
  };

  Widget page(Widget home) => ProviderScope(
    overrides: [
      app.authControllerProvider.overrideWith(
        (ref) => _Auth(
          const app.AuthState(
            status: app.AuthStatus.localOnly,
            userId: _user,
            userType: 'merchant',
            activeBusinessId: _biz,
            businessRole: 'owner',
            businessAccessChecked: true,
          ),
        ),
      ),
      merchantControllerProvider.overrideWith((ref) => _Merchant()),
    ],
    child: MaterialApp(theme: AppTheme.lightTheme, home: home),
  );
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets('online with no session left, sign-in is what is asked for', (
    tester,
  ) async {
    NetworkStatus.debugOnline = () async => true;
    for (final (user, home) in [
      (_user, const AutomationSettingsScreen()),
      (_user, const MyPlanScreen()),
      (_user, const AccountServicesScreen()),
      (_empty, const AdvancedAccountingScreen()),
      (_empty, const ShopRequestsScreen.merchant(businessId: _biz)),
      for (final user in [_user, _empty])
        (
          user,
          const ShopRequestsScreen.customer(
            targets: [
              ShopRequestTarget(businessCustomerId: 'c1', name: 'متجر'),
            ],
          ),
        ),
      (
        _empty,
        const ShopRequestChatScreen(requestId: 'r1', workspace: 'customer'),
      ),
      (_user, const CustomerDisputesScreen()),
      (_user, const StoreCashScreen()),
      for (final user in [_user, _empty]) ...[
        (user, const StoreTeamScreen(businessId: _biz)),
        (user, const StoreInvitesScreen()),
      ],
      (
        _user,
        const CustomerAccountLedgerScreen(
          summary: CustomerBusinessSummary(
            businessCustomerId: 'c1',
            businessId: _biz,
            businessName: 'متجر',
            currencyCode: 'YER',
            currentBalance: 5,
            entryCount: 1,
          ),
        ),
      ),
    ]) {
      await tester.runAsync(() => AppDatabase.instance.bindAccount(user));
      await tester.pumpWidget(page(home));
      await settle(tester);
      expect(
        find.text(OfflineNote.signIn),
        findsWidgets,
        reason: '${home.runtimeType}',
      );
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 60));
    }
  });

  testWidgets('a profile change refused later is explained in the sheet', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const store = PendingSettings();
    await tester.runAsync(() async {
      await AppDatabase.instance.bindAccount(_user);
      await store.save(_user, SettingsSync.profileKey, {
        'display_name': 'جديد',
      });
      final item = await store.read(_user, SettingsSync.profileKey);
      await store.refuse(_user, item!, 'سبب الرفض');
    });
    await tester.pumpWidget(
      page(
        _Opens(
          (context) =>
              PersonalProfileSheet.open(context, customerWorkspace: false),
        ),
      ),
    );
    await settle(tester);
    expect(find.text('سبب الرفض'), findsOneWidget);
    await tester.tap(find.text('حسنًا'));
    await settle(tester);
    expect(find.text('سبب الرفض'), findsNothing);
    expect(
      await tester.runAsync(() => store.read(_user, SettingsSync.profileKey)),
      isNull,
    );
  });

  testWidgets('every row of the notebook settings works offline', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final ledger = LocalLedgerStore(
      factory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
      viewer: () => null,
    );
    addTearDown(() async => (await ledger.database).close());
    await tester.runAsync(() => ledger.create('دفتر البقالة', 'YER'));
    await tester.pumpWidget(page(LocalLedgerScreen(store: ledger)));
    await settle(tester);
    await tester.tap(find.byTooltip('الحساب'));
    await settle(tester);
    expect(find.textContaining('يحتاج النقل إلى إنترنت'), findsOneWidget);
    await tester.tap(find.text('الإعدادات').last);
    await settle(tester);
    for (final (row, shows) in [
      ('التبديل بين الدفاتر', 'دفاتر الحساب'),
      ('التواصل مع الدعم', 'نسخ بريد الدعم'),
      ('سياسة الخصوصية وشروط الاستخدام', 'شروط الاستخدام'),
    ]) {
      await tester.tap(find.text(row));
      await settle(tester);
      expect(find.text(shows), findsWidgets, reason: row);
      expect(find.textContaining('تعذر'), findsNothing, reason: row);
      await tester.tapAt(const Offset(195, 20));
      await settle(tester);
    }
    expect(tester.takeException(), isNull);
  });

  // With and without a saved copy; then signed in with no network, and
  // connected to a network that leads nowhere. Sessions stay once restored.
  for (final (mode, saved, token, online) in [
    ('without a copy', false, false, false),
    ('with a copy', true, false, false),
    ('signed in', true, true, false),
    ('on a dead network', true, true, true),
  ]) {
    for (final MapEntry(key: name, value: (builder, text)) in screens.entries) {
      testWidgets('$name opens offline $mode', (tester) async {
        tester.view.physicalSize = const Size(390, 1600);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        NetworkStatus.debugOnline = () async => online;
        if (token) {
          await tester.runAsync(
            () => Supabase.instance.client.auth.recoverSession(_session()),
          );
        }
        final user = saved ? _user : _empty;
        await tester.runAsync(() => AppDatabase.instance.bindAccount(user));
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              app.authControllerProvider.overrideWith(
                (ref) => _Auth(
                  app.AuthState(
                    status: token
                        ? app.AuthStatus.authenticated
                        : app.AuthStatus.localOnly,
                    userId: user,
                    userType: 'merchant',
                    activeBusinessId: _biz,
                    businessRole: 'owner',
                    businessAccessChecked: true,
                  ),
                ),
              ),
              merchantControllerProvider.overrideWith((ref) => _Merchant()),
            ],
            child: MaterialApp(
              theme: AppTheme.lightTheme,
              builder: (_, child) => Directionality(
                textDirection: TextDirection.rtl,
                child: child!,
              ),
              home: AuthRouteGuard(
                settings: const RouteSettings(
                  name: AppRoutes.businessProfileEdit,
                ),
                builder: builder,
              ),
            ),
          ),
        );
        for (var i = 0; i < 12; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 40)),
          );
          // Long enough for the client's own repeated tries to end.
          await tester.pump(Duration(milliseconds: online ? 1500 : 100));
        }
        expect(tester.takeException(), isNull);
        final texts = tester.widgetList<Text>(find.byType(Text));
        final shown = texts.map((t) => t.data ?? '').join(' | ');
        expect(shown, isNot(contains('تعذر')));
        expect(shown, isNot(contains('استعادة الاتصال')));
        expect(shown, isNot(contains('Exception')));
        expect(shown, isNot(contains('لا تملك')));
        expect(
          texts
              .where((t) => t.style?.color == AppColors.error)
              .map((t) => t.data),
          isEmpty,
        );
        expect(find.byType(CircularProgressIndicator), findsNothing);
        if (saved && text != null) expect(shown, contains(text));
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 60));
      });
    }
  }
}
