import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/features/local_ledger/local_ledger_store.dart';
import 'package:muthbat/features/customer/data/models/customer_summary_model.dart';
import 'package:muthbat/features/customer/presentation/screens/customer_balance_overview.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  test('SAR notebook matches catalog precision', () async {
    sqfliteFfiInit();
    final folder = await Directory.systemTemp.createTemp('ledger-scale-');
    final store = LocalLedgerStore(
      factory: databaseFactoryFfi,
      databasePath: '${folder.path}/review.db',
    );
    addTearDown(() async {
      await (await store.database).close();
      await folder.delete(recursive: true);
    });
    await store.create('دفتر', 'SAR');
    await expectLater(
      store.record(
        description: 'صنف',
        customerName: 'عميل',
        type: 'debt',
        amount: '0.001',
      ),
      throwsFormatException,
    );
  });
  test(
    'historical four-place amounts survive restore and transfer review',
    () async {
      sqfliteFfiInit();
      final folder = await Directory.systemTemp.createTemp('legacy-amount-');
      final store = LocalLedgerStore(
        factory: databaseFactoryFfi,
        databasePath: '${folder.path}/review.db',
      );
      addTearDown(() async {
        await (await store.database).close();
        await folder.delete(recursive: true);
      });
      await store.create('قديم', 'SAR');
      await store.record(
        description: 'سلعة',
        customerName: 'عميل',
        type: 'debt',
        amount: '1.00',
      );
      final legacy = (await store.current())!;
      legacy['entries'][0]['minor'] = 12345;
      final text = await LocalLedgerStore.encodeBackup(legacy);
      await store.restore(text);
      final restored = (await store.current())!;
      expect(LocalLedgerStore.legacyPrecisionCount(restored), 1);
      expect(
        LocalLedgerStore.transferSummary(restored)['balance_minor'],
        12345,
      );
      final reserved = await store.reserveTransfer(
        '11111111-1111-4111-8111-111111111111',
        expectedSnapshot: restored,
      );
      expect(reserved['entries'][0]['minor'], 12345);
    },
  );
  testWidgets('customer sees the smallest KWD unit', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CustomerBalanceOverview(
            summaries: [
              CustomerBusinessSummary(
                businessCustomerId: '1',
                businessId: 'a',
                businessName: 'shop',
                currencyCode: 'KWD',
                currentBalance: 0.001,
                entryCount: 1,
              ),
            ],
          ),
        ),
      ),
    );

    expect(find.text('\u20660.001\u2069 د.ك'), findsOneWidget);
  });
  test('repeating an older restore preserves one historical copy', () async {
    sqfliteFfiInit();
    final folder = await Directory.systemTemp.createTemp('ledger-review-');
    final store = LocalLedgerStore(
      factory: databaseFactoryFfi,
      databasePath: '${folder.path}/review.db',
    );
    addTearDown(() async {
      await (await store.database).close();
      await folder.delete(recursive: true);
    });
    await store.create('دفتر', 'SAR');
    await store.record(
      description: 'سلعة',
      customerName: 'عميل',
      type: 'debt',
      amount: '100',
    );
    final copy = await store.backupAll();
    await store.record(
      description: 'سلعة ثانية',
      customerName: 'عميل آخر',
      type: 'debt',
      amount: '25',
    );
    await store.restore(copy.text);
    expect(await store.notebooks(), hasLength(2));
    await store.restore(copy.text);
    final books = await store.notebooks();

    expect(books.length, 2);
    expect(
      books.map((b) => LocalLedgerStore.transferSummary(b)['balance_minor']),
      unorderedEquals([1250000, 1000000]),
    );
    final historical = (await store.current())!['id'];
    await store.record(
      description: 'قيد إضافي',
      customerName: 'عميل ثالث',
      type: 'debt',
      amount: '5',
    );
    await expectLater(store.restore(copy.text), throwsStateError);
    expect((await store.current())!['id'], historical);
    expect(
      (await store.notebooks()).map(
        (b) => LocalLedgerStore.transferSummary(b)['balance_minor'],
      ),
      unorderedEquals([1250000, 1050000]),
    );
  });
}
