import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const customerIndex = 'idx_local_entries_customer_time';
const businessIndex = 'idx_local_entries_business_time';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = AppDatabase.instance;
  var accounts = 0;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    AppDatabase.debugDatabaseFactory = databaseFactoryFfi;
    final folder = await Directory.systemTemp.createTemp('entry-index-');
    await databaseFactoryFfi.setDatabasesPath(folder.path);
  });
  setUp(() async {
    await store.lockAccount();
    accounts++;
    await store.bindAccount(
      '00000000-0000-4000-8000-${accounts.toString().padLeft(12, '0')}',
    );
  });
  tearDownAll(store.lockAccount);

  Future<void> addEntries(int count) async {
    final db = await store.database;
    final batch = db.batch();
    for (var i = 0; i < count; i++) {
      final day = DateTime.utc(2026, 1, 1).add(Duration(hours: i * 7 % 5000));
      batch.insert('local_ledger_entries', {
        'id': 'e$i',
        'business_id': 'b${i % 2}',
        'business_customer_id': 'c${i % 40}',
        'entry_type': 'debt',
        'direction': 'debit',
        'amount': 10,
        'currency_code': i % 3 == 0 ? 'SAR' : 'YER',
        'description': 'entry',
        'occurred_at': day.toIso8601String(),
        'created_at': day.toIso8601String(),
        'client_request_id': 'r$i',
      });
    }
    await batch.commit(noResult: true);
  }

  Future<String> plan(String sql, List<Object?> args) async {
    final rows = await (await store.database).rawQuery(
      'EXPLAIN QUERY PLAN $sql',
      args,
    );
    return rows.map((row) => row['detail']).join('\n');
  }

  Future<Set<Object?>> indexes() async {
    final rows = await (await store.database).rawQuery(
      "SELECT name FROM sqlite_master WHERE type='index' "
      "AND tbl_name='local_ledger_entries'",
    );
    return rows.map((row) => row['name']).toSet();
  }

  test('entries of a customer and of a store are read from an index', () async {
    await addEntries(400);
    const order = 'ORDER BY occurred_at DESC, created_at DESC';
    final customer = await plan(
      'SELECT * FROM local_ledger_entries '
      'WHERE business_customer_id = ? AND currency_code = ? $order',
      ['c1', 'YER'],
    );
    final business = await plan(
      'SELECT * FROM local_ledger_entries WHERE business_id = ? $order LIMIT 10',
      ['b1'],
    );
    expect(customer, contains(customerIndex));
    expect(business, contains(businessIndex));
    // The index already holds the order, so nothing is sorted.
    expect('$customer$business', isNot(contains('TEMP B-TREE')));
  });

  test(
    'a version 15 database gains the indexes and keeps its entries',
    () async {
      await addEntries(400);
      final before = await store.getLedgerEntries('c1', currencyCode: 'YER');
      final db = await store.database;
      await db.execute('DROP INDEX $customerIndex');
      await db.execute('DROP INDEX $businessIndex');
      await db.execute('PRAGMA user_version=15');
      final account = store.accountId!;
      await store.lockAccount();
      await store.bindAccount(account);

      expect(await (await store.database).getVersion(), 16);
      expect(await indexes(), containsAll([customerIndex, businessIndex]));
      final after = await store.getLedgerEntries('c1', currencyCode: 'YER');
      expect(before, isNotEmpty);
      expect(
        after.map((row) => row['id']).toList(),
        before.map((row) => row['id']).toList(),
      );
    },
  );
}
