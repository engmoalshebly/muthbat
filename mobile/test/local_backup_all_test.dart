@Timeout(Duration(minutes: 5))
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/core/security/encrypted_backup.dart';
import 'package:muthbat/features/local_ledger/local_ledger_screen.dart';
import 'package:muthbat/features/local_ledger/local_ledger_store.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  late Directory folder;
  var counter = 0;
  var customers = 0;
  setUpAll(sqfliteFfiInit);
  setUp(
    () async =>
        folder = await Directory.systemTemp.createTemp('local-backup-all-'),
  );
  tearDown(() => folder.delete(recursive: true));

  Future<LocalLedgerStore> newStore({String? name}) async {
    final store = LocalLedgerStore(
      factory: databaseFactoryFfi,
      databasePath: '${folder.path}/store-${counter++}.db',
    );
    addTearDown(() async => (await store.database).close());
    if (name != null) await store.create(name, 'YER');
    return store;
  }

  Future<void> debt(LocalLedgerStore store, String amount) => store.record(
    description: 'بضاعة',
    customerName: 'عميل ${customers++}',
    type: 'debt',
    amount: amount,
  );

  /// A device holding two notebooks: its own and one restored from another.
  Future<LocalLedgerStore> deviceWithTwoNotebooks() async {
    final other = await newStore(name: 'دفتر قديم');
    await debt(other, '70');
    final device = await newStore(name: 'دفتري');
    await debt(device, '100');
    await device.restore(await other.backup());
    expect(await device.notebooks(), hasLength(2));
    return device;
  }

  test('one file brings back every notebook on a new phone', () async {
    final device = await deviceWithTwoNotebooks();
    final copy = await device.backupAll(password: 'kalimat-sirr-1');
    expect(LocalLedgerStore.looksLikeEncryptedBackup(copy.text), isTrue);

    final phone = await newStore();
    expect(await phone.restore(copy.text, password: 'kalimat-sirr-1'), 2);
    final byName = {
      for (final doc in await phone.notebooks()) doc['name']: doc,
    };
    expect(byName.keys, containsAll(['دفتري', 'دفتر قديم']));
    expect(
      {for (final doc in await phone.notebooks()) doc['id']},
      {for (final doc in await device.notebooks()) doc['id']},
    );
    expect((byName['دفتري']!['entries'] as List), hasLength(1));
    expect(await phone.current(), isNotNull);
    // Restoring the same file again changes nothing.
    await phone.restore(copy.text, password: 'kalimat-sirr-1');
    expect(await phone.notebooks(), hasLength(2));
  });

  test('a device with many notebooks still gets a restorable file', () async {
    // Only restoring older files can put this many notebooks on one device.
    final device = await newStore();
    for (var i = 0; i < 60; i++) {
      final old = await newStore(name: 'دفتر رقم $i');
      await device.restore(await old.backup());
    }
    final backup = await device.backupAll();

    final phone = await newStore();
    expect(await phone.restore(backup.text), 60);
    expect(await phone.notebooks(), hasLength(60));
  });

  test('a bad file or password leaves existing notebooks untouched', () async {
    final device = await deviceWithTwoNotebooks();
    final before = await device.notebooks();
    final active = await device.current();
    final copy = await device.backupAll(password: 'kalimat-sirr-1');
    await debt(device, '5');
    final changed = await device.notebooks();

    await expectLater(
      device.restore(copy.text, password: 'wrong-password'),
      throwsStateError,
    );
    // One tampered notebook rejects the whole bundle, not just that entry.
    final plain = jsonDecode((await device.backupAll()).text) as Map;
    ((plain['notebooks'] as List).last as Map)['sha256'] = 'x' * 64;
    await expectLater(device.restore(jsonEncode(plain)), throwsFormatException);
    (plain['notebooks'] as List).add((plain['notebooks'] as List).first);
    await expectLater(device.restore(jsonEncode(plain)), throwsFormatException);
    expect(await device.notebooks(), changed);
    expect(changed, isNot(before));
    expect((await device.current())!['id'], active!['id']);
  });

  test('older single-notebook backups still restore', () async {
    final old = await newStore(name: 'قديم');
    await debt(old, '12');
    final phone = await newStore();
    expect(await phone.restore(await old.backup()), 1);
    expect((await phone.current())!['name'], 'قديم');
  });

  test('backup status follows unbacked work', () async {
    final store = await newStore(name: 'دفتري');
    var status = await store.backupStatus();
    expect(status.hasData, isFalse);
    expect(status.hasUnbackedChanges, isFalse);

    await debt(store, '100');
    status = await store.backupStatus();
    expect(status.lastBackupAt, isNull);
    expect(status.hasUnbackedChanges, isTrue);
    expect(status.needsReminder(DateTime.now()), isTrue);

    final copy = await store.backupAll();
    // Creating the file is not a backup until it is confirmed saved.
    expect((await store.backupStatus()).hasUnbackedChanges, isTrue);
    final savedAt = DateTime.utc(2026, 12, 1, 9);
    await store.markBackedUp(copy.fingerprint, at: savedAt);
    status = await store.backupStatus();
    expect(status.lastBackupAt, savedAt);
    expect(status.hasUnbackedChanges, isFalse);
    expect(
      status.needsReminder(savedAt.add(const Duration(days: 30))),
      isFalse,
    );

    await debt(store, '5');
    status = await store.backupStatus();
    expect(status.hasUnbackedChanges, isTrue);
    expect(status.needsReminder(savedAt.add(const Duration(days: 2))), isFalse);
    expect(status.needsReminder(savedAt.add(const Duration(days: 7))), isTrue);

    // A file made before the latest entry does not cover it.
    await store.markBackedUp(copy.fingerprint);
    expect((await store.backupStatus()).hasUnbackedChanges, isTrue);
  });

  test('a crafted iteration count is refused before any key work', () async {
    final envelope =
        jsonDecode(await EncryptedBackupCodec.encrypt('{}', 'kalimat-sirr-1'))
            as Map<String, dynamic>;
    for (final bad in [1, 1000, 2000000000]) {
      await expectLater(
        EncryptedBackupCodec.decrypt({
          ...envelope,
          'iterations': bad,
        }, 'kalimat-sirr-1'),
        throwsFormatException,
      );
    }
    expect(
      await EncryptedBackupCodec.decrypt(envelope, 'kalimat-sirr-1'),
      '{}',
    );
  });

  testWidgets('the status card warns, then confirms coverage', (tester) async {
    final now = DateTime(2026, 12, 8, 12);
    var taps = 0;
    Future<void> show(LocalBackupStatus status) => tester.pumpWidget(
      MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: BackupStatusCard(
              status: status,
              onBackup: () => taps++,
              now: now,
            ),
          ),
        ),
      ),
    );

    await show(
      const LocalBackupStatus(
        lastBackupAt: null,
        hasData: true,
        hasUnbackedChanges: true,
      ),
    );
    expect(find.text('لا توجد نسخة احتياطية بعد'), findsOneWidget);
    await tester.tap(find.text('انسخ الآن'));
    expect(taps, 1);

    await show(
      LocalBackupStatus(
        lastBackupAt: now.subtract(const Duration(days: 9)),
        hasData: true,
        hasUnbackedChanges: true,
      ),
    );
    expect(find.text('توجد عمليات جديدة بلا نسخة احتياطية'), findsOneWidget);
    expect(find.textContaining('منذ 9 أيام'), findsOneWidget);

    await show(
      LocalBackupStatus(
        lastBackupAt: now.subtract(const Duration(hours: 3)),
        hasData: true,
        hasUnbackedChanges: false,
      ),
    );
    expect(find.text('كل عملياتك في نسخة احتياطية'), findsOneWidget);
    expect(find.text('انسخ الآن'), findsNothing);
  });
}
