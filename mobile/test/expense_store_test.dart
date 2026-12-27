@Timeout(Duration(minutes: 3))
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/features/expenses/data/expense_book.dart';
import 'package:muthbat/features/expenses/data/expense_store.dart';
import 'package:muthbat/features/expenses/data/expense_table.dart';
import 'package:muthbat/features/local_ledger/local_ledger_store.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:uuid/uuid.dart';

const alice = '3f1b1f0e-6a0c-4f52-9a57-8f8f5f3c1a11';
const bob = '7c2d9b44-1d0b-4b7e-8f0a-2f9d6f3e2b22';
const shop = '9a1d9b44-1d0b-4b7e-8f0a-2f9d6f3e2b33';

void main() {
  late Directory folder;
  late LocalLedgerStore ledger;
  late ExpenseStore store;
  String? viewer;
  var counter = 0;
  setUpAll(sqfliteFfiInit);
  setUp(() async {
    viewer = null;
    folder = await Directory.systemTemp.createTemp('expense-store-');
    ledger = LocalLedgerStore(
      factory: databaseFactoryFfi,
      databasePath: '${folder.path}/store-${counter++}.db',
      viewer: () => viewer,
    );
    store = ExpenseStore(ledger: ledger, clock: () => DateTime(2026, 12, 12));
  });
  tearDown(() async {
    await ledger.close();
    await folder.delete(recursive: true);
  });

  Future<void> spend([int amount = 5]) => store.edit(
    (book, today) => ExpenseBook.addExpense(
      book,
      requestId: const Uuid().v4(),
      minor: amount * 10000,
      currency: 'YER',
      category: 'food',
      day: today,
      today: today,
    ),
  );
  Future<void> move(String account, {bool finish = true}) async {
    await ledger.reserveTransfer(account);
    if (!finish) return;
    await ledger.markTransferCheckpoint(account, 'verified');
    await ledger.completeTransfer(account, shop);
  }

  test('the first expense creates the book', () async {
    expect(await store.books(), isEmpty);
    final before = ExpenseStore.changes.value;
    await spend();
    expect(ExpenseStore.changes.value, before + 1);
    await ledger.close();
    final books = await store.books();
    expect(books, hasLength(1));
    expect(books.single['currency'], 'YER');
    expect(books.single['owner_id'], isNull);
    expect(ExpenseBook.ops(books.single).single['minor'], 50000);
    await spend();
    expect(await store.books(), hasLength(1));
  });

  test('a new book uses the open notebook currency', () async {
    await ledger.create('دفتري', 'SAR');
    await store.edit((book, _) => ExpenseBook.setMonthStart(book, 5));
    expect((await store.books()).single['currency'], 'SAR');
  });

  test('a signed-in person without a notebook owns their book', () async {
    viewer = alice;
    await spend();
    expect((await store.books()).single['owner_id'], alice);
    for (final other in [null, bob]) {
      viewer = other;
      expect(await store.books(), isEmpty);
    }
  });

  test('beside a local notebook the book stays the device\'s', () async {
    await ledger.create('دفتري', 'YER');
    viewer = alice;
    await spend();
    expect((await store.books()).single['owner_id'], isNull);
  });

  test('without an account service the book has no owner', () async {
    viewer = LocalLedgerStore.unknownViewer;
    await spend();
    expect((await store.books()).single['owner_id'], isNull);
  });

  test('an older notebook file opens and is unchanged', () async {
    await ledger.create('دفتري', 'YER');
    await ledger.record(
      description: 'بضاعة',
      customerName: 'سالم',
      type: 'debt',
      amount: '100',
    );
    final db = await ledger.database;
    Future<Object?> text() async =>
        (await db.query('notebooks')).single['document'];
    final before = await text();
    expect(await store.books(), isEmpty);
    await spend();
    expect(await text(), before);
    expect(await db.getVersion(), 1);
  });

  test('moving the notebook makes the book private', () async {
    await ledger.create('دفتري', 'YER');
    await spend();
    viewer = alice;
    await move(alice);
    expect(await store.books(), hasLength(1));
    for (final other in [bob, null]) {
      viewer = other;
      expect(await store.books(), isEmpty);
    }
    // Another person's own book is a separate one, private as well.
    viewer = bob;
    await spend();
    expect((await store.books()).single['owner_id'], bob);
    viewer = alice;
    expect((await store.books()).single['owner_id'], alice);
  });

  test('another account cannot change or delete a private book', () async {
    await ledger.create('دفتري', 'YER');
    await spend();
    final id = (await store.books()).single['id'] as String;
    viewer = alice;
    await move(alice);
    viewer = bob;
    await expectLater(store.edit((_, _) {}, bookId: id), throwsStateError);
    await expectLater(store.delete(id), throwsStateError);
    viewer = alice;
    await store.delete(id);
    expect(await store.books(), isEmpty);
  });

  test('a reserved transfer changes nothing yet', () async {
    await ledger.create('دفتري', 'YER');
    await spend();
    viewer = alice;
    await move(alice, finish: false);
    viewer = null;
    expect(await store.books(), hasLength(1));
    viewer = alice;
    final id = (await ledger.notebooks()).single['id'] as String;
    await ledger.cancelTransfer(alice, notebookId: id);
    expect((await store.books()).single['owner_id'], isNull);
  });

  test('a book started in a moved notebook belongs to its account', () async {
    await ledger.create('دفتري', 'YER');
    viewer = alice;
    await move(alice);
    await spend();
    expect((await store.books()).single['owner_id'], alice);
    viewer = bob;
    expect(await store.books(), isEmpty);
  });

  test('deleting the account returns the book', () async {
    await ledger.create('دفتري', 'YER');
    await spend();
    viewer = alice;
    await move(alice);
    await ledger.releaseDeletedAccount(alice);
    viewer = null;
    expect(await store.books(), hasLength(1));
  });

  test('an account that has a book keeps its own', () async {
    await ledger.create('الأول', 'YER');
    await spend(1);
    viewer = alice;
    await move(alice);
    viewer = null;
    await spend(2);
    await ledger.create('الثاني', 'YER');
    viewer = alice;
    await move(alice);
    final books = await store.books();
    expect(books.map((b) => b['owner_id']), [alice, null]);
    expect(ExpenseBook.ops(books.first).single['minor'], 10000);
    // An edit without a choice goes to the person's own book.
    await spend(3);
    expect(ExpenseBook.ops((await store.books()).first), hasLength(2));
  });

  test('deleting a notebook keeps the book', () async {
    await ledger.create('دفتري', 'YER');
    await spend();
    final id = (await ledger.current())!['id'] as String;
    await ledger.deleteNotebook(id);
    expect(await store.books(), hasLength(1));
  });

  test('a failed edit saves nothing', () async {
    await spend();
    final before = jsonEncode(await store.books());
    final signal = ExpenseStore.changes.value;
    await expectLater(
      store.edit((book, _) {
        ExpenseBook.ops(book).clear();
        throw const FormatException('x');
      }),
      throwsFormatException,
    );
    expect(jsonEncode(await store.books()), before);
    expect(ExpenseStore.changes.value, signal);
  });

  test('bills are written down as time passes', () async {
    await store.edit(
      (book, today) => ExpenseBook.addPlan(
        book,
        kind: 'bill',
        name: 'إيجار',
        minor: 10000,
        currency: 'YER',
        category: 'home',
        day: 10,
        today: today,
      ),
    );
    final later = ExpenseStore(
      ledger: ledger,
      clock: () => DateTime(2027, 3, 15),
    );
    final months = ExpenseBook.dues(
      (await later.books()).single,
    ).map((due) => due['month']);
    expect(months, containsAll(['2026-12', '2027-01', '2027-02', '2027-03']));
  });

  test('a damaged book does not stop the notebook', () async {
    await ledger.create('دفتري', 'YER');
    final db = await ledger.database;
    await ensureExpenseTable(db);
    await db.insert('expense_books', {'id': 'broken', 'document': 'x'});
    await expectLater(store.books(), throwsFormatException);
    await expectLater(spend(), throwsFormatException);
    expect(await ledger.current(), isNotNull);
    await ledger.record(
      description: 'بضاعة',
      customerName: 'سالم',
      type: 'debt',
      amount: '100',
    );
    viewer = alice;
    await move(alice);
    await ledger.releaseDeletedAccount(alice);
    expect(await db.query('expense_books'), hasLength(1));
  });
}
