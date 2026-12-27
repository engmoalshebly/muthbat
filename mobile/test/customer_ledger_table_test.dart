import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:muthbat/app/theme/app_theme.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/features/merchant/data/merchant_repository.dart';
import 'package:muthbat/features/merchant/data/models/business_customer_model.dart';
import 'package:muthbat/features/merchant/data/models/ledger_entry_model.dart';
import 'package:muthbat/features/merchant/presentation/controllers/merchant_controller.dart';
import 'package:muthbat/features/merchant/presentation/screens/customer_ledger_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _customer = BusinessCustomerModel(
  id: 'c1',
  businessId: 'shop',
  localDisplayName: 'سالم',
  currencyBalances: {'YER': 700},
);

LedgerEntryModel _entry(
  String id,
  String type,
  double amount, {
  String sync = 'synced',
}) => LedgerEntryModel(
  id: id,
  businessId: 'shop',
  businessCustomerId: 'c1',
  entryType: type,
  direction: type == 'debt' ? 'debit' : 'credit',
  amount: amount,
  description: 'عملية $id',
  occurredAt: '2026-12-2${id}T10:00:00Z',
  clientRequestId: 'request-$id',
  syncStatus: sync,
);

class _Repository extends MerchantRepository {
  _Repository() : super(requestSync: () {});

  @override
  Future<BusinessCustomerModel?> getCustomer(String customerId) async =>
      _customer;

  // Newest first, as the device database returns them.
  @override
  Future<List<LedgerEntryModel>> getLedgerEntries(
    String businessCustomerId, {
    String? currencyCode,
  }) async => [
    _entry('4', 'payment', 60, sync: 'dead_letter'),
    _entry('3', 'debt', 5000, sync: 'dead_letter'),
    _entry('2', 'payment', 300),
    _entry('1', 'debt', 1000),
  ];
}

class _Controller extends MerchantController {
  _Controller(MerchantRepository repository)
    : super.forTesting(
        repository,
        const MerchantDashboardState(businessId: 'shop', isBusinessOwner: true),
      );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({
      'customer_ledger.table_view': true,
    });
    await initializeDateFormatting('ar');
    sqfliteFfiInit();
    AppDatabase.debugDatabaseFactory = databaseFactoryFfiNoIsolate;
    final folder = await Directory.systemTemp.createTemp('ledger-table-');
    await databaseFactoryFfiNoIsolate.setDatabasesPath(folder.path);
    await AppDatabase.instance.bindAccount(
      'f2410000-0000-0000-0000-000000000002',
    );
  });
  tearDownAll(() => AppDatabase.instance.lockAccount());

  Future<void> open(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(480, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final repository = _Repository();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          merchantRepositoryProvider.overrideWithValue(repository),
          merchantControllerProvider.overrideWith(
            (ref) => _Controller(repository),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: const Directionality(
            textDirection: TextDirection.rtl,
            child: CustomerLedgerScreen(customer: _customer),
          ),
        ),
      ),
    );
    // The screen reads the device database, which needs real time to answer.
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  testWidgets('the table total leaves out refused entries, as the balance '
      'does', (tester) async {
    await open(tester);
    final footer = find.ancestor(
      of: find.textContaining('الإجمالي ('),
      matching: find.byType(Row),
    );
    expect(footer, findsOneWidget);
    final texts = tester
        .widgetList<Text>(
          find.descendant(of: footer, matching: find.byType(Text)),
        )
        .map((t) => t.data!.replaceAll(RegExp('[\u2066\u2069]'), ''))
        .toList();
    expect(texts.sublist(1), ['1,000', '300', '700']);

    // They are still listed, marked as refused.
    expect(find.textContaining('مرفوضة'), findsNWidgets(2));
  });
}
