import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:muthbat/app/router/app_routes.dart';
import 'package:muthbat/app/router/auth_route_guard.dart';
import 'package:muthbat/app/theme/app_theme.dart';
import 'package:muthbat/core/config/supabase_config.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/core/finance/money.dart';
import 'package:muthbat/features/auth/presentation/controllers/auth_controller.dart';
import 'package:muthbat/features/merchant/data/merchant_repository.dart';
import 'package:muthbat/features/merchant/data/models/business_customer_model.dart';
import 'package:muthbat/features/merchant/data/models/ledger_entry_model.dart';
import 'package:muthbat/features/merchant/presentation/controllers/merchant_controller.dart';
import 'package:muthbat/features/merchant/presentation/screens/customer_ledger_screen.dart';
import 'package:muthbat/features/merchant/presentation/screens/merchant_home_screen.dart';
import 'package:muthbat/features/store_cash/data/store_cash_entry.dart';
import 'package:muthbat/features/store_cash/data/store_cash_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _user = 'c6900000-0000-0000-0000-000000000001';
const _biz = 'c6900000-0000-0000-0000-0000000000b1';

class _Auth extends StateNotifier<AuthState> implements AuthController {
  _Auth(super.state);
  @override
  bool get canRenewSession => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

class _Merchant extends StateNotifier<MerchantDashboardState>
    implements MerchantController {
  _Merchant(super.state);
  @override
  bool get hasLocalReport => true;
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

class _Repository extends MerchantRepository {
  _Repository() : super(requestSync: () {});
  @override
  Future<BusinessCustomerModel?> getCustomer(String customerId) async =>
      _customer;
  @override
  Future<List<LedgerEntryModel>> getLedgerEntries(
    String businessCustomerId, {
    String? currencyCode,
  }) async => [
    LedgerEntryModel.fromMap(const {
      'id': 'e1',
      'business_id': _biz,
      'business_customer_id': 'c1',
      'entry_type': 'debt',
      'direction': 'debit',
      'amount': 100,
      'currency_code': 'YER',
      'description': 'بضاعة',
      'occurred_at': '2026-12-20T10:00:00Z',
      'sync_status': 'synced',
    }),
  ];
}

const _customer = BusinessCustomerModel(
  id: 'c1',
  businessId: _biz,
  localDisplayName: 'سالم',
  currencyBalances: {'YER': 100},
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await initializeDateFormatting('ar');
    final font = FontLoader('Tajawal');
    for (final weight in ['Regular', 'Medium', 'Bold']) {
      final file = File('assets/fonts/Tajawal-$weight.ttf');
      font.addFont(file.readAsBytes().then(ByteData.sublistView));
    }
    await font.load();
    sqfliteFfiInit();
    AppDatabase.debugDatabaseFactory = databaseFactoryFfi;
    final folder = await Directory.systemTemp.createTemp('store-roles-');
    await databaseFactoryFfi.setDatabasesPath(folder.path);
    await AppDatabase.instance.bindAccount(_user);
    await StoreCashRepository.instance.add(
      _user,
      businessId: _biz,
      kind: CashEntryKind.expense,
      category: 'rent',
      amount: Money.fromText('700'),
      currency: 'YER',
      paymentMethod: 'cash',
      date: DateUtils.dateOnly(DateTime.now()),
    );
  });
  tearDownAll(() => AppDatabase.instance.lockAccount());

  Future<void> show(
    WidgetTester tester,
    String role,
    Widget home, {
    double height = 900,
  }) async {
    tester.view.physicalSize = Size(390, height);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        key: UniqueKey(),
        overrides: [
          merchantRepositoryProvider.overrideWithValue(_Repository()),
          authControllerProvider.overrideWith(
            (_) => _Auth(
              AuthState(
                status: AuthStatus.authenticated,
                userId: _user,
                userType: 'merchant',
                activeBusinessId: _biz,
                businessRole: role,
                businessAccessChecked: true,
              ),
            ),
          ),
          merchantControllerProvider.overrideWith(
            (_) => _Merchant(
              MerchantDashboardState(
                businessId: _biz,
                businessName: 'بقالتي',
                isBusinessOwner: role == 'owner',
                supportedCurrencies: const ['YER'],
              ),
            ),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          builder: (_, child) =>
              Directionality(textDirection: TextDirection.rtl, child: child!),
          home: home,
        ),
      ),
    );
    for (var i = 0; i < 8; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 60));
  }

  testWidgets('profit is for those who keep the books', (tester) async {
    for (final (role, sees) in [
      ('owner', true),
      ('accountant', true),
      ('cashier', false),
    ]) {
      await show(
        tester,
        role,
        const MerchantHomeScreen(initialTab: 2),
        height: 3000,
      );
      expect(
        find.textContaining('خسارة'),
        sees ? findsWidgets : findsNothing,
        reason: role,
      );
      expect(tester.takeException(), isNull, reason: role);
      await close(tester);
    }
  });

  testWidgets('only the owner manages the team; staff record expenses', (
    tester,
  ) async {
    for (final (role, team, cash) in [
      ('owner', true, true),
      ('admin', false, true),
      ('cashier', false, true),
      ('viewer', false, false),
    ]) {
      await show(
        tester,
        role,
        const MerchantHomeScreen(initialTab: 3),
        height: 3000,
      );
      expect(
        find.text('الموظفون'),
        team ? findsOneWidget : findsNothing,
        reason: role,
      );
      expect(
        find.text('المصروفات والدخل'),
        cash ? findsOneWidget : findsNothing,
        reason: role,
      );
      await close(tester);
    }
  });

  testWidgets('the home shortcuts fit a small phone', (tester) async {
    tester.view.physicalSize = const Size(320, 1400);
    await show(tester, 'owner', const MerchantHomeScreen(), height: 1400);
    tester.view.physicalSize = const Size(320, 1400);
    await tester.pump();
    expect(find.text('المصروفات'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await close(tester);
  });

  testWidgets('a cashier is not offered what the server refuses', (
    tester,
  ) async {
    for (final (role, allowed) in [('accountant', true), ('cashier', false)]) {
      await show(tester, role, const CustomerLedgerScreen(customer: _customer));
      final matcher = allowed ? findsOneWidget : findsNothing;
      expect(find.byTooltip('تصدير كشف حساب'), matcher, reason: role);
      await tester.tap(find.text('إضافة عملية').last);
      await tester.pumpAndSettle();
      expect(find.text('تسجيل دين'), findsOneWidget);
      expect(find.text('إضافة خصم'), matcher, reason: role);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      await tester.longPress(find.text('بضاعة').first);
      await tester.pumpAndSettle();
      expect(find.text('تعديل القيد (المبلغ أو البيان)'), findsOneWidget);
      expect(find.text('عكس القيد (إلغاء العملية)'), matcher, reason: role);
      await close(tester);
      await show(tester, role, const MerchantHomeScreen());
      expect(find.text('كشف حساب'), matcher, reason: role);
      expect(find.text('عميل جديد'), findsOneWidget);
      expect(find.text('بلاغات السداد'), findsOneWidget);
      await close(tester);
    }
  });

  testWidgets('each role opens its own pages only', (tester) async {
    SupabaseConfig.cloudReady = true;
    addTearDown(() => SupabaseConfig.cloudReady = false);
    for (final (role, route, opens) in [
      ('cashier', AppRoutes.rejectedOperations, true),
      ('cashier', AppRoutes.storeCash, true),
      ('cashier', AppRoutes.currencySettings, false),
      ('accountant', AppRoutes.businessProfileEdit, false),
      ('admin', AppRoutes.businessProfileEdit, true),
      ('admin', AppRoutes.currencySettings, true),
    ]) {
      await show(
        tester,
        role,
        AuthRouteGuard(
          settings: RouteSettings(name: route),
          builder: (_) => const Text('opened'),
        ),
      );
      expect(
        find.text('opened'),
        opens ? findsOneWidget : findsNothing,
        reason: '$role $route',
      );
    }
    await close(tester);
  });
}
