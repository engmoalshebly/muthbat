import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/core/sync/sync_engine.dart';
import 'package:muthbat/features/merchant/data/merchant_api_exception.dart';
import 'package:muthbat/features/merchant/data/merchant_repository.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _account = 'a1950000-0000-4000-8000-000000000001';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory folder;
  late AppDatabase store;
  late MerchantRepository repository;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    AppDatabase.debugDatabaseFactory = databaseFactoryFfi;
    folder = await Directory.systemTemp.createTemp('offline-hardening-');
    await databaseFactoryFfi.setDatabasesPath(folder.path);
    store = AppDatabase.instance;
    await store.bindAccount(_account);
    await store.upsertBusinessCustomer({
      'id': 'cust-1',
      'business_id': 'business-1',
      'local_display_name': 'Test customer',
      'credit_limit': 500,
      'sync_status': 'synced',
    });
    repository = MerchantRepository(requestSync: () {});
  });

  tearDown(() async {
    await store.lockAccount();
    await folder.delete(recursive: true);
  });

  Future<int> balance() async {
    final rows = await (await store.database).query(
      'local_customer_currency_balances',
      where: 'business_customer_id=?',
      whereArgs: ['cust-1'],
    );
    return rows.isEmpty
        ? 0
        : (rows.single['current_balance_minor'] as num).toInt();
  }

  Future<File> pickedFile(String name) async {
    final cache = await Directory(p.join(folder.path, 'cache')).create();
    return File(p.join(cache.path, name)).writeAsBytes([1, 2, 3]);
  }

  Future<String> debt(double amount, {String? attachmentPath}) async {
    final entry = await repository.createLedgerEntry(
      businessId: 'business-1',
      businessCustomerId: 'cust-1',
      entryType: 'debt',
      amount: amount,
      description: 'Goods',
      currencyCode: 'YER',
      attachmentPath: attachmentPath,
    );
    return entry.clientRequestId;
  }

  test('an entry that never left the device can be cancelled', () async {
    final kept = await debt(100);
    final picked = await pickedFile('receipt.jpg');
    final cancelled = await debt(250, attachmentPath: picked.path);
    expect(await balance(), 350 * 10000);
    expect(await store.getCancellableEntryRequestIds('cust-1'), {
      kept,
      cancelled,
    });
    final stored =
        (await (await store.database).query(
              'local_ledger_entries',
              where: 'client_request_id=?',
              whereArgs: [cancelled],
            )).single['attachment_path']!
            as String;

    await repository.cancelUnsentLedgerEntry(cancelled);

    expect(await balance(), 100 * 10000);
    expect(File(stored).existsSync(), isFalse);
    final queue = await store.getPendingMutations();
    expect(queue.map((row) => row['client_request_id']), [kept]);
    // The engine can no longer claim what was cancelled.
    expect(await store.markMutationSyncing(cancelled), isFalse);
  });

  test('an entry handed to the network cannot be cancelled', () async {
    final sent = await debt(100);
    expect(await store.markMutationSyncing(sent), isTrue);
    await expectLater(
      repository.cancelUnsentLedgerEntry(sent),
      throwsA(isA<MerchantApiException>()),
    );
    // A crash mid-request leaves the outcome unknown: still not cancellable.
    await store.recoverStuckSyncingMutations();
    expect(await store.getCancellableEntryRequestIds('cust-1'), isEmpty);
    await expectLater(
      repository.cancelUnsentLedgerEntry(sent),
      throwsA(isA<MerchantApiException>()),
    );
    expect(await balance(), 100 * 10000);
    expect(await store.markMutationSyncing(sent), isTrue);
  });

  test('queued commands from before the upgrade count as sent', () async {
    final legacy = await debt(100);
    final db = await store.database;
    await db.execute('PRAGMA user_version = 12');
    await store.lockAccount();
    await store.bindAccount(_account);
    expect(await store.getCancellableEntryRequestIds('cust-1'), isEmpty);
    await expectLater(
      store.cancelUnsentLedgerEntry(legacy),
      throwsA(isA<StateError>()),
    );
  });

  test('a picked attachment survives the cache being purged', () async {
    final picked = await pickedFile('receipt.png');
    final request = await debt(50, attachmentPath: picked.path);
    await picked.delete();

    final upload = (await store.getPendingMutations()).singleWhere(
      (row) => row['command_type'] == 'upload_attachment',
    );
    final stored = RegExp(
      r'"localPath":"([^"]+)"',
    ).firstMatch(upload['payload_json'] as String)!.group(1)!;
    expect(File(stored).readAsBytesSync(), [1, 2, 3]);
    expect(
      p.isWithin(p.join(folder.path, 'muthbat_attachments'), stored),
      isTrue,
    );

    expect(
      p.basename(p.dirname(p.dirname(stored))),
      isNot('muthbat_attachments'),
    );

    // Still referenced: the sweep keeps it.
    expect(await store.pruneOrphanAttachments(), 0);
    // Once uploaded and replaced by the server copy it is removed.
    final db = await store.database;
    await db.delete('offline_mutations_queue');
    await db.update(
      'local_ledger_entries',
      {'attachment_path': 'business/1/receipt.png', 'sync_status': 'synced'},
      where: 'client_request_id=?',
      whereArgs: [request],
    );
    expect(await store.pruneOrphanAttachments(), 1);
    expect(File(stored).existsSync(), isFalse);
  });

  test('a missing attachment is refused before anything is saved', () async {
    await expectLater(
      debt(50, attachmentPath: p.join(folder.path, 'gone.jpg')),
      throwsA(
        isA<MerchantApiException>().having(
          (e) => e.code,
          'code',
          'attachment_unavailable',
        ),
      ),
    );
    expect(await store.getPendingMutations(), isEmpty);
    expect(await balance(), 0);
  });

  test('account deletion removes stored attachments', () async {
    final picked = await pickedFile('receipt.jpg');
    await debt(50, attachmentPath: picked.path);
    final stored =
        (await (await store.database).query(
              'local_ledger_entries',
            )).single['attachment_path']!
            as String;
    // Another environment's files for the same user id are not ours to delete.
    final other = await File(
      p.join(
        folder.path,
        'muthbat_attachments',
        'other-env',
        _account,
        'a.jpg',
      ),
    ).create(recursive: true);
    await store.deleteAccountData(_account);
    expect(File(stored).parent.existsSync(), isFalse);
    expect(other.existsSync(), isTrue);
    await store.bindAccount(_account);
  });

  test('the sweep leaves a file whose entry is still being saved', () async {
    final picked = await pickedFile('receipt.jpg');
    final stored = await store.persistAttachment(picked.path);
    // A sync finishing between the copy and the commit must not delete it.
    expect(await store.pruneOrphanAttachments(), 0);
    expect(File(stored).existsSync(), isTrue);
    // A save that failed leaves nothing behind.
    await store.finishAttachmentSave(stored, saved: false);
    expect(File(stored).existsSync(), isFalse);
  });

  test('a debt over the credit limit is refused before saving', () async {
    await debt(400);
    await expectLater(
      debt(100.5),
      throwsA(
        isA<MerchantApiException>()
            .having((e) => e.code, 'code', 'credit_limit_exceeded')
            .having((e) => e.message, 'message', contains('100.00')),
      ),
    );
    expect(await balance(), 400 * 10000);
    expect(await store.getPendingMutations(), hasLength(1));
    // Exactly reaching the limit is allowed, as on the server.
    await debt(100);
    // The limit is per currency, as on the server.
    await repository.createLedgerEntry(
      businessId: 'business-1',
      businessCustomerId: 'cust-1',
      entryType: 'debt',
      amount: 450,
      description: 'Goods',
      currencyCode: 'USD',
    );
  });

  test('overpayment follows the cached business policy', () async {
    await debt(100);
    Future<void> pay(double amount) => repository.createLedgerEntry(
      businessId: 'business-1',
      businessCustomerId: 'cust-1',
      entryType: 'payment',
      amount: amount,
      description: 'Cash',
      currencyCode: 'YER',
    );
    // Unknown or permissive policy: allowed (server default).
    await pay(120);
    await store.setSyncStateValue(overpaymentPolicyKey('business-1'), '0');
    await expectLater(
      pay(1),
      throwsA(
        isA<MerchantApiException>().having(
          (e) => e.code,
          'code',
          'payment_exceeds_balance',
        ),
      ),
    );
    await debt(70);
    await pay(50);
    expect(await balance(), 0);
  });

  test('unsynced work older than a day is reported as stale', () async {
    expect(await store.getOldestUnsyncedMutationAt(), isNull);
    final request = await debt(10);
    final created = DateTime.now().subtract(const Duration(hours: 30));
    await (await store.database).update(
      'offline_mutations_queue',
      {'created_at': created.toIso8601String()},
      where: 'client_request_id=?',
      whereArgs: [request],
    );
    final oldest = await store.getOldestUnsyncedMutationAt();
    expect(oldest, created);
    final now = DateTime.now();
    expect(
      SyncProgress(pendingCount: 1, oldestUnsyncedAt: oldest).isStale(now),
      isTrue,
    );
    expect(
      SyncProgress(
        pendingCount: 1,
        oldestUnsyncedAt: now.subtract(const Duration(hours: 2)),
      ).isStale(now),
      isFalse,
    );
    expect(SyncProgress(oldestUnsyncedAt: oldest).isStale(now), isFalse);
    // Rejected commands are handled on their own screen, not by this alert.
    await store.markMutationDeadLetter(request, attemptCount: 1, error: 'x');
    expect(await store.getOldestUnsyncedMutationAt(), isNull);
  });
}
