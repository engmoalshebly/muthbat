import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:muthbat/features/local_ledger/local_ledger_store.dart';

void main() {
  late LocalLedgerStore store;
  setUpAll(sqfliteFfiInit);
  setUp(() async {
    store = LocalLedgerStore(
      factory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
    );
    await store.create('', 'YER');
  });
  tearDown(() async => (await store.database).close());
  test(
    'category report separates types and excludes reversed entries',
    () async {
      final id = await store.record(
        customerName: 'تصنيفات',
        type: 'debt',
        amount: '100',
        description: 'شراء مواد',
        category: 'مشتريات',
      );
      await store.record(
        customerId: id,
        type: 'payment',
        amount: '20',
        description: 'سداد نقدي',
        category: 'مشتريات',
      );
      final payment = ((await store.current())!['entries'] as List).last;
      await store.reverse(payment['id'], 'تصحيح اختبار');
      final doc = (await store.current())!;
      expect(LocalLedgerStore.categoryTotals(doc)['مشتريات'], {
        'debt': 1000000,
        'payment': 0,
        'discount': 0,
      });
      final restored = LocalLedgerStore.decodeBackup(await store.backup());
      expect(
        LocalLedgerStore.categoryTotals(restored),
        LocalLedgerStore.categoryTotals(doc),
      );
    },
  );
  test('an amount typed with a comma keeps its fraction', () async {
    for (final amount in ['12,5', '١٢،٥', '1,250']) {
      await store.record(
        customerName: 'عميل $amount',
        type: 'debt',
        amount: amount,
        description: 'شراء مواد',
      );
    }
    final entries = (await store.current())!['entries'] as List;
    expect(entries.map((e) => e['minor']), [125000, 125000, 12500000]);
  });
  test('missing description cannot create a customer or entry', () async {
    await expectLater(
      store.record(
        customerName: 'اختبار',
        type: 'debt',
        amount: '10',
        description: '  ',
      ),
      throwsFormatException,
    );
    expect((await store.current())!['customers'], isEmpty);
    expect((await store.current())!['entries'], isEmpty);
  });
  test('same request is saved once and changed payload is rejected', () async {
    final id = await store.record(
      description: 'قيد اختبار',
      customerName: 'حساب اختبار',
      type: 'debt',
      amount: '10',
      requestId: 'request-1',
    );
    expect(
      await store.record(
        description: 'قيد اختبار',
        customerName: 'حساب اختبار',
        type: 'debt',
        amount: '10',
        requestId: 'request-1',
      ),
      id,
    );
    expect(((await store.current())!['entries'] as List).length, 1);
    await expectLater(
      store.record(
        description: 'قيد اختبار',
        customerName: 'حساب اختبار',
        type: 'debt',
        amount: '20',
        requestId: 'request-1',
      ),
      throwsStateError,
    );
  });
  test(
    'chronological display preserves insertion order on equal timestamps',
    () {
      final list = [
        {'occurred_at': '2026-09-10T12:00:00Z', 'id': 1},
        {'occurred_at': '2026-09-09T12:00:00Z', 'id': 2},
        {'occurred_at': '2026-09-09T12:00:00Z', 'id': 3},
      ];
      expect(LocalLedgerStore.chronological(list).map((e) => e['id']), [
        2,
        3,
        1,
      ]);
      expect(list.first['id'], 1);
    },
  );

  test(
    'closing and reopening preserves entries and backup restores on a new device',
    () async {
      final folder = await Directory.systemTemp.createTemp(
        'muthbat-notebook-test-',
      );
      final location = '${folder.path}/notebook.db';
      final persistent = LocalLedgerStore(
        factory: databaseFactoryFfi,
        databasePath: location,
      );
      await persistent.create('بقالتي', 'SAR');
      final id = await persistent.record(
        description: 'قيد اختبار',
        customerName: 'عميل',
        type: 'debt',
        amount: '123.45',
      );
      await (await persistent.database).close();
      final reopened = LocalLedgerStore(
        factory: databaseFactoryFfi,
        databasePath: location,
      );
      expect(
        LocalLedgerStore.balance((await reopened.current())!, id),
        1234500,
      );
      final restored = LocalLedgerStore(
        factory: databaseFactoryFfi,
        databasePath: '${folder.path}/restored.db',
      );
      await restored.restore(await reopened.backup());
      expect(await restored.current(), await reopened.current());
      await (await reopened.database).close();
      await (await restored.database).close();
    },
  );

  test(
    'first use needs no user or network and saves customer plus debt atomically',
    () async {
      final id = await store.record(
        description: 'قيد اختبار',
        customerName: 'أحمد',
        type: 'debt',
        amount: '١٢٫٣٤',
      );
      final doc = (await store.current())!;
      expect(doc['name'], 'حساباتي');
      expect(doc['owner_id'], isNull);
      expect(LocalLedgerStore.balance(doc, id), 123400);
      expect((doc['customers'] as List).length, 1);
      expect((doc['entries'] as List).length, 1);
    },
  );
  test(
    'debt payment discount and reversal keep exact balance and forbid repeat reversal',
    () async {
      final id = await store.record(
        description: 'قيد اختبار',
        customerName: 'عميل',
        type: 'debt',
        amount: '100',
      );
      await store.record(
        description: 'قيد اختبار',
        customerId: id,
        type: 'payment',
        amount: '20',
      );
      final payment = ((await store.current())!['entries'] as List).last['id'];
      await store.record(
        description: 'قيد اختبار',
        customerId: id,
        type: 'discount',
        amount: '10',
      );
      await store.reverse(payment, 'تصحيح دفعة');
      expect(LocalLedgerStore.balance((await store.current())!, id), 900000);
      await expectLater(
        store.reverse(payment, 'مرة أخرى'),
        throwsFormatException,
      );
      expect(((await store.current())!['entries'] as List).length, 4);
    },
  );
  test('failed transaction does not leave an orphan customer', () async {
    await expectLater(
      store.record(
        description: 'قيد اختبار',
        customerName: 'عميل جديد',
        type: 'discount',
        amount: '5',
      ),
      throwsFormatException,
    );
    expect((await store.current())!['customers'], isEmpty);
    expect((await store.current())!['entries'], isEmpty);
  });
  test('concurrent writes are serialized with no lost entries', () async {
    final id = await store.record(
      description: 'قيد اختبار',
      customerName: 'عميل',
      type: 'debt',
      amount: '0.01',
    );
    await Future.wait(
      List.generate(
        20,
        (_) => store.record(
          description: 'قيد اختبار',
          customerId: id,
          type: 'debt',
          amount: '0.01',
        ),
      ),
    );
    expect(LocalLedgerStore.balance((await store.current())!, id), 2100);
  });
  test(
    'discount cannot exceed balance and negative/invalid money is rejected',
    () async {
      final id = await store.record(
        description: 'قيد اختبار',
        customerName: 'عميل',
        type: 'debt',
        amount: '1',
      );
      for (final amount in ['-1', '0', '1.00001', 'Infinity']) {
        await expectLater(
          store.record(
            description: 'قيد اختبار',
            customerId: id,
            type: 'debt',
            amount: amount,
          ),
          throwsFormatException,
        );
      }
      await expectLater(
        store.record(
          description: 'قيد اختبار',
          customerId: id,
          type: 'discount',
          amount: '2',
        ),
        throwsFormatException,
      );
      expect(LocalLedgerStore.balance((await store.current())!, id), 10000);
    },
  );
  test('backup validates checksum and every financial reference', () async {
    await store.record(
      description: 'قيد اختبار',
      customerName: 'عميل',
      type: 'debt',
      amount: '1',
    );
    final text = await store.backup();
    final restored = LocalLedgerStore.decodeBackup(text);
    expect(restored, await store.current());
    final envelope = jsonDecode(text) as JsonMap;
    envelope['sha256'] = 'broken';
    expect(
      () => LocalLedgerStore.decodeBackup(jsonEncode(envelope)),
      throwsFormatException,
    );
    final tampered = jsonDecode(envelope['payload']) as JsonMap;
    tampered['entries'][0]['customer_id'] =
        'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';
    envelope['payload'] = jsonEncode(tampered);
    envelope['sha256'] = sha256
        .convert(utf8.encode(envelope['payload']))
        .toString();
    expect(
      () => LocalLedgerStore.decodeBackup(jsonEncode(envelope)),
      throwsFormatException,
    );
  });
  test('restore never overwrites an existing notebook', () async {
    final text = await store.backup();
    await store.record(
      description: 'بعد النسخة',
      customerName: 'عميل',
      type: 'debt',
      amount: '10',
    );
    final original = await store.current();
    await store.restore(text);
    final restored = await store.current();
    expect(restored!['id'], isNot(original!['id']));
    expect((await store.notebooks()).length, 2);
    await store.selectNotebook(original['id'] as String);
    expect(await store.current(), original);
  });
  test('restoring an identical backup again creates no copy', () async {
    final text = await store.backup();
    final original = await store.current();
    await store.restore(text);
    await store.restore(text);
    expect(await store.notebooks(), [original]);
    expect(await store.current(), original);
  });
  test(
    'a password-protected backup round-trips into a fresh store and rejects wrong or missing passwords',
    () async {
      await store.record(
        description: 'قيد محمي',
        customerName: 'عميل',
        type: 'debt',
        amount: '55',
      );
      final text = await store.backup(password: 'sirr-quwi-123');
      expect(LocalLedgerStore.looksLikeEncryptedBackup(text), isTrue);
      expect(
        LocalLedgerStore.looksLikeEncryptedBackup(await store.backup()),
        isFalse,
      );

      final folder = await Directory.systemTemp.createTemp(
        'muthbat-encrypted-backup-test-',
      );
      Future<LocalLedgerStore> freshStore() async => LocalLedgerStore(
        factory: databaseFactoryFfi,
        databasePath:
            '${folder.path}/restored-${DateTime.now().microsecondsSinceEpoch}.db',
      );

      await expectLater((await freshStore()).restore(text), throwsStateError);
      await expectLater(
        (await freshStore()).restore(text, password: 'wrong-password'),
        throwsStateError,
      );

      final restored = await freshStore();
      await restored.restore(text, password: 'sirr-quwi-123');
      expect(await restored.current(), await store.current());
    },
  );
  test(
    'transfer reserves account durably, freezes edits, and permits same account retry',
    () async {
      const owner = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';
      const other = 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb';
      final id = await store.record(
        description: 'قيد اختبار',
        customerName: 'عميل',
        type: 'debt',
        amount: '50',
      );
      final first = await store.reserveTransfer(owner);
      expect(first['transfer_checkpoint'], 'reserved');
      expect(await store.reserveTransfer(owner), first);
      await expectLater(store.reserveTransfer(other), throwsStateError);
      await expectLater(
        store.record(
          description: 'قيد اختبار',
          customerId: id,
          type: 'debt',
          amount: '10',
        ),
        throwsStateError,
      );
      await expectLater(store.completeTransfer(other, other), throwsStateError);
      await store.markTransferCheckpoint(
        owner,
        'backup_created',
        backupPath: '/private/transfer-backup.enc',
      );
      expect((await store.current())!['transfer_checkpoint'], 'backup_created');
      await store.reserveTransfer(owner);
      expect((await store.current())!['transfer_checkpoint'], 'backup_created');
      await store.markTransferCheckpoint(owner, 'uploaded');
      await store.markTransferCheckpoint(owner, 'backup_created');
      expect((await store.current())!['transfer_checkpoint'], 'uploaded');
      await expectLater(store.completeTransfer(owner, other), throwsStateError);
      await store.markTransferCheckpoint(owner, 'verified');
      await store.completeTransfer(owner, other);
      expect((await store.current())!['transfer_state'], 'complete');
      expect((await store.current())!['transfer_checkpoint'], 'complete');
      expect(LocalLedgerStore.balance((await store.current())!, id), 500000);
    },
  );

  test(
    'transfer checkpoints remain attached to their notebook after switching',
    () async {
      const owner = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';
      final reviewed = (await store.current())!;
      final originalId = reviewed['id'] as String;
      final backup = await store.backup();
      await store.reserveTransfer(owner, expectedSnapshot: reviewed);
      await store.restore(backup);
      // A reserved notebook restore must reuse its original import key.
      expect((await store.current())!['id'], originalId);
      // Open a genuinely different local notebook to exercise targeted progress.
      final other = LocalLedgerStore.decodeBackup(backup);
      other['id'] = 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb';
      await store.restore(await LocalLedgerStore.encodeBackup(other));
      final restoredId = (await store.current())!['id'];
      await store.markTransferCheckpoint(
        owner,
        'backup_created',
        notebookId: originalId,
      );
      expect((await store.current())!['id'], restoredId);
      expect((await store.current())!['transfer_state'], 'local');
      await store.selectNotebook(originalId);
      expect((await store.current())!['transfer_checkpoint'], 'backup_created');
    },
  );

  test('transfer review reports exact counts currency and balances', () async {
    final customer = await store.record(
      description: 'دين محلي',
      customerName: 'عميل مدين',
      type: 'debt',
      amount: '12.34',
      category: 'مواد غذائية',
    );
    await store.record(
      description: 'دفعة محلية',
      customerId: customer,
      type: 'payment',
      amount: '2.34',
    );
    final advance = await store.record(
      description: 'دين مؤقت',
      customerName: 'عميل مقدم',
      type: 'debt',
      amount: '1',
    );
    await store.record(
      description: 'دفعة مقدمة',
      customerId: advance,
      type: 'payment',
      amount: '2',
    );
    expect(LocalLedgerStore.transferSummary((await store.current())!), {
      'customer_count': 2,
      'entry_count': 4,
      'category_count': 1,
      'currency': 'YER',
      'balance_minor': 90000,
      'positive_balance_count': 1,
      'advance_balance_count': 1,
    });
  });
  group('multi-currency notebooks', () {
    test('balances are kept per currency and never added together', () async {
      final id = await store.record(
        customerName: 'عميل العملات',
        type: 'debt',
        amount: '1000',
        description: 'دين بالريال اليمني',
      );
      await store.record(
        customerId: id,
        type: 'debt',
        amount: '50.25',
        currency: 'SAR',
        description: 'دين بالريال السعودي',
      );
      await store.record(
        customerId: id,
        type: 'payment',
        amount: '20',
        currency: 'SAR',
        description: 'دفعة بالسعودي',
      );
      await store.record(
        customerId: id,
        type: 'debt',
        amount: '10',
        currency: 'USD',
        description: 'دين بالدولار',
      );
      final doc = (await store.current())!;
      expect(doc['version'], 2);
      expect(LocalLedgerStore.isMultiCurrency(doc), isTrue);
      expect(LocalLedgerStore.currenciesIn(doc), ['YER', 'SAR', 'USD']);
      expect(LocalLedgerStore.balance(doc, id), 10000000);
      expect(LocalLedgerStore.balance(doc, id, currency: 'SAR'), 302500);
      expect(LocalLedgerStore.balance(doc, id, currency: 'USD'), 100000);
      expect(LocalLedgerStore.balances(doc, id), {
        'YER': 10000000,
        'SAR': 302500,
        'USD': 100000,
      });
      expect(
        LocalLedgerStore.categoryTotals(doc, currency: 'SAR').values.single,
        {'debt': 502500, 'payment': 200000, 'discount': 0},
      );
      // The notebook's own totals ignore the other currencies.
      expect(
        LocalLedgerStore.categoryTotals(doc).values.single['debt'],
        10000000,
      );
      LocalLedgerStore.validate(doc);
    });

    test('a discount is limited by the debt in its own currency', () async {
      final id = await store.record(
        customerName: 'خصم بالعملة',
        type: 'debt',
        amount: '5000',
        description: 'دين يمني كبير',
      );
      await store.record(
        customerId: id,
        type: 'debt',
        amount: '10',
        currency: 'USD',
        description: 'دين بالدولار',
      );
      await expectLater(
        store.record(
          customerId: id,
          type: 'discount',
          amount: '11',
          currency: 'USD',
          description: 'خصم أكبر من الدين',
        ),
        throwsFormatException,
      );
      await store.record(
        customerId: id,
        type: 'discount',
        amount: '10',
        currency: 'USD',
        description: 'خصم كامل',
      );
      final doc = (await store.current())!;
      expect(LocalLedgerStore.balance(doc, id, currency: 'USD'), 0);
      expect(LocalLedgerStore.balances(doc, id), {'YER': 50000000});
    });

    test('more than two decimals and unknown currencies are refused', () async {
      await expectLater(
        store.record(
          customerName: 'كسور',
          type: 'debt',
          amount: '10.555',
          description: 'مبلغ بكسور',
        ),
        throwsFormatException,
      );
      await expectLater(
        store.record(
          customerName: 'يورو',
          type: 'debt',
          amount: '10',
          currency: 'EUR',
          description: 'عملة غير مدعومة',
        ),
        throwsFormatException,
      );
    });

    test('a reversal keeps the currency of the entry it reverses', () async {
      final id = await store.record(
        customerName: 'عكس بالدولار',
        type: 'debt',
        amount: '15',
        currency: 'USD',
        description: 'دين بالدولار',
      );
      final entry = ((await store.current())!['entries'] as List).last;
      await store.reverse(entry['id'], 'تسجيل خاطئ');
      final doc = (await store.current())!;
      expect((doc['entries'] as List).last['currency'], 'USD');
      expect(LocalLedgerStore.balance(doc, id, currency: 'USD'), 0);
      LocalLedgerStore.validate(doc);
    });

    test('older notebooks without entry currencies stay version 1', () async {
      final id = await store.record(
        customerName: 'دفتر قديم',
        type: 'debt',
        amount: '100',
        description: 'دين عادي',
      );
      final doc = (await store.current())!;
      expect(doc['version'], 1);
      expect(
        ((doc['entries'] as List).last as Map).containsKey('currency'),
        isFalse,
      );
      expect(LocalLedgerStore.balances(doc, id), {'YER': 1000000});
      // A version-1 notebook may not carry entry currencies.
      final forged = jsonDecode(jsonEncode(doc)) as Map<String, dynamic>;
      ((forged['entries'] as List).last as Map)['currency'] = 'SAR';
      expect(() => LocalLedgerStore.validate(forged), throwsFormatException);
    });
  });
}
