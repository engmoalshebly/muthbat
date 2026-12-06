import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/core/finance/money.dart';
import 'package:muthbat/features/merchant/data/local_statement_pdf.dart';
import 'package:muthbat/features/merchant/data/merchant_repository.dart';
import 'package:muthbat/features/merchant/data/statement_period.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _owner = 'e1a00000-0000-4000-8000-000000000001';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('StatementPeriod', () {
    test('a preset covers whole days and includes today', () {
      final period = StatementPeriod.lastDays(
        30,
        now: DateTime(2026, 12, 6, 15, 45),
      );
      expect(period.firstDay, DateTime(2026, 11, 7));
      expect(period.lastDay, DateTime(2026, 12, 6));
      expect(period.dayCount, 30);
      expect(period.start, DateTime(2026, 11, 7));
      expect(period.endExclusive, DateTime(2026, 12, 7));
    });

    test('the chosen last day is included in full', () {
      final period = StatementPeriod(
        DateTime(2026, 12, 1, 9),
        DateTime(2026, 12, 6, 8),
      );
      final lateOnLastDay = DateTime(2026, 12, 6, 23, 59, 59);
      expect(lateOnLastDay.isBefore(period.endExclusive), isTrue);
      expect(DateTime(2026, 12, 7).isBefore(period.endExclusive), isFalse);
      // What is sent and stored reads back as the days the merchant chose.
      expect(StatementPeriod.firstDayOf(period.fromIso), DateTime(2026, 12, 1));
      expect(StatementPeriod.lastDayOf(period.toIso), DateTime(2026, 12, 6));
      expect(period.fromIso, endsWith('Z'));
      expect(period.toIso, endsWith('Z'));
    });

    test('a single day is a valid period; a reversed one is not', () {
      final day = StatementPeriod(DateTime(2026, 12, 6), DateTime(2026, 12, 6));
      expect(day.dayCount, 1);
      expect(day.endExclusive, DateTime(2026, 12, 7));
      expect(
        () => StatementPeriod(DateTime(2026, 12, 6), DateTime(2026, 12, 5)),
        throwsArgumentError,
      );
    });
  });

  test('PDF amounts keep every recorded decimal', () {
    String f(int minor) => formatStatementAmount(Money.fromMinorUnits(minor));
    expect(f(12345670000), '1,234,567.00');
    expect(f(12340), '1.234');
    expect(f(12345), '1.2345');
    expect(f(50), '0.005');
    expect(f(15000), '1.50');
    expect(f(-12340), '-1.234');
    expect(f(0), '0.00');
  });

  group('local statement', () {
    late Directory folder;
    late AppDatabase store;
    late MerchantRepository repository;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      sqfliteFfiInit();
      AppDatabase.debugDatabaseFactory = databaseFactoryFfi;
      folder = await Directory.systemTemp.createTemp('statement-accuracy-');
      await databaseFactoryFfi.setDatabasesPath(folder.path);
      store = AppDatabase.instance;
      await store.bindAccount(_owner);
      repository = MerchantRepository(requestSync: () {});
      await store.saveBusiness({
        'id': 'business',
        'owner_user_id': _owner,
        'name': 'متجر الأمانة',
        'is_active': 1,
        'currency_code': 'YER',
      });
      await store.upsertBusinessCustomer({
        'id': 'customer',
        'business_id': 'business',
        'local_display_name': 'زبون',
        'sync_status': 'synced',
      });
    });

    tearDown(() async {
      await store.lockAccount();
      await folder.delete(recursive: true);
    });

    Future<void> entry(
      String id,
      String direction,
      num amount,
      DateTime at, {
      String status = 'synced',
    }) => store.saveLedgerEntryOptimistic(
      entry: {
        'id': 'entry-$id',
        'business_id': 'business',
        'business_customer_id': 'customer',
        'entry_type': direction == 'debit' ? 'debt' : 'payment',
        'direction': direction,
        'amount': amount,
        'currency_code': 'YER',
        'description': id,
        'occurred_at': at.toIso8601String(),
        'created_at': at.toIso8601String(),
        'client_request_id': id,
        'sync_status': status,
      },
      commandType: 'create_ledger_entry',
      payload: const {},
    );

    test('includes the last day and leaves out rejected entries', () async {
      final period = StatementPeriod(
        DateTime(2026, 12, 1),
        DateTime(2026, 12, 6),
      );
      await entry('opening', 'debit', 500, DateTime(2026, 11, 30, 20));
      await entry('late', 'debit', 75.25, DateTime(2026, 12, 6, 23, 30));
      await entry('first', 'credit', 100, DateTime(2026, 12, 1, 0, 0));
      await entry(
        'unsent',
        'debit',
        40,
        DateTime(2026, 12, 3, 10),
        status: 'pending_insert',
      );
      await entry(
        'rejected',
        'debit',
        999,
        DateTime(2026, 12, 4, 10),
        status: 'pending_insert',
      );
      await store.markMutationDeadLetter(
        'rejected',
        attemptCount: 1,
        error: 'Credit limit exceeded',
      );
      await entry('after', 'debit', 7, DateTime(2026, 12, 7, 0, 0));

      final statement = (await repository.generateStatement(
        businessCustomerId: 'customer',
        periodFrom: period.fromIso,
        periodTo: period.toIso,
        currencyCode: 'YER',
      ))!;

      expect(statement.openingBalance, 500);
      expect(statement.totalDebits, 115.25);
      expect(statement.totalCredits, 100);
      expect(statement.closingBalance, 515.25);
      // Chronological, last day included, rejected and later rows left out.
      expect(statement.localEntries.map((e) => e['description']), [
        'first',
        'unsent',
        'late',
      ]);
      // The statement agrees with the balance the merchant sees.
      final balances = await store.getCustomerCurrencyBalances('customer');
      expect(balances['YER'], 522.25);
      expect(balances['YER']! - 7, statement.closingBalance);
    });

    test('the device PDF renders long statements with its issuer', () async {
      for (var i = 0; i < 120; i++) {
        await entry(
          'row-$i',
          i.isEven ? 'debit' : 'credit',
          10 + i,
          DateTime(2026, 12, 1, 8).add(Duration(minutes: i)),
          status: i == 3 ? 'pending_insert' : 'synced',
        );
      }
      final period = StatementPeriod(
        DateTime(2026, 12, 1),
        DateTime(2026, 12, 6),
      );
      final statement = (await repository.generateStatement(
        businessCustomerId: 'customer',
        periodFrom: period.fromIso,
        periodTo: period.toIso,
        currencyCode: 'YER',
      ))!;
      expect(statement.localEntries, hasLength(120));
      expect(
        await store.getBusinessNameForCustomer('customer'),
        'متجر الأمانة',
      );
      final bytes = await localStatementPdf(
        statement,
        'زبون',
        businessName: 'متجر الأمانة',
        generatedAt: DateTime(2026, 12, 6, 10, 30),
      );
      expect(utf8.decode(bytes.take(4).toList()), '%PDF');
      final pages = RegExp(r'/Type\s*/Page\b').allMatches(latin1.decode(bytes));
      expect(pages.length, greaterThan(1));
    });
  });
}
