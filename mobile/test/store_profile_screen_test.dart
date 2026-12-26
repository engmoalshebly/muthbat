import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:muthbat/app/theme/app_theme.dart';
import 'package:muthbat/app/theme/app_typography.dart';
import 'package:muthbat/core/config/supabase_config.dart';
import 'package:muthbat/features/auth/presentation/controllers/auth_controller.dart';
import 'package:muthbat/features/customer/data/customer_repository.dart';
import 'package:muthbat/features/customer/data/models/customer_summary_model.dart';
import 'package:muthbat/features/customer/presentation/controllers/customer_controller.dart';
import 'package:muthbat/features/customer/presentation/screens/customer_account_ledger_screen.dart';
import 'package:muthbat/features/merchant/presentation/controllers/merchant_controller.dart';
import 'package:muthbat/features/profiles/data/profiles_repository.dart';
import 'package:muthbat/features/profiles/presentation/store_profile_screen.dart';

CustomerBusinessSummary summary(
  String currency,
  double balance, {
  String relation = 'c1',
  String name = 'بقالة الأمانة',
  String? last,
}) => CustomerBusinessSummary(
  businessCustomerId: relation,
  businessId: 'shop-$relation',
  businessName: name,
  currencyCode: currency,
  currentBalance: balance,
  entryCount: 3,
  lastEntryAt: last,
);

class _Profiles extends ProfilesRepository {
  StoreProfile? kept;
  StoreProfile? answer;
  @override
  Future<StoreProfile?> savedStore(String id) async => kept;
  @override
  Future<StoreProfile> fetchStore(String id) async {
    final store = answer;
    if (store == null) throw const SocketException('offline');
    return kept = store;
  }
}

class _Auth extends StateNotifier<AuthState> implements AuthController {
  _Auth()
    : super(const AuthState(status: AuthStatus.authenticated, userId: 'u1'));
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

class _Customer extends StateNotifier<CustomerHomeState>
    implements CustomerController {
  _Customer(super.state);
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

class _Ledger extends CustomerRepository {
  @override
  String? get userId => 'u1';
  @override
  Future<List<Map<String, dynamic>>> fetchLedgerPage({
    required String businessCustomerId,
    required String currency,
    required int offset,
  }) async => const [];
}

void main() {
  late _Profiles profiles;
  setUp(() => profiles = _Profiles());
  setUpAll(() async {
    final font = FontLoader(AppTypography.fontFamily);
    for (final name in ['Regular', 'Medium', 'Bold']) {
      font.addFont(rootBundle.load('assets/fonts/Tajawal-$name.ttf'));
    }
    await font.load();
    await initializeDateFormatting('ar');
  });

  Future<void> open(
    WidgetTester tester, {
    List<CustomerBusinessSummary>? summaries,
    bool ledger = false,
    Size size = const Size(400, 1400),
    double textScale = 1,
  }) async {
    final all = summaries ?? [summary('YER', 12500)];
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          profilesRepositoryProvider.overrideWithValue(profiles),
          authControllerProvider.overrideWith((_) => _Auth()),
          customerControllerProvider.overrideWith(
            (_) => _Customer(CustomerHomeState(summaries: all)),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            child: Directionality(
              textDirection: TextDirection.rtl,
              child: child!,
            ),
          ),
          home: ledger
              ? CustomerAccountLedgerScreen(
                  summary: all.first,
                  repository: _Ledger(),
                )
              : StoreProfileScreen(summary: all.first),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('tapping the store name in the statement opens its profile', (
    tester,
  ) async {
    SupabaseConfig.cloudReady = true;
    addTearDown(() => SupabaseConfig.cloudReady = false);
    await open(tester, ledger: true);
    expect(find.byTooltip('الإبلاغ عن المتجر'), findsNothing);
    await tester.tap(find.byTooltip('بروفايل المتجر'));
    await tester.pumpAndSettle();
    expect(find.byType(StoreProfileScreen), findsOneWidget);
  });

  testWidgets('shows one balance per currency of this store only', (
    tester,
  ) async {
    await open(
      tester,
      summaries: [
        summary('YER', 12500, last: '2026-01-05T10:00:00Z'),
        summary(
          'SAR',
          -40,
          last: DateTime.now()
              .subtract(const Duration(minutes: 1))
              .toIso8601String(),
        ),
        summary('YER', 777, relation: 'c2', name: 'متجر آخر'),
      ],
    );
    expect(find.text('المستحق عليك'), findsOneWidget);
    expect(find.textContaining('12,500'), findsOneWidget);
    expect(find.text('رصيدك لدى المتجر'), findsOneWidget);
    expect(find.textContaining('777'), findsNothing);
    expect(find.text('آخر حركة'), findsOneWidget);
    expect(find.textContaining('2026/01/05'), findsNothing);
  });

  testWidgets('the store itself: type, place, since', (tester) async {
    profiles.answer = StoreProfile(
      name: 'بقالة الأمانة',
      businessType: 'مواد غذائية',
      city: 'صنعاء',
      address: 'شارع حدة',
      contactPhone: '777 123 456 / 01 234567',
      since: DateTime(2026, 3, 5),
    );
    await open(tester);
    expect(find.text('مواد غذائية • صنعاء، شارع حدة'), findsOneWidget);
    expect(find.text('تتعامل معه منذ'), findsOneWidget);
    expect(find.text('مارس 2026'), findsOneWidget);
    expect(find.text('اتصال'), findsOneWidget);
    expect(find.text('مراسلة'), findsOneWidget);
  });

  testWidgets(
    'empty address, city and phone leave no blank rows or call button',
    (tester) async {
      profiles.answer = const StoreProfile(name: 'بقالة الأمانة');
      await open(tester);
      expect(find.text('اتصال'), findsNothing);
      expect(find.text('تتعامل معه منذ'), findsNothing);
      expect(find.text('آخر حركة'), findsNothing);
      expect(find.textContaining('•'), findsNothing);
    },
  );

  testWidgets('disputes read «1 بانتظار رد المتجر • 2 بانتظار ردك»', (
    tester,
  ) async {
    profiles.answer = const StoreProfile(
      name: 'بقالة الأمانة',
      disputesWaitingStore: 1,
      disputesWaitingMe: 2,
    );
    await open(tester);
    expect(find.text('اعتراضاتك'), findsOneWidget);
    expect(find.text('1 بانتظار رد المتجر • 2 بانتظار ردك'), findsOneWidget);
  });

  testWidgets('no dispute row when there are none', (tester) async {
    profiles.answer = const StoreProfile(name: 'بقالة الأمانة');
    await open(tester);
    expect(find.text('اعتراضاتك'), findsNothing);
  });

  testWidgets(
    'never opened before and offline: name and balances from the phone',
    (tester) async {
      await open(tester);
      expect(find.text('بقالة الأمانة'), findsOneWidget);
      expect(find.textContaining('12,500'), findsOneWidget);
      expect(find.textContaining('تعذر'), findsNothing);
    },
  );

  testWidgets('offline keeps the store as it was last seen', (tester) async {
    profiles.kept = const StoreProfile(name: 'بقالة الأمانة', city: 'صنعاء');
    await open(tester);
    expect(find.text('صنعاء'), findsOneWidget);
  });

  testWidgets('reporting the store still works from the profile', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(find.text('الإبلاغ عن المتجر'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
  });

  testWidgets(
    'a long name at text scale 2 on a 320 wide phone does not overflow',
    (tester) async {
      const name = 'مؤسسة الأمانة الحديثة للمواد الغذائية والاستهلاكية';
      profiles.answer = StoreProfile(
        name: name,
        businessType: 'مواد غذائية واستهلاكية بالجملة والتجزئة',
        city: 'صنعاء',
        address: 'شارع حدة، جوار الجامع الكبير، الدور الأرضي',
        contactPhone: '777123456',
        since: DateTime(2026, 3, 5),
        disputesWaitingStore: 11,
        disputesWaitingMe: 12,
      );
      await open(
        tester,
        summaries: [
          summary('YER', 123456789.25, name: name),
          summary('SAR', -9999999, name: name),
        ],
        size: const Size(320, 3000),
        textScale: 2,
      );
      expect(tester.takeException(), isNull);
    },
  );

  test('missingStoreFields lists المدينة، العنوان، رقم التواصل، الشعار', () {
    expect(missingStoreFields(const MerchantDashboardState(businessId: 'b')), [
      'المدينة',
      'العنوان',
      'رقم التواصل',
      'الشعار',
    ]);
    expect(
      missingStoreFields(
        const MerchantDashboardState(
          businessId: 'b',
          businessCity: 'صنعاء',
          businessAddress: ' ',
          businessContactPhone: '777123456',
          businessLogoPath: 'b/logo.png',
        ),
      ),
      ['العنوان'],
    );
    expect(
      missingStoreFields(
        MerchantDashboardState(
          businessId: 'b',
          businessCity: 'صنعاء',
          businessAddress: 'حدة',
          businessContactPhone: '777123456',
          // Chosen offline, not uploaded yet.
          businessLogoPreview: Uint8List(1),
        ),
      ),
      isEmpty,
    );
    expect(missingStoreFields(const MerchantDashboardState()), isEmpty);
  });
}
