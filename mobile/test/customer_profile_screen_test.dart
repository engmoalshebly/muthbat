import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:muthbat/app/theme/app_theme.dart';
import 'package:muthbat/app/theme/app_typography.dart';
import 'package:muthbat/core/config/supabase_config.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/features/auth/presentation/controllers/auth_controller.dart';
import 'package:muthbat/features/merchant/data/merchant_repository.dart';
import 'package:muthbat/features/merchant/data/models/business_customer_model.dart';
import 'package:muthbat/features/merchant/data/models/dispute_model.dart';
import 'package:muthbat/features/merchant/data/models/ledger_entry_model.dart';
import 'package:muthbat/features/merchant/presentation/controllers/merchant_controller.dart';
import 'package:muthbat/features/merchant/presentation/screens/customer_ledger_screen.dart';
import 'package:muthbat/features/profiles/data/profiles_repository.dart';
import 'package:muthbat/features/profiles/presentation/customer_profile_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

BusinessCustomerModel customer({
  String name = 'محمد البقال',
  String link = 'linked',
  bool archived = false,
  String? phone = '+967777123456',
  Map<String, double> balances = const {'YER': 12500},
  String? note,
  double? limit,
}) => BusinessCustomerModel(
  id: 'c1',
  businessId: 'shop',
  localDisplayName: name,
  linkStatus: link,
  isArchived: archived,
  phone: phone,
  currencyBalances: balances,
  localNote: note,
  creditLimit: limit,
  createdAt: '2026-03-05T10:00:00Z',
);

LedgerEntryModel entry(
  String id,
  String type,
  double amount, {
  String currency = 'YER',
  required DateTime at,
  String? due,
}) => LedgerEntryModel(
  id: id,
  businessId: 'shop',
  businessCustomerId: 'c1',
  entryType: type,
  direction: type == 'debt' ? 'debit' : 'credit',
  amount: amount,
  currencyCode: currency,
  description: 'x',
  occurredAt: at.toIso8601String(),
  dueDate: due,
  clientRequestId: '',
);

class _Merchant extends MerchantRepository {
  _Merchant(this.saved) : super(requestSync: () {});
  BusinessCustomerModel saved;
  List<LedgerEntryModel> entries = [];
  List<DisputeModel> disputes = [];
  @override
  Future<BusinessCustomerModel?> getCustomer(String customerId) async => saved;
  @override
  Future<List<LedgerEntryModel>> getLedgerEntries(
    String businessCustomerId, {
    String? currencyCode,
  }) async => entries;
  @override
  Future<List<DisputeModel>> getCachedDisputes(String businessId) async =>
      disputes;
}

class _Profiles extends ProfilesRepository {
  SharedCustomerProfile? kept;
  SharedCustomerProfile? answer;
  bool offline = false;
  int asked = 0;
  @override
  Future<SharedCustomerProfile?> savedCustomer(String id) async => kept;
  @override
  Future<SharedCustomerProfile?> fetchCustomer(String id) async {
    asked++;
    if (offline) throw const SocketException('offline');
    return kept = answer;
  }

  @override
  Future<Uint8List?> customerPhoto(String avatarPath) async =>
      offline ? null : _pixel;
}

final _pixel = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
);

class _Auth extends StateNotifier<AuthState> implements AuthController {
  _Auth()
    : super(const AuthState(status: AuthStatus.authenticated, userId: 'u1'));
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

class _Controller extends MerchantController {
  _Controller(super.repository, super.state) : super.forTesting();
}

const _shared = SharedCustomerProfile(
  accountName: 'محمد صالح',
  city: 'صنعاء',
  avatarPath: 'u/a.jpg',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final font = FontLoader(AppTypography.fontFamily);
    for (final name in ['Regular', 'Medium', 'Bold']) {
      font.addFont(rootBundle.load('assets/fonts/Tajawal-$name.ttf'));
    }
    await font.load();
    SharedPreferences.setMockInitialValues({});
    await initializeDateFormatting('ar');
    sqfliteFfiInit();
    AppDatabase.debugDatabaseFactory = databaseFactoryFfiNoIsolate;
    final folder = await Directory.systemTemp.createTemp('customer-profile-');
    await databaseFactoryFfiNoIsolate.setDatabasesPath(folder.path);
    await AppDatabase.instance.bindAccount(
      'f7300000-0000-0000-0000-000000000001',
    );
  });
  tearDownAll(() => AppDatabase.instance.lockAccount());

  late _Profiles profiles;
  setUp(() => profiles = _Profiles());

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  Future<void> open(
    WidgetTester tester,
    _Merchant merchant, {
    bool owner = true,
    bool ledger = false,
    Size size = const Size(400, 1400),
    double textScale = 1,
    Future<void> Function()? onEdit,
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          merchantRepositoryProvider.overrideWithValue(merchant),
          profilesRepositoryProvider.overrideWithValue(profiles),
          authControllerProvider.overrideWith((_) => _Auth()),
          merchantControllerProvider.overrideWith(
            (_) => _Controller(
              merchant,
              MerchantDashboardState(
                businessId: 'shop',
                isBusinessOwner: owner,
              ),
            ),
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
              ? CustomerLedgerScreen(customer: merchant.saved)
              : CustomerProfileScreen(
                  customer: merchant.saved,
                  onEdit: onEdit ?? () async {},
                  onMessages: () {},
                ),
        ),
      ),
    );
    await settle(tester);
  }

  testWidgets('tapping the name in the ledger opens the profile', (
    tester,
  ) async {
    // Account pages open behind the guard.
    SupabaseConfig.cloudReady = true;
    addTearDown(() => SupabaseConfig.cloudReady = false);
    await open(tester, _Merchant(customer()), ledger: true);
    await tester.tap(find.byTooltip('بروفايل الزبون'));
    await settle(tester);
    expect(find.byType(CustomerProfileScreen), findsOneWidget);
  });

  testWidgets('each currency has its own balance and overdue line', (
    tester,
  ) async {
    final merchant =
        _Merchant(
            customer(balances: const {'YER': 12500, 'SAR': -40, 'USD': 0}),
          )
          ..entries = [
            entry(
              'e1',
              'debt',
              3000,
              at: DateTime(2026, 1, 1),
              due: '2026-02-01',
            ),
            entry('e2', 'debt', 9500, at: DateTime(2026, 1, 2)),
          ];
    await open(tester, merchant);
    expect(find.text('المستحق لك'), findsOneWidget);
    expect(find.textContaining('12,500'), findsOneWidget);
    expect(find.text('رصيد لصالح العميل'), findsOneWidget);
    expect(find.textContaining('40'), findsOneWidget);
    expect(find.text('المتأخر'), findsOneWidget);
    expect(find.textContaining('3,000'), findsOneWidget);
    expect(find.text('الحساب مسدد'), findsNothing);
  });

  testWidgets('no overdue line when nothing is overdue', (tester) async {
    await open(tester, _Merchant(customer(balances: const {'YER': 0})));
    expect(find.text('المتأخر'), findsNothing);
    expect(find.text('الحساب مسدد'), findsOneWidget);
  });

  testWidgets('limit, dates, disputes and the internal note', (tester) async {
    final merchant = _Merchant(customer(limit: 20000, note: 'يسدد آخر الشهر'))
      ..entries = [
        entry('e1', 'debt', 12500, at: DateTime(2026, 1, 1)),
        entry(
          'e2',
          'payment',
          10,
          at: DateTime.now().subtract(const Duration(days: 6, hours: 1)),
        ),
      ]
      ..disputes = [
        for (final (id, status) in [
          ('d1', 'awaiting_merchant'),
          ('d2', 'rejected'),
          ('d3', 'accepted'),
        ])
          DisputeModel(
            id: id,
            entryId: 'e1',
            businessId: 'shop',
            customerId: 'x',
            reason: 'other',
            description: '',
            status: status,
          ),
      ];
    await open(tester, merchant);
    expect(find.text('الحد الائتماني'), findsOneWidget);
    expect(find.textContaining('20,000'), findsOneWidget);
    expect(find.text('زبون منذ'), findsOneWidget);
    expect(find.textContaining('مارس'), findsOneWidget);
    expect(find.text('منذ 6 أيام'), findsOneWidget);
    expect(find.text('1 مفتوح • 2 مغلق'), findsOneWidget);
    expect(find.text('ملاحظة داخلية (لا يراها الزبون)'), findsOneWidget);
    expect(find.text('يسدد آخر الشهر'), findsOneWidget);
  });

  testWidgets('empty fields leave no rows', (tester) async {
    await open(tester, _Merchant(customer()));
    for (final label in [
      'الحد الائتماني',
      'آخر سداد',
      'الاعتراضات',
      'ملاحظة داخلية (لا يراها الزبون)',
    ]) {
      expect(find.text(label), findsNothing);
    }
  });

  testWidgets(
    'a shared profile shows the photo, city and «الاسم في حسابه: محمد صالح»',
    (tester) async {
      profiles.answer = _shared;
      await open(tester, _Merchant(customer()));
      expect(find.text('الاسم في حسابه: محمد صالح'), findsOneWidget);
      expect(find.textContaining('صنعاء'), findsOneWidget);
      expect(find.byType(Image), findsOneWidget);
    },
  );

  testWidgets('the account name is not repeated when it is the same', (
    tester,
  ) async {
    profiles.answer = _shared;
    await open(tester, _Merchant(customer(name: 'محمد صالح ')));
    expect(find.textContaining('الاسم في حسابه'), findsNothing);
  });

  testWidgets("an unlinked customer shows the initial and the store's data", (
    tester,
  ) async {
    profiles
      ..kept = _shared
      ..answer = _shared;
    await open(tester, _Merchant(customer(link: 'unlinked')));
    expect(find.text('م'), findsOneWidget);
    expect(find.textContaining('غير مربوط'), findsOneWidget);
    expect(find.textContaining('صنعاء'), findsNothing);
    expect(profiles.asked, 0);
  });

  testWidgets('withdrawn permission removes the city while the page is open', (
    tester,
  ) async {
    profiles.answer = _shared;
    await open(tester, _Merchant(customer()));
    expect(find.textContaining('صنعاء'), findsOneWidget);
    profiles.answer = null;
    await tester.fling(
      find.byType(CustomScrollView),
      const Offset(0, 400),
      1000,
    );
    await settle(tester);
    await settle(tester);
    expect(find.textContaining('صنعاء'), findsNothing);
    expect(find.textContaining('الاسم في حسابه'), findsNothing);
    expect(find.byType(Image), findsNothing);
  });

  testWidgets('an archived customer opens without photo or city', (
    tester,
  ) async {
    profiles
      ..kept = _shared
      ..answer = _shared;
    await open(tester, _Merchant(customer(archived: true)));
    expect(find.text('محمد البقال'), findsOneWidget);
    expect(find.textContaining('مؤرشف'), findsOneWidget);
    expect(find.textContaining('صنعاء'), findsNothing);
    expect(find.byType(Image), findsNothing);
  });

  testWidgets('only the owner sees «تعديل البيانات»', (tester) async {
    await open(tester, _Merchant(customer()), owner: false);
    expect(find.text('تعديل البيانات'), findsNothing);
  });

  testWidgets('an edit shows on the page when it closes', (tester) async {
    final merchant = _Merchant(customer());
    await open(
      tester,
      merchant,
      onEdit: () async => merchant.saved = customer(name: 'محمد الجديد'),
    );
    await tester.tap(find.text('تعديل البيانات'));
    await settle(tester);
    expect(find.text('محمد الجديد'), findsOneWidget);
  });

  testWidgets('without a phone there is no call or WhatsApp button', (
    tester,
  ) async {
    await open(tester, _Merchant(customer(phone: null)));
    expect(find.text('اتصال'), findsNothing);
    expect(find.text('واتساب'), findsNothing);
    expect(find.text('مراسلة'), findsOneWidget);
  });

  testWidgets('offline shows the saved name and no error', (tester) async {
    profiles
      ..kept = _shared
      ..offline = true;
    await open(tester, _Merchant(customer()));
    expect(find.text('الاسم في حسابه: محمد صالح'), findsOneWidget);
    expect(find.text('م'), findsOneWidget);
    expect(find.textContaining('تعذر'), findsNothing);
  });

  testWidgets(
    'a long name at text scale 2 on a 320 wide phone does not overflow',
    (tester) async {
      profiles.answer = const SharedCustomerProfile(
        accountName: 'عبدالرحمن محمد عبدالله أحمد صالح المقطري الحميري',
        city: 'مديرية شبام كوكبان، محافظة المحويت',
      );
      await open(
        tester,
        _Merchant(
          customer(
            name: 'عبدالرحمن محمد عبدالله أحمد صالح المقطري',
            limit: 123456789,
            balances: const {'YER': 123456789.25, 'SAR': 9999999},
            note: 'ملاحظة ' * 20,
          ),
        ),
        size: const Size(320, 3000),
        textScale: 2,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
