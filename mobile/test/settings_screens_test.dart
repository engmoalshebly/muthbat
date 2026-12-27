import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:muthbat/app/theme/app_theme.dart';
import 'package:muthbat/features/auth/presentation/controllers/auth_controller.dart';
import 'package:muthbat/features/customer/data/models/customer_summary_model.dart';
import 'package:muthbat/features/customer/presentation/controllers/customer_controller.dart';
import 'package:muthbat/features/customer/presentation/screens/customer_home_screen.dart';
import 'package:muthbat/features/local_ledger/local_ledger_screen.dart';
import 'package:muthbat/features/local_ledger/local_ledger_store.dart';
import 'package:muthbat/features/merchant/presentation/controllers/merchant_controller.dart';
import 'package:muthbat/features/merchant/presentation/screens/merchant_home_screen.dart';
import 'package:muthbat/features/profiles/presentation/profile_sharing_card.dart';
import 'package:muthbat/shared/widgets/account_components.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/database_answer.dart';

class _Auth extends StateNotifier<AuthState> implements AuthController {
  _Auth(super.state);
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

class _Merchant extends StateNotifier<MerchantDashboardState>
    implements MerchantController {
  _Merchant(super.state);
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

class _Customer extends StateNotifier<CustomerHomeState>
    implements CustomerController {
  _Customer(super.state);
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

Widget _app(Widget home, {double textScale = 1}) => MaterialApp(
  debugShowCheckedModeBanner: false,
  theme: AppTheme.lightTheme,
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(
      context,
    ).copyWith(textScaler: TextScaler.linear(textScale)),
    child: Directionality(textDirection: TextDirection.rtl, child: child!),
  ),
  home: home,
);

Widget merchantSettings({String role = 'owner', double textScale = 1}) =>
    ProviderScope(
      overrides: [
        authControllerProvider.overrideWith(
          (ref) => _Auth(
            AuthState(
              status: AuthStatus.localOnly,
              userId: 'u1',
              displayName: 'محمد علي',
              phoneNumber: '967700000001',
              activeBusinessId: 'b1',
              businessRole: role,
            ),
          ),
        ),
        merchantControllerProvider.overrideWith(
          (ref) => _Merchant(
            const MerchantDashboardState(
              businessId: 'b1',
              businessName: 'بقالة المدينة',
              businessCity: 'عدن',
              totalCustomerCount: 24,
              supportedCurrencies: ['YER', 'SAR', 'USD'],
            ),
          ),
        ),
      ],
      child: _app(
        const MerchantHomeScreen(initialTab: 3),
        textScale: textScale,
      ),
    );

Widget customerSettings({double textScale = 1}) => ProviderScope(
  overrides: [
    authControllerProvider.overrideWith(
      (ref) => _Auth(
        const AuthState(
          status: AuthStatus.localOnly,
          userId: 'u1',
          customerDisplayName: 'أحمد سالم',
          customerCity: 'عدن',
          phoneNumber: '967700000002',
        ),
      ),
    ),
    customerControllerProvider.overrideWith(
      (ref) => _Customer(
        const CustomerHomeState(
          summaries: [
            // One store, two currencies.
            CustomerBusinessSummary(
              businessCustomerId: 'c1',
              businessId: 'b1',
              businessName: 'بقالة المدينة',
              currencyCode: 'YER',
              currentBalance: 6000,
              entryCount: 3,
            ),
            CustomerBusinessSummary(
              businessCustomerId: 'c1',
              businessId: 'b1',
              businessName: 'بقالة المدينة',
              currencyCode: 'SAR',
              currentBalance: 100,
              entryCount: 2,
            ),
          ],
        ),
      ),
    ),
  ],
  child: _app(
    const CustomerHomeScreen(initialTab: customerSettingsTab),
    textScale: textScale,
  ),
);

/// The customer workspace's settings tab.
const customerSettingsTab = 3;

/// A store holding one small notebook.
Future<LocalLedgerStore> localStore(WidgetTester tester) async {
  final store = LocalLedgerStore(
    factory: databaseFactoryFfi,
    databasePath: inMemoryDatabasePath,
  );
  addTearDown(() async => (await store.database).close());
  await tester.runAsync(() async {
    await store.create('دفتر البقالة', 'YER');
    await store.record(
      description: 'قيد اختبار',
      customerName: 'أحمد',
      type: 'debt',
      amount: '50',
    );
  });
  return store;
}

Widget localLedger(LocalLedgerStore store, {double textScale = 1}) =>
    _app(LocalLedgerScreen(store: store), textScale: textScale);

Future<void> settleLocal(WidgetTester tester) async {
  for (var i = 0; i < 20; i++) {
    await tester.runAsync(() => databaseAnswer(10));
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

void useScreen(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

/// Each section's title with its options, top to bottom.
List<(String?, List<String>)> sections(WidgetTester tester) => [
  for (final group in tester.widgetList<AccountOptionGroup>(
    find.byType(AccountOptionGroup),
  ))
    (
      group.title,
      [
        for (final option in group.children)
          option is ProfileSharingOption
              ? 'إظهار بياناتي للمتاجر المربوطة'
              : (option as AccountOption).title,
      ],
    ),
];

void main() {
  sqfliteFfiInit();
  setUpAll(() async {
    await initializeDateFormatting('ar');
    // The app's own font, so lines wrap as they do on a phone.
    final font = FontLoader('Tajawal');
    for (final weight in ['Regular', 'Medium', 'Bold']) {
      font.addFont(rootBundle.load('assets/fonts/Tajawal-$weight.ttf'));
    }
    await font.load();
  });

  testWidgets('owner settings are ordered in sections', (tester) async {
    useScreen(tester, const Size(390, 1800));
    await tester.pumpWidget(merchantSettings());
    await tester.pump(const Duration(milliseconds: 100));
    final shown = sections(tester);
    expect(shown.map((s) => s.$1), [
      'المتجر',
      'العملاء والتنبيهات',
      'حسابي والحماية',
      'المساعدة',
      null,
    ]);
    expect(shown.first.$2, [
      'بيانات المتجر',
      'العملات',
      'الموظفون',
      'المصروفات والدخل',
      'المحاسبة المتقدمة وميزان المراجعة',
      'خطتي',
    ]);
    expect(shown.last.$2, ['تسجيل الخروج', 'حذف الحساب']);
    expect(
      find.text(
        'أكمل بيانات متجرك ليراها زبائنك: العنوان، رقم التواصل، الشعار',
      ),
      findsOneWidget,
    );
    expect(find.byTooltip('تعديل بيانات المتجر'), findsOneWidget);
    expect(find.text('المالك'), findsOneWidget);
    expect(find.text('24'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a cashier only records expenses and cannot edit the store', (
    tester,
  ) async {
    useScreen(tester, const Size(390, 1800));
    await tester.pumpWidget(merchantSettings(role: 'cashier'));
    await tester.pump(const Duration(milliseconds: 100));
    final store = sections(tester).first;
    expect(store.$1, 'المتجر');
    expect(store.$2, ['المصروفات والدخل']);
    expect(find.byTooltip('تعديل بيانات المتجر'), findsNothing);
    expect(find.text('العملاء والتنبيهات'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('customer settings are ordered in sections', (tester) async {
    useScreen(tester, const Size(390, 1800));
    await tester.pumpWidget(customerSettings());
    await tester.pump(const Duration(milliseconds: 100));
    final shown = sections(tester);
    expect(shown.map((s) => s.$1), [
      'المتاجر والتنبيهات',
      'حسابي والحماية',
      'المساعدة',
      null,
    ]);
    expect(shown[1].$2.take(2), [
      'الملف الشخصي للعميل',
      'إظهار بياناتي للمتاجر المربوطة',
    ]);
    expect(shown.last.$2, ['تسجيل الخروج', 'حذف الحساب']);
    expect(find.byTooltip('تعديل الملف الشخصي'), findsOneWidget);
    expect(
      tester.widget<AccountIdentity>(find.byType(AccountIdentity)).stats.first,
      ('المتاجر', '1'),
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('local notebook account and settings share the layout', (
    tester,
  ) async {
    useScreen(tester, const Size(390, 1500));
    final store = await localStore(tester);
    await tester.pumpWidget(localLedger(store));
    await settleLocal(tester);
    await tester.tap(find.byTooltip('الحساب'));
    await tester.pumpAndSettle();
    expect(sections(tester).map((s) => s.$1), [
      'بيانات الدفتر',
      'إدارة الدفتر',
    ]);
    await tester.tap(find.text('الإعدادات'));
    await tester.pumpAndSettle();
    expect(sections(tester).map((s) => s.$1), [
      'دفاتر الحساب',
      'النسخ الاحتياطي والاستعادة',
      'الحماية',
      'المساعدة',
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a notebook with two currencies says so', (tester) async {
    useScreen(tester, const Size(390, 1500));
    final store = await localStore(tester);
    await tester.runAsync(
      () => store.record(
        description: 'قيد بعملة أخرى',
        customerName: 'سالم',
        type: 'debt',
        amount: '10',
        currency: 'SAR',
      ),
    );
    await tester.pumpWidget(localLedger(store));
    await settleLocal(tester);
    await tester.tap(find.byTooltip('الحساب'));
    await tester.pumpAndSettle();
    expect(find.text('متعدد العملات'), findsOneWidget);
  });

  testWidgets('large text on a narrow phone does not overflow', (tester) async {
    useScreen(tester, const Size(320, 5000));
    await tester.pumpWidget(merchantSettings(textScale: 2));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('حذف الحساب'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('rows of a group open, and an unavailable one does not', (
    tester,
  ) async {
    var opened = 0;
    await tester.pumpWidget(
      _app(
        Scaffold(
          body: AccountOptionGroup(
            title: 'قسم',
            children: [
              AccountOption(
                icon: Icons.lock_outline,
                title: 'متاح',
                subtitle: 'يفتح',
                onTap: () => opened++,
              ),
              const AccountOption(
                icon: Icons.lock_outline,
                title: 'غير متاح',
                subtitle: 'لا يفتح',
                onTap: null,
              ),
              const AccountOption.info(
                icon: Icons.people_outline,
                title: 'العملاء',
                subtitle: '٣ عملاء',
              ),
            ],
          ),
        ),
      ),
    );
    await tester.tap(find.text('متاح'));
    await tester.tap(find.text('غير متاح'));
    await tester.tap(find.text('العملاء'));
    expect(opened, 1);
    expect(find.byType(Divider), findsNWidgets(2));
    expect(find.byIcon(Icons.chevron_right_rounded), findsNWidgets(2));
  });
}
