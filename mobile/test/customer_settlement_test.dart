import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:muthbat/app/theme/app_theme.dart';
import 'package:muthbat/app/theme/app_typography.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/features/merchant/data/merchant_repository.dart';
import 'package:muthbat/features/merchant/data/models/business_customer_model.dart';
import 'package:muthbat/features/merchant/data/models/ledger_entry_item_model.dart';
import 'package:muthbat/features/merchant/data/models/ledger_entry_model.dart';
import 'package:muthbat/features/merchant/presentation/controllers/merchant_controller.dart';
import 'package:muthbat/features/merchant/presentation/screens/customer_ledger_screen.dart';
import 'package:muthbat/features/merchant/presentation/widgets/create_ledger_entry_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

BusinessCustomerModel _customer(
  Map<String, double> balances, {
  bool archived = false,
}) => BusinessCustomerModel(
  id: 'c1',
  businessId: 'shop',
  localDisplayName: 'سالم',
  currencyBalances: balances,
  isArchived: archived,
);

LedgerEntryModel _debt(String id, double amount, String currency) =>
    LedgerEntryModel(
      id: id,
      businessId: 'shop',
      businessCustomerId: 'c1',
      entryType: 'debt',
      direction: 'debit',
      amount: amount,
      currencyCode: currency,
      description: 'بضاعة $id',
      occurredAt: '2026-12-01T08:00:00Z',
      clientRequestId: id,
    );

class _Repository extends MerchantRepository {
  _Repository(this.saved, this.entries) : super(requestSync: () {});
  final BusinessCustomerModel saved;
  final List<LedgerEntryModel> entries;
  final created = <Map<String, Object?>>[];

  @override
  Future<BusinessCustomerModel?> getCustomer(String customerId) async => saved;

  @override
  Future<List<LedgerEntryModel>> getLedgerEntries(
    String businessCustomerId, {
    String? currencyCode,
  }) async => entries;

  @override
  Future<LedgerEntryModel> createLedgerEntry({
    required String businessId,
    required String businessCustomerId,
    required String entryType,
    required double amount,
    required String description,
    required String currencyCode,
    String category = 'goods',
    String paymentMethod = 'cash',
    String? referenceNumber,
    String? bankOrAgentName,
    String? attachmentPath,
    String? dueDate,
    String? externalReference,
    List<LedgerEntryItemModel>? items,
    String? clientRequestId,
  }) async {
    created.add({
      'type': entryType,
      'amount': amount,
      'currency': currencyCode,
      'request': clientRequestId,
    });
    return entries.first;
  }
}

class _Controller extends MerchantController {
  _Controller(super.repository, super.state) : super.forTesting();

  @override
  Future<void> loadDashboard({String? userId, bool silent = false}) async {}
}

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
    final folder = await Directory.systemTemp.createTemp('ledger-settle-');
    await databaseFactoryFfiNoIsolate.setDatabasesPath(folder.path);
    await AppDatabase.instance.bindAccount(
      'f2410000-0000-0000-0000-000000000002',
    );
  });
  tearDownAll(() => AppDatabase.instance.lockAccount());

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  Future<_Repository> open(
    WidgetTester tester,
    BusinessCustomerModel customer,
    List<LedgerEntryModel> entries,
  ) async {
    final repository = _Repository(customer, entries);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          merchantRepositoryProvider.overrideWithValue(repository),
          merchantControllerProvider.overrideWith(
            (ref) => _Controller(
              repository,
              const MerchantDashboardState(
                businessId: 'shop',
                currencyCode: 'YER',
                supportedCurrencies: ['YER', 'SAR'],
                isBusinessOwner: true,
              ),
            ),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: CustomerLedgerScreen(customer: customer),
          ),
        ),
      ),
    );
    await settle(tester);
    return repository;
  }

  String fieldText(WidgetTester tester) => tester
      .widget<TextFormField>(find.byType(TextFormField).first)
      .controller!
      .text;

  testWidgets('settle all opens the payment page with that currency and '
      'amount, and saves once', (tester) async {
    final repository = await open(tester, _customer({'SAR': 750.5}), [
      _debt('a', 750.5, 'SAR'),
    ]);
    await tester.tap(find.text('سداد الكل'));
    await settle(tester);

    expect(find.byType(CreateLedgerEntrySheet), findsOneWidget);
    expect(find.text('تسجيل سداد'), findsOneWidget);
    expect(fieldText(tester), '750.5');
    expect(find.text('ريال سعودي'), findsWidgets);
    expect(find.textContaining('أقدم الديون'), findsOneWidget);
    expect(repository.created, isEmpty, reason: 'nothing saved by opening');

    await tester.tap(find.text('حفظ السداد'));
    await settle(tester);
    expect(repository.created, [
      {'type': 'payment', 'amount': 750.5, 'currency': 'SAR', 'request': null},
    ]);
    await tester.pump(const Duration(seconds: 5));
    await settle(tester);
  });

  testWidgets('one debt is settled up to the balance that is left', (
    tester,
  ) async {
    await open(tester, _customer({'YER': 400}), [_debt('a', 1000, 'YER')]);
    final settleDebt = find.byTooltip('سداد هذا الدين');
    await tester.ensureVisible(settleDebt);
    await tester.tap(settleDebt);
    await settle(tester);
    expect(fieldText(tester), '400');
    expect(find.text('سداد: بضاعة a'), findsOneWidget);
  });

  testWidgets('nothing to settle on a paid, credit or archived account', (
    tester,
  ) async {
    for (final customer in [
      _customer({'YER': 0}),
      _customer({'YER': -50}),
      _customer({'YER': 400}, archived: true),
    ]) {
      await tester.pumpWidget(const SizedBox());
      await open(tester, customer, [_debt('a', 1000, 'YER')]);
      expect(find.text('سداد الكل'), findsNothing);
      expect(find.byTooltip('سداد هذا الدين'), findsNothing);
    }
  });

  testWidgets('the settle button fits a small phone with large text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await open(tester, _customer({'YER': 98765432, 'SAR': 1200}), [
      _debt('a', 900, 'YER'),
      _debt('b', 1200, 'SAR'),
    ]);
    expect(find.text('سداد الكل'), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}
