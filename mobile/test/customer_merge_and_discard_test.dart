import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/core/sync/sync_policy.dart';
import 'package:muthbat/features/sync/presentation/rejected_operations_screen.dart';

const _business = 'business-merge';
const _server = 'a1930000-0000-0000-0000-000000000002';
const _local = 'cust-second';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory folder;
  late AppDatabase store;
  var account = 0;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    AppDatabase.debugDatabaseFactory = databaseFactoryFfi;
    folder = await Directory.systemTemp.createTemp('customer-merge-');
    await databaseFactoryFfi.setDatabasesPath(folder.path);
    store = AppDatabase.instance;
    account++;
    await store.bindAccount('a1930000-0000-0000-0000-00000000000$account');
    await (await store.database).insert('local_businesses', {
      'id': _business,
      'name': 'Shop',
      'owner_user_id': 'a1930000-0000-0000-0000-00000000000$account',
      'currency_code': 'YER',
    });
  });

  tearDown(() async {
    await store.lockAccount();
    await folder.delete(recursive: true);
  });

  Future<String> addSecondCopy() async {
    await store.upsertBusinessCustomer({
      'id': _local,
      'business_id': _business,
      'local_display_name': 'Second name',
      'phone': '+967770000001',
      'sync_status': 'pending_directory',
    });
    return store.enqueueMutation(
      commandType: 'customer_directory',
      payload: {'localCustomerId': _local},
      localRefId: _local,
    );
  }

  Future<void> record(
    String id,
    num amount, {
    String currency = 'YER',
    String customer = _local,
  }) => store.saveLedgerEntryOptimistic(
    entry: {
      'id': 'entry-$id',
      'business_id': _business,
      'business_customer_id': customer,
      'entry_type': 'debt',
      'direction': 'debit',
      'amount': amount,
      'currency_code': currency,
      'description': 'Debt',
      'occurred_at': '2026-12-24T00:00:00Z',
      'client_request_id': id,
      'sync_status': 'pending_insert',
      'created_at': '2026-12-24T00:00:00Z',
    },
    commandType: 'create_ledger_entry',
    payload: {
      'p_business_customer_id': customer,
      'p_amount': amount,
      'p_currency_code': currency,
      'p_client_request_id': id,
    },
  );

  /// The customer the other device added, as this device downloaded it: 100
  /// owed on the server.
  Future<void> downloadExisting() async {
    await store.upsertBusinessCustomer({
      'id': _server,
      'business_id': _business,
      'local_display_name': 'First name',
      'current_balance': 100,
      'current_balance_minor': 1000000,
      'sync_status': 'synced',
    });
    await store.upsertCurrencyBalancesFromServer(_business, [
      {
        'business_customer_id': _server,
        'currency_code': 'YER',
        'current_balance': 100,
        'total_debits': 100,
        'total_credits': 0,
        'entry_count': 1,
      },
    ]);
  }

  test('debts move to the customer already on the device', () async {
    await downloadExisting();
    final root = await addSecondCopy();
    await record('debt-yer', 30);
    await record('debt-sar', 12, currency: 'SAR');
    await record('debt-refused', 999);
    await store.markMutationDeadLetter(
      'debt-refused',
      attemptCount: 1,
      error: 'refused',
    );

    await store.reconcileCustomerId(
      localId: _local,
      serverId: _server,
      alreadyExisted: true,
    );
    await store.removeMutation(root);

    expect(await store.getCustomerById(_local), isNull);
    final balances = await store.getCustomerCurrencyBalances(_server);
    expect(balances['YER'], 130);
    expect(balances['SAR'], 12);
    final kept = (await store.getCustomerById(_server))!;
    expect(kept['local_display_name'], 'First name');
    expect(kept['current_balance'], 130);
    expect(kept['phone'], '+967770000001');
    expect((await store.getLedgerEntries(_server)).length, 3);
    final due = await store.getDueMutations(DateTime.now());
    expect(due.map((r) => r['client_request_id']).toSet(), {
      'debt-yer',
      'debt-sar',
    });
    for (final row in due) {
      expect(row['payload_json'], contains(_server));
    }
  });

  test('an archive of the second copy never reaches the customer', () async {
    final root = await addSecondCopy();
    await record('debt-before', 30);
    await store.queueCustomerProfileChange(
      _local,
      {'is_archived': 1},
      {'p_business_customer_id': _local, 'p_action': 'archive'},
    );

    await store.reconcileCustomerId(
      localId: _local,
      serverId: _server,
      alreadyExisted: true,
    );
    await store.removeMutation(root);

    final waiting = await store.getPendingMutations();
    expect(waiting.map((r) => r['command_type']), ['create_ledger_entry']);
    expect((await store.getCustomerById(_server))!['is_archived'], 0);
    expect((await store.getCustomerCurrencyBalances(_server))['YER'], 30);
  });

  test('a refused customer can be removed with what waits on it', () async {
    await downloadExisting();
    await record('debt-kept', 5, customer: _server);
    final root = await addSecondCopy();
    await record('debt-one', 30);
    await record('debt-two', 40, currency: 'SAR');
    await store.queueCustomerProfileChange(
      _local,
      {'local_display_name': 'Edited'},
      {'p_business_customer_id': _local, 'p_action': 'update'},
    );
    await store.markMutationDeadLetter(root, attemptCount: 1, error: 'refused');
    final card = (await store.getDeadLetterMutations()).firstWhere(
      (r) => r['client_request_id'] == root,
    );
    expect(card['customer_entry_count'], 2);

    await store.discardDeadLetterMutation(root);

    expect(await store.getCustomerById(_local), isNull);
    expect(await store.getLedgerEntries(_local), isEmpty);
    expect(await store.getCustomerCurrencyBalances(_local), isEmpty);
    expect(await store.getDeadLetterCount(), 0);
    expect(
      (await store.getPendingMutations()).map((r) => r['client_request_id']),
      ['debt-kept'],
    );
    expect((await store.getCustomerCurrencyBalances(_server))['YER'], 105);
  });

  test('a customer still being sent cannot be removed', () async {
    final root = await addSecondCopy();
    await expectLater(store.discardDeadLetterMutation(root), throwsStateError);
    expect(await store.getCustomerById(_local), isNotNull);
  });

  test('customer creation commands are recognised', () {
    expect(isCustomerCreationCommand('customer_directory'), isTrue);
    expect(isCustomerCreationCommand('mutate_customer_profile'), isFalse);
    expect(canDiscardSyncCommand('customer_directory'), isFalse);
  });

  test('a server message is shown without the exception around it', () {
    expect(
      rejectionReason(
        'FunctionException(status: 422, details: {error: {code: '
        'invalid_request, message: راجع بيانات العميل أو تعارض رقم الهاتف.}}, '
        'reasonPhrase: Unprocessable Entity)',
      ),
      'راجع بيانات العميل أو تعارض رقم الهاتف.',
    );
  });

  test('refused work names its own store, not the open one', () async {
    final db = await store.database;
    await db.insert('local_businesses', {
      'id': 'other-store',
      'name': 'Other shop',
      'owner_user_id': 'someone-else',
      'currency_code': 'YER',
    });
    await db.insert('local_disputes', {
      'id': 'dispute-1',
      'entry_id': 'entry-x',
      'business_id': 'other-store',
      'customer_id': 'customer-x',
      'reason': 'other',
      'description': 'x',
    });
    Future<void> refuse(
      String command,
      Map<String, dynamic> payload,
      String ref,
    ) async {
      final id = await store.enqueueMutation(
        commandType: command,
        payload: payload,
        localRefId: ref,
      );
      await db.update(
        'offline_mutations_queue',
        {'status': 'dead_letter'},
        where: 'client_request_id=?',
        whereArgs: [id],
      );
    }

    await refuse('add_dispute_message', {
      'p_dispute_id': 'dispute-1',
      'p_message': 'x',
    }, 'message-1');
    await refuse('add_dispute_message', {
      'p_dispute_id': 'dispute-gone',
      'p_message': 'x',
    }, 'message-2');
    await refuse('update_business', {'p_business_id': _business}, 'ref-3');
    await addSecondCopy();
    await record('named', 5);
    await db.update('offline_mutations_queue', {'status': 'dead_letter'});

    expect(
      (await store.getDeadLetterMutations()).map((row) => row['store_name']),
      ['Other shop', null, 'Shop', 'Shop', 'Shop'],
    );
  });
}
