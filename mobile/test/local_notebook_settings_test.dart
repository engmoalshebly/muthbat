import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/features/local_ledger/local_ledger_store.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const alice = 'a1950000-0000-0000-0000-00000000000a';
const bob = 'b1950000-0000-0000-0000-00000000000b';

var _count = 0;
late Directory _folder;

LocalLedgerStore memoryStore({LocalNotebookViewer? viewer}) => LocalLedgerStore(
  factory: databaseFactoryFfi,
  databasePath: '${_folder.path}/notebooks-${_count++}.db',
  viewer: viewer,
);

void main() {
  setUpAll(() async {
    sqfliteFfiInit();
    _folder = await Directory.systemTemp.createTemp('notebook-settings-');
  });

  test('a whole-device restore skips only the conflicting notebook', () async {
    final device = memoryStore();
    await device.create('الدكان', 'YER');
    await device.record(
      customerName: 'سالم',
      type: 'debt',
      amount: '10',
      description: 'قيد',
    );
    final other = memoryStore();
    await other.create('المخزن', 'YER');
    await device.restore(await other.backup());
    final bundle = await device.backupAll();
    final shop = (await device.notebooks()).firstWhere(
      (n) => n['name'] == 'الدكان',
    );
    final store = (await device.notebooks()).firstWhere(
      (n) => n['name'] != 'الدكان',
    );

    // The shop changes and starts a transfer; the other one is deleted.
    await device.selectNotebook(shop['id'] as String);
    await device.record(
      customerName: 'جديد',
      type: 'debt',
      amount: '3',
      description: 'بعد النسخة',
    );
    await device.reserveTransfer(alice);
    await device.deleteNotebook(store['id'] as String);

    final outcome = await device.restoreDetailed(bundle.text);
    expect(outcome.restored, 1);
    expect(outcome.added, 1);
    expect(outcome.skippedReasons, hasLength(1));
    // The working notebook stays open after a whole-device restore.
    expect((await device.current())!['id'], shop['id']);
    expect(await device.notebooks(), hasLength(2));
    await (await device.database).close();
    await (await other.database).close();
  });

  test('an account never sees another account\'s notebook', () async {
    var viewer = alice;
    final device = memoryStore(viewer: () => viewer);
    await device.create('دفتر', 'YER');
    await device.record(
      customerName: 'عميل',
      type: 'debt',
      amount: '7',
      description: 'قيد',
    );
    await device.reserveTransfer(alice);
    expect(await device.notebooks(), hasLength(1));

    viewer = bob;
    expect(await device.notebooks(), isEmpty);
    expect(await device.current(), isNull);
    final id = (await device.backupStatus()).hasData;
    expect(id, isFalse, reason: 'not counted in this person\'s backups');
    await expectLater(device.backupAll(), throwsStateError);
    // This person can start their own notebook on the same phone.
    await device.create('دفتري', 'SAR');
    expect((await device.current())!['name'], 'دفتري');

    viewer = alice;
    expect(await device.notebooks(), hasLength(2));
    await (await device.database).close();
  });

  test(
    'a deleted account takes its moved notebooks and frees the rest',
    () async {
      final device = memoryStore(viewer: () => alice);
      await device.create('منقول', 'YER');
      await device.record(
        customerName: 'عميل',
        type: 'debt',
        amount: '5',
        description: 'قيد',
      );
      final moved = await device.reserveTransfer(alice);
      await device.markTransferCheckpoint(
        alice,
        'verified',
        notebookId: moved['id'] as String,
      );
      await device.completeTransfer(
        alice,
        'c1950000-0000-0000-0000-00000000000c',
        notebookId: moved['id'] as String,
      );
      final other = memoryStore();
      await other.create('عالق', 'YER');
      await other.record(
        customerName: 'آخر',
        type: 'debt',
        amount: '9',
        description: 'قيد',
      );
      await device.restore(await other.backup());
      final stuck = await device.reserveTransfer(alice);

      await device.releaseDeletedAccount(alice);
      final left = await device.notebooks();
      expect(left, hasLength(1));
      expect(left.single['id'], stuck['id']);
      expect(left.single['transfer_state'], 'local');
      expect(left.single['owner_id'], isNull);
      expect((await device.current())!['id'], stuck['id']);
      await (await device.database).close();
      await (await other.database).close();
    },
  );

  group('editing a notebook', () {
    late LocalLedgerStore device;
    late String id;
    setUp(() async {
      device = memoryStore();
      await device.create('قديم', 'YER');
      id = (await device.current())!['id'] as String;
    });
    tearDown(() async => (await device.database).close());

    test('rename, and currency only before the first entry', () async {
      await device.rename(id, '  الدكان الجديد ');
      await device.changeCurrency(id, 'USD');
      expect((await device.current())!['name'], 'الدكان الجديد');
      expect((await device.current())!['currency'], 'USD');
      await expectLater(device.rename(id, 'ا'), throwsFormatException);
      await device.record(
        customerName: 'عميل',
        type: 'debt',
        amount: '1',
        description: 'قيد',
      );
      await expectLater(device.changeCurrency(id, 'SAR'), throwsStateError);
    });

    test('a notebook being transferred cannot be deleted', () async {
      await device.record(
        customerName: 'عميل',
        type: 'debt',
        amount: '1',
        description: 'قيد',
      );
      await device.reserveTransfer(alice);
      await expectLater(device.deleteNotebook(id), throwsStateError);
      await device.cancelTransfer(alice, notebookId: id);
      await device.deleteNotebook(id);
      expect(await device.current(), isNull);
      await device.create('بداية جديدة', 'YER');
    });

    test('reversed entries are not counted as active', () async {
      final customer = await device.record(
        customerName: 'عميل',
        type: 'debt',
        amount: '10',
        description: 'قيد',
      );
      await device.record(
        customerId: customer,
        type: 'payment',
        amount: '2',
        description: 'سداد',
      );
      final debt = ((await device.current())!['entries'] as List).first;
      await device.reverse(debt['id'] as String, 'خطأ');
      final doc = (await device.current())!;
      expect((doc['entries'] as List), hasLength(3));
      expect(LocalLedgerStore.activeEntryCount(doc), 1);
    });
  });
}
