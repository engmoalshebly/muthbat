import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/core/database/db_encryption.dart';
import 'package:muthbat/core/security/app_lock_service.dart';
import 'package:muthbat/features/local_ledger/local_ledger_store.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const owner = 'a1950000-0000-0000-0000-000000000001';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(sqfliteFfiInit);

  group('a notebook stuck in a transfer', () {
    late LocalLedgerStore store;
    setUp(() async {
      store = LocalLedgerStore(
        factory: databaseFactoryFfi,
        databasePath: inMemoryDatabasePath,
      );
      await store.create('دكان', 'YER');
      final customer = await store.record(
        customerName: 'سالم',
        type: 'debt',
        amount: '100',
        description: 'بضاعة',
      );
      final debt = ((await store.current())!['entries'] as List).single;
      await store.record(
        customerId: customer,
        type: 'payment',
        amount: '40',
        description: 'سداد',
      );
      await store.reverse(debt['id'] as String, 'خطأ');
      await store.reserveTransfer(owner);
    });
    tearDown(() async => (await store.database).close());

    test('can be cancelled by its account and recorded in again', () async {
      final id = (await store.current())!['id'] as String;
      await expectLater(
        store.cancelTransfer('someone-else', notebookId: id),
        throwsStateError,
      );
      await store.cancelTransfer(owner, notebookId: id);
      final doc = (await store.current())!;
      expect(doc['transfer_state'], 'local');
      expect(doc['owner_id'], isNull);
      expect(doc['id'], id, reason: 'the import identity is kept');
      await store.record(
        customerName: 'جديد',
        type: 'debt',
        amount: '5',
        description: 'بعد الإلغاء',
      );
    });

    test('can continue in a copy with new ids and the same balances', () async {
      final original = (await store.current())!;
      final copyId = await store.continueInCopy(original['id'] as String);
      expect(await store.continueInCopy(original['id'] as String), copyId);

      final copy = (await store.current())!;
      expect(copy['id'], copyId);
      expect(copy['transfer_state'], 'local');
      expect(copy['owner_id'], isNull);
      expect(copy['name'], contains('نسخة'));
      final oldIds = {
        for (final c in original['customers'] as List) c['id'],
        for (final e in original['entries'] as List) e['id'],
      };
      for (final e in copy['entries'] as List) {
        expect(oldIds.contains(e['id']), isFalse);
        expect(oldIds.contains(e['customer_id']), isFalse);
      }
      expect(
        LocalLedgerStore.transferSummary(copy)['balance_minor'],
        LocalLedgerStore.transferSummary(original)['balance_minor'],
      );
      // The copy is usable; the original stays frozen.
      await store.record(
        customerName: 'بعد النسخ',
        type: 'debt',
        amount: '1',
        description: 'قيد',
      );
      final notebooks = await store.notebooks();
      expect(
        notebooks.firstWhere(
          (n) => n['id'] == original['id'],
        )['transfer_state'],
        'transferring',
      );
    });
  });

  test(
    'an unreadable notebook file is set aside, kept, and replaced',
    () async {
      final folder = await Directory.systemTemp.createTemp('notebook-aside-');
      final location = p.join(folder.path, 'notebook.db');
      await File(location).writeAsString('not a database at all');
      final store = LocalLedgerStore(
        factory: databaseFactoryFfi,
        databasePath: location,
      );
      await expectLater(store.database, throwsA(anything));
      // A failed open is not cached forever.
      await expectLater(store.database, throwsA(anything));

      final aside = await store.setAsideUnreadableFile();
      expect(await File(aside).readAsString(), 'not a database at all');
      await store.create('دفتر جديد', 'YER');
      expect((await store.current())!['name'], 'دفتر جديد');
      await expectLater(store.setAsideUnreadableFile(), throwsStateError);
      await (await store.database).close();
    },
  );

  test('a database key is only created, never replaced', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final keys = DbEncryptionKeyStore();
    expect(await keys.existingPassphrase('x.db'), isNull);
    final created = await keys.passphraseFor('x.db');
    expect(await keys.existingPassphrase('x.db'), created);
    expect(await keys.passphraseFor('x.db'), created);
  });

  group('app lock after reinstalling', () {
    test('a PIN left with no preferences at all is forgotten', () async {
      FlutterSecureStorage.setMockInitialValues({
        'app_lock_pin_hash_v1': 'aGFzaA==',
        'app_lock_pin_salt_v1': 'c2FsdA==',
      });
      SharedPreferences.setMockInitialValues({});
      final service = AppLockService(hasLocalData: () async => false);
      await service.forgetLockFromPreviousInstall();
      expect(await service.isConfigured, isFalse);
    });

    test('a PIN is kept while app data is still on the device', () async {
      FlutterSecureStorage.setMockInitialValues({
        'app_lock_pin_hash_v1': 'aGFzaA==',
        'app_lock_pin_salt_v1': 'c2FsdA==',
      });
      SharedPreferences.setMockInitialValues({});
      final service = AppLockService(hasLocalData: () async => true);
      await service.forgetLockFromPreviousInstall();
      expect(await service.isConfigured, isTrue);
    });

    test('an existing install keeps its PIN', () async {
      FlutterSecureStorage.setMockInitialValues({
        'app_lock_pin_hash_v1': 'aGFzaA==',
        'app_lock_pin_salt_v1': 'c2FsdA==',
      });
      SharedPreferences.setMockInitialValues({'workspace_last': 'merchant'});
      final service = AppLockService(hasLocalData: () async => false);
      await service.forgetLockFromPreviousInstall();
      expect(await service.isConfigured, isTrue);
      // Once marked, the check never clears it later.
      SharedPreferences.setMockInitialValues({
        'app_lock_install_marker_v1': true,
      });
      await service.forgetLockFromPreviousInstall();
      expect(await service.isConfigured, isTrue);
    });
  });
}
