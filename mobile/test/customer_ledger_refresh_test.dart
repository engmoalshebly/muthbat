import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/features/customer/data/customer_local_store.dart';
import 'package:muthbat/features/customer/data/customer_repository.dart';
import 'package:muthbat/features/customer/data/models/customer_summary_model.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

CustomerBusinessSummary _account(String id, {int entries = 1}) =>
    CustomerBusinessSummary(
      businessCustomerId: id,
      businessId: 'business-$id',
      businessName: 'متجر $id',
      currencyCode: 'YER',
      currentBalance: entries * 10,
      entryCount: entries,
    );

/// The server is replaced: each ledger is answered from [accounts], or fails
/// with what [failures] holds for it.
class _Repository extends CustomerRepository {
  final accounts = <String, CustomerBusinessSummary>{};
  final failures = <String, Object>{};
  final downloaded = <String>[];

  CustomerReadSnapshot home(String at) => CustomerReadSnapshot(
    customerId: 'customer',
    updatedAt: at,
    summaries: accounts.values.toList(),
    requests: const [],
    entries: const [],
  );

  @override
  Future<CustomerReadSnapshot> fetchCompleteLedger({
    required String businessCustomerId,
    required String currency,
  }) async {
    downloaded.add(businessCustomerId);
    final failure = failures[businessCustomerId];
    if (failure != null) throw failure;
    return CustomerReadSnapshot(
      customerId: 'customer',
      updatedAt: '2026-12-28T12:00:00Z',
      summaries: [accounts[businessCustomerId]!],
      requests: const [],
      entries: const [],
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const owner = 'e1960000-0000-0000-0000-000000000001';
  late _Repository repository;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    AppDatabase.debugDatabaseFactory = databaseFactoryFfi;
    final directory = await Directory.systemTemp.createTemp('ledger-refresh-');
    await databaseFactoryFfi.setDatabasesPath(directory.path);
    await AppDatabase.instance.bindAccount(owner);
  });
  tearDownAll(() => AppDatabase.instance.lockAccount());

  setUp(() async {
    repository = _Repository()
      ..accounts['a'] = _account('a')
      ..accounts['b'] = _account('b')
      ..accounts['c'] = _account('c');
    // Every test starts with all three ledgers on the device.
    await repository.syncLocalLedgers(repository.home('2026-12-28T10:00:00Z'));
    repository.downloaded.clear();
  });

  test('the routine refresh downloads only what changed', () async {
    await repository.syncLocalLedgers(
      repository.home('2026-12-28T10:02:00Z'),
      changedOnly: true,
    );
    expect(repository.downloaded, isEmpty);

    repository.accounts['b'] = _account('b', entries: 2);
    await repository.syncLocalLedgers(
      repository.home('2026-12-28T10:04:00Z'),
      changedOnly: true,
    );
    expect(repository.downloaded, ['b']);
    expect(await CustomerLocalStore().coverage(owner), (ready: 3, total: 3));
  });

  test('a full refresh downloads all, what changed first', () async {
    repository.accounts['c'] = _account('c', entries: 5);
    await repository.syncLocalLedgers(repository.home('2026-12-28T10:06:00Z'));
    expect(repository.downloaded, ['c', 'a', 'b']);
  });

  test('one ledger failing does not hold back the others', () async {
    repository.failures['a'] = StateError('تغير ارتباط الحساب');
    await expectLater(
      repository.syncLocalLedgers(repository.home('2026-12-28T10:08:00Z')),
      throwsStateError,
    );
    expect(repository.downloaded, ['a', 'b', 'c']);
  });

  test('a lost connection stops at once', () async {
    repository.failures['a'] = TimeoutException('slow');
    await expectLater(
      repository.syncLocalLedgers(repository.home('2026-12-28T10:10:00Z')),
      throwsA(isA<TimeoutException>()),
    );
    expect(repository.downloaded, ['a']);
  });
}
