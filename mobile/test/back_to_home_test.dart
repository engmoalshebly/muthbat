import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:muthbat/app/router/app_routes.dart';
import 'package:muthbat/app/theme/app_theme.dart';
import 'package:muthbat/core/config/supabase_config.dart';
import 'package:muthbat/features/auth/presentation/controllers/auth_controller.dart';
import 'package:muthbat/features/auth/presentation/screens/login_screen.dart';
import 'package:muthbat/features/auth/presentation/screens/register_screen.dart';
import 'package:muthbat/features/customer/presentation/controllers/customer_controller.dart';
import 'package:muthbat/features/customer/presentation/screens/customer_home_screen.dart';
import 'package:muthbat/features/local_ledger/local_ledger_screen.dart';
import 'package:muthbat/features/local_ledger/local_ledger_store.dart';
import 'package:muthbat/features/merchant/presentation/controllers/merchant_controller.dart';
import 'package:muthbat/features/merchant/presentation/screens/business_setup_screen.dart';
import 'package:muthbat/features/merchant/presentation/screens/merchant_home_screen.dart';
import 'package:muthbat/shared/widgets/muthbat_bottom_nav.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Auth extends StateNotifier<AuthState> implements AuthController {
  _Auth(super.state);
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

class _Merchant extends StateNotifier<MerchantDashboardState>
    implements MerchantController {
  _Merchant()
    : super(
        const MerchantDashboardState(
          businessId: 'b1',
          businessName: 'بقالة المدينة',
        ),
      );
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      invocation.memberName == #hasLocalReport
      ? true
      : invocation.memberName == #clearReportEntries
      ? null
      : Future<void>.value();
}

class _Customer extends StateNotifier<CustomerHomeState>
    implements CustomerController {
  _Customer() : super(const CustomerHomeState());
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

const _signedOut = AuthState(status: AuthStatus.unauthenticated);
const _signedIn = AuthState(
  status: AuthStatus.localOnly,
  userId: 'u1',
  activeBusinessId: 'b1',
  businessRole: 'owner',
);

/// Whether the app asked the system to close it.
int _exits = 0;

/// The system back button.
Future<void> _back(WidgetTester tester) async {
  await tester.binding.handlePopRoute();
  await tester.pumpAndSettle();
}

/// Real screens for [real]; any other route is a page showing its name.
Widget _app({
  required String route,
  Object? arguments,
  AuthState auth = _signedOut,
  Set<String> real = const {},
  Widget Function()? first,
}) => ProviderScope(
  overrides: [
    authControllerProvider.overrideWith((ref) => _Auth(auth)),
    merchantControllerProvider.overrideWith((ref) => _Merchant()),
    customerControllerProvider.overrideWith((ref) => _Customer()),
  ],
  child: MaterialApp(
    theme: AppTheme.lightTheme,
    builder: (_, child) =>
        Directionality(textDirection: TextDirection.rtl, child: child!),
    onGenerateInitialRoutes: (_) => [
      _page(RouteSettings(name: route, arguments: arguments), {
        ...real,
        route,
      }, first),
    ],
    onGenerateRoute: (settings) => _page(settings, real, null),
  ),
);

Route<dynamic> _page(
  RouteSettings settings,
  Set<String> real,
  Widget Function()? first,
) => first != null
    ? MaterialPageRoute<void>(settings: settings, builder: (_) => first())
    : real.contains(settings.name)
    ? AppRoutes.onGenerateRoute(settings)
    : MaterialPageRoute<void>(
        settings: settings,
        builder: (_) => Scaffold(body: Text('page ${settings.name}')),
      );

int _tab(WidgetTester tester) =>
    tester.widget<MuthbatBottomNav>(find.byType(MuthbatBottomNav)).currentIndex;

void main() {
  setUpAll(() async {
    await initializeDateFormatting('ar');
    sqfliteFfiInit();
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    _exits = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'SystemNavigator.pop') _exits++;
          return null;
        });
  });

  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null),
  );

  void bigScreen(WidgetTester tester) {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  for (final tab in [1, 2, 3]) {
    testWidgets('merchant: back on tab $tab returns to the home tab', (
      tester,
    ) async {
      bigScreen(tester);
      await tester.pumpWidget(
        _app(
          route: AppRoutes.merchantHome,
          auth: _signedIn,
          first: () => MerchantHomeScreen(initialTab: tab),
        ),
      );
      await tester.pumpAndSettle();
      expect(_tab(tester), tab);
      await _back(tester);
      expect(_exits, 0);
      expect(_tab(tester), 0);
      // The home tab itself leaves the app, as usual on Android.
      await _back(tester);
      expect(_exits, 1);
    });

    testWidgets('customer: back on tab $tab returns to the home tab', (
      tester,
    ) async {
      bigScreen(tester);
      await tester.pumpWidget(
        _app(
          route: AppRoutes.customerHome,
          auth: _signedIn,
          first: () => CustomerHomeScreen(initialTab: tab),
        ),
      );
      await tester.pumpAndSettle();
      expect(_tab(tester), tab);
      await _back(tester);
      expect(_exits, 0);
      expect(_tab(tester), 0);
      await _back(tester);
      expect(_exits, 1);
    });
  }

  testWidgets('local notebook: back on another tab returns to its first page', (
    tester,
  ) async {
    bigScreen(tester);
    final store = LocalLedgerStore(
      factory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
    );
    addTearDown(() async => (await store.database).close());
    await tester.runAsync(() => store.create('دفتر البقالة', 'YER'));
    await tester.pumpWidget(
      _app(
        route: AppRoutes.localLedger,
        first: () => LocalLedgerScreen(store: store),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('الحساب'));
    await tester.pumpAndSettle();
    expect(find.text('إدارة الحساب'), findsOneWidget);
    await _back(tester);
    expect(_exits, 0);
    expect(find.text('إدارة الحساب'), findsNothing);
  });

  testWidgets('welcome: back retraces the steps before leaving', (
    tester,
  ) async {
    bigScreen(tester);
    await tester.pumpWidget(_app(route: AppRoutes.welcome));
    await tester.pumpAndSettle();
    await tester.tap(find.text('التالي'));
    await tester.pumpAndSettle();
    expect(find.text('سجّلها في لحظتها'), findsOneWidget);
    await tester.tap(find.text('تخطي المقدمة'));
    await tester.pumpAndSettle();
    expect(find.text('صاحب متجر'), findsOneWidget);
    await _back(tester);
    expect(_exits, 0);
    expect(find.text('صاحب متجر'), findsNothing);
    for (var i = 0; i < 3 && _exits == 0; i++) {
      await _back(tester);
    }
    expect(find.text('كل حق… مُثبَت'), findsOneWidget);
    expect(_exits, 1);
  });

  testWidgets('sign-up opened from welcome goes back to the choice', (
    tester,
  ) async {
    bigScreen(tester);
    await tester.pumpWidget(
      _app(route: AppRoutes.welcome, real: {AppRoutes.register}),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('تخطي المقدمة'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('صاحب متجر'));
    await tester.pumpAndSettle();
    expect(find.byType(RegisterScreen), findsOneWidget);
    await _back(tester);
    expect(_exits, 0);
    expect(find.byType(RegisterScreen), findsNothing);
    // The choice works again.
    await tester.tap(find.text('زبون'));
    await tester.pumpAndSettle();
    expect(find.byType(RegisterScreen), findsOneWidget);
  });

  testWidgets('sign-in left alone by a sign-out goes back to the notebook', (
    tester,
  ) async {
    bigScreen(tester);
    await tester.pumpWidget(
      _app(
        route: '/first',
        real: {AppRoutes.login},
        first: () => const Text('first'),
      ),
    );
    await tester.pumpAndSettle();
    tester
        .state<NavigatorState>(find.byType(Navigator))
        .pushNamedAndRemoveUntil(AppRoutes.login, (_) => false);
    await tester.pumpAndSettle();
    expect(find.byType(LoginScreen), findsOneWidget);
    await _back(tester);
    expect(_exits, 0);
    expect(find.text('page ${AppRoutes.localLedger}'), findsOneWidget);
  });

  testWidgets('sign-in opened from a page goes back to that page', (
    tester,
  ) async {
    bigScreen(tester);
    await tester.pumpWidget(
      _app(
        route: '/start',
        real: {AppRoutes.login},
        first: () => const Text('start'),
      ),
    );
    tester
        .state<NavigatorState>(find.byType(Navigator))
        .pushNamed(AppRoutes.login);
    await tester.pumpAndSettle();
    await _back(tester);
    expect(_exits, 0);
    expect(find.text('start'), findsOneWidget);
  });

  testWidgets('store setup goes back to the notebook', (tester) async {
    bigScreen(tester);
    await tester.pumpWidget(
      _app(
        route: AppRoutes.businessSetup,
        first: () => const BusinessSetupScreen(),
      ),
    );
    await tester.pumpAndSettle();
    await _back(tester);
    expect(_exits, 0);
    expect(find.text('page ${AppRoutes.localLedger}'), findsOneWidget);
  });

  testWidgets('a refused screen with nothing under it goes to the notebook', (
    tester,
  ) async {
    bigScreen(tester);
    // Without a cloud, the guard refuses every account screen.
    expect(SupabaseConfig.cloudReady, isFalse);
    await tester.pumpWidget(_app(route: AppRoutes.merchantHome));
    await tester.pumpAndSettle();
    expect(find.text('الوصول للحساب'), findsOneWidget);
    await _back(tester);
    expect(_exits, 0);
    expect(find.text('page ${AppRoutes.localLedger}'), findsOneWidget);
  });
}
