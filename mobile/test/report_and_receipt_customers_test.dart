import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/core/services/statement_sharing_service.dart';
import 'package:muthbat/features/merchant/data/merchant_api_exception.dart';
import 'package:muthbat/features/merchant/data/merchant_repository.dart';
import 'package:muthbat/features/merchant/data/models/business_customer_model.dart';
import 'package:muthbat/features/merchant/data/models/ledger_entry_model.dart';
import 'package:muthbat/features/merchant/data/report_export.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const business = 'report-shop';
  final repository = MerchantRepository(requestSync: () {});

  setUpAll(() async {
    await initializeDateFormatting('ar');
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    AppDatabase.debugDatabaseFactory = databaseFactoryFfi;
    final folder = await Directory.systemTemp.createTemp('report-customers-');
    await databaseFactoryFfi.setDatabasesPath(folder.path);
    await AppDatabase.instance.bindAccount(
      'f2300000-0000-0000-0000-000000000001',
    );
    Future<void> customer(
      String id,
      num balance, {
      bool archived = false,
      String? phone,
    }) async {
      await AppDatabase.instance.upsertBusinessCustomer({
        'id': id,
        'business_id': business,
        'local_display_name': 'Name $id',
        'phone': phone,
        'current_balance': balance,
        'is_archived': archived ? 1 : 0,
        'sync_status': 'synced',
      });
      await AppDatabase.instance.upsertCurrencyBalancesFromServer(business, [
        {
          'business_customer_id': id,
          'currency_code': 'YER',
          'current_balance': balance,
        },
      ]);
    }

    for (var i = 1; i <= 25; i++) {
      await customer('c$i', i * 10);
    }
    await customer('credit', -40);
    await customer('settled', 0);
    await customer('gone', 5000, archived: true, phone: '+967771234567');
  });
  tearDownAll(() async => AppDatabase.instance.lockAccount());

  test(
    'a report covers every active customer, not the home shortlist',
    () async {
      final report = await repository.getReportCustomers(
        business,
        currency: 'YER',
        baseCurrency: 'YER',
      );
      // 25 debtors and one in credit; more than the ten the home page keeps.
      expect(report.balances, hasLength(26));
      expect(report.balances.first, ('Name c25', 250.0));
      expect(report.balances.last, ('Name credit', -40.0));
      // Same total as the home page: archived customers are left out of both.
      final totals = await AppDatabase.instance.getActiveCustomerTotals(
        business,
        'YER',
      );
      expect(
        report.balances
            .where((b) => b.$2 > 0)
            .fold(0.0, (sum, b) => sum + b.$2),
        totals.single['receivables'],
      );
      // Their entries are still in the report, so they need a name.
      expect(report.names['gone'], 'Name gone');
      expect(report.names, hasLength(28));

      final other = await repository.getReportCustomers(
        business,
        currency: 'USD',
        baseCurrency: 'YER',
      );
      expect(other.balances, isEmpty);
    },
  );

  test('a long report still builds', () async {
    final now = DateTime(2026, 12, 24, 12);
    final bytes = await buildReportPdf(
      ReportExportData(
        businessName: 'Shop',
        currency: 'YER',
        days: 30,
        now: now,
        ledgerEntries: const [],
        balances: [for (var i = 0; i < 1500; i++) ('Name $i', 1500.0 - i)],
        customerNames: const {},
      ),
      ReportLevel.balances,
    );
    expect(String.fromCharCodes(bytes.take(4)), '%PDF');
  });

  test('a phone kept by an archived customer points to the archive', () async {
    await expectLater(
      repository.addCustomer(
        businessId: business,
        localDisplayName: 'Again',
        phone: '+967771234567',
      ),
      throwsA(
        isA<MerchantApiException>()
            .having((e) => e.code, 'code', 'customer_exists')
            .having((e) => e.message, 'message', contains('العملاء المؤرشفون'))
            .having((e) => e.message, 'message', contains('Name gone')),
      ),
    );
  });

  group('receipt', () {
    LedgerEntryModel entry(String currency) => LedgerEntryModel(
      id: 'e',
      businessId: business,
      businessCustomerId: 'c',
      entryType: 'debt',
      direction: 'debit',
      amount: 20,
      currencyCode: currency,
      description: 'Goods',
      occurredAt: '2026-12-24T10:00:00Z',
      clientRequestId: 'e',
      syncStatus: 'synced',
    );
    String receipt(Map<String, double> balances, String currency) =>
        StatementSharingService.receiptMessage(
          businessName: 'Shop',
          customer: BusinessCustomerModel(
            id: 'c',
            businessId: business,
            localDisplayName: 'Ali',
            currentBalance: 777123,
            currencyBalances: balances,
          ),
          entry: entry(currency),
        );
    String balanceLine(String text) =>
        text.split('\n').singleWhere((line) => line.startsWith('👉'));

    test('states the balance in the currency of the entry', () {
      final text = receipt({'YER': 777123, 'USD': 20}, 'USD');
      expect(balanceLine(text), contains('(مطلوب منك لصالح المحل)'));
      expect(balanceLine(text), isNot(contains('777')));
      expect(balanceLine(text), isNot(contains('٧٧٧')));
      expect(
        balanceLine(receipt({'YER': 777123}, 'YER')),
        isNot(contains('20')),
      );
    });

    test('a currency with no balance is settled, not the base balance', () {
      expect(
        balanceLine(receipt({'YER': 777123}, 'USD')),
        contains('(الحساب خالص ومسدد)'),
      );
    });

    test('says nothing about a balance it does not know', () {
      expect(receipt(const {}, 'USD'), isNot(contains('👉')));
    });
  });
}
