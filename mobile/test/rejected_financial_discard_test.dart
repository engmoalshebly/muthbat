import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'withdrawing a rejected entry restores the balance and removes dependents',
    () async {
      SharedPreferences.setMockInitialValues({});
      sqfliteFfiInit();
      AppDatabase.debugDatabaseFactory = databaseFactoryFfi;
      final folder = await Directory.systemTemp.createTemp('rejected-discard-');
      await databaseFactoryFfi.setDatabasesPath(folder.path);
      final store = AppDatabase.instance;
      await store.bindAccount('a1940000-0000-4000-8000-000000000001');
      await store.upsertBusinessCustomer({
        'id': 'cust-1',
        'business_id': 'business-1',
        'local_display_name': 'Test customer',
        'sync_status': 'synced',
      });

      Future<void> entry(String id, String type, num amount) =>
          store.saveLedgerEntryOptimistic(
            entry: {
              'id': 'entry-$id',
              'business_id': 'business-1',
              'business_customer_id': 'cust-1',
              'entry_type': type,
              'direction': type == 'debt' ? 'debit' : 'credit',
              'amount': amount,
              'currency_code': 'YER',
              'description': 'Local $type',
              'occurred_at': '2026-10-19T00:00:00Z',
              'client_request_id': id,
              'sync_status': 'pending_insert',
              'created_at': '2026-10-19T00:00:00Z',
            },
            commandType: 'create_ledger_entry',
            payload: {'p_business_customer_id': 'cust-1'},
          );

      Future<int> balance() async {
        final rows = await (await store.database).query(
          'local_customer_currency_balances',
          where: 'business_customer_id=?',
          whereArgs: ['cust-1'],
        );
        return (rows.single['current_balance_minor'] as num).toInt();
      }

      await entry('kept-debt', 'debt', 100);
      await entry('rejected-debt', 'debt', 250.5);
      await store.enqueueMutation(
        commandType: 'upload_attachment',
        payload: const {},
        clientRequestId: 'attachment',
        dependsOnClientRequestId: 'rejected-debt',
      );
      await entry('kept-payment', 'payment', 40);
      final before = await balance();

      await store.markMutationDeadLetter(
        'rejected-debt',
        attemptCount: 1,
        error: 'Credit limit exceeded',
      );
      // Rejection alone already removes the entry from the displayed balance.
      expect(await balance(), 60 * 10000);
      // Retrying counts it again; a second rejection removes it once.
      await store.retryDeadLetterMutation('rejected-debt');
      expect(await balance(), before);
      await store.markMutationDeadLetter(
        'rejected-debt',
        attemptCount: 2,
        error: 'Credit limit exceeded',
      );
      await store.markMutationDeadLetter(
        'rejected-debt',
        attemptCount: 3,
        error: 'Credit limit exceeded',
      );
      expect(await balance(), 60 * 10000);
      // A server pull that follows the rejection must not change the outcome.
      await store.upsertCurrencyBalancesFromServer('business-1', [
        {
          'business_customer_id': 'cust-1',
          'currency_code': 'YER',
          'current_balance': 0,
          'total_debits': 0,
          'total_credits': 0,
          'entry_count': 0,
        },
      ]);
      expect(await balance(), 60 * 10000);

      // A non-financial dependent can be dropped on its own.
      await expectLater(
        store.discardDeadLetterMutation('attachment'),
        completes,
      );
      await store.enqueueMutation(
        commandType: 'upload_attachment',
        payload: const {},
        clientRequestId: 'attachment-2',
        dependsOnClientRequestId: 'rejected-debt',
      );
      // An entry that is still syncing is never withdrawn.
      await expectLater(
        store.discardDeadLetterMutation('kept-debt'),
        throwsStateError,
      );

      await store.discardDeadLetterMutation('rejected-debt');

      final db = await store.database;
      expect(await store.hasMutation('rejected-debt'), isFalse);
      expect(await store.hasMutation('attachment-2'), isFalse);
      expect(
        await db.query(
          'local_ledger_entries',
          where: 'client_request_id=?',
          whereArgs: ['rejected-debt'],
        ),
        isEmpty,
      );
      expect(await store.hasMutation('kept-debt'), isTrue);
      expect(await store.hasMutation('kept-payment'), isTrue);
      expect(await db.query('local_ledger_entries'), hasLength(2));

      final rows = await db.query('local_customer_currency_balances');
      expect(rows.single['entry_count'], 2);
      expect(rows.single['total_debits_minor'], 100 * 10000);
      expect(rows.single['total_credits_minor'], 40 * 10000);
      expect(await balance(), 60 * 10000);
      expect(before - await balance(), 2505000);
      expect(await store.hasMutation('rejected-debt'), isFalse);
      expect(await store.getDeadLetterCount(), 0);

      // Withdrawing twice is harmless.
      await store.discardDeadLetterMutation('rejected-debt');
      expect(await balance(), 60 * 10000);

      await store.lockAccount();
      await folder.delete(recursive: true);
    },
  );
}
