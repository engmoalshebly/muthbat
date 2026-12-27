@Timeout(Duration(minutes: 5))
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:muthbat/features/expenses/data/expense_book.dart';
import 'package:muthbat/features/expenses/data/expense_store.dart';
import 'package:muthbat/features/expenses/data/expense_table.dart';
import 'package:muthbat/features/local_ledger/local_ledger_screen.dart';
import 'package:muthbat/features/local_ledger/local_ledger_store.dart';
import 'package:muthbat/features/local_ledger/notebook_cloud_backup.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show SupabaseClient;
import 'package:uuid/uuid.dart';

const alice = '3f1b1f0e-6a0c-4f52-9a57-8f8f5f3c1a11';
const bob = '7c2d9b44-1d0b-4b7e-8f0a-2f9d6f3e2b22';

void main() {
  late Directory folder;
  String? viewer;
  var counter = 0;
  setUpAll(sqfliteFfiInit);
  setUp(() async {
    viewer = null;
    SharedPreferences.setMockInitialValues({});
    folder = await Directory.systemTemp.createTemp('expense-backup-');
  });
  tearDown(() => folder.delete(recursive: true));

  LocalLedgerStore phone() {
    final ledger = LocalLedgerStore(
      factory: databaseFactoryFfi,
      databasePath: '${folder.path}/store-${counter++}.db',
      viewer: () => viewer,
    );
    addTearDown(ledger.close);
    return ledger;
  }

  ExpenseStore of(LocalLedgerStore ledger) =>
      ExpenseStore(ledger: ledger, clock: () => DateTime(2026, 12, 12));
  Future<void> spend(LocalLedgerStore ledger, [int amount = 5]) =>
      of(ledger).edit(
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
  Future<void> debt(LocalLedgerStore ledger, [String name = 'سالم']) =>
      ledger.record(
        description: 'بضاعة',
        customerName: name,
        type: 'debt',
        amount: '100',
      );
  Future<LocalLedgerStore> both() async {
    final ledger = phone();
    await ledger.create('دفتري', 'YER');
    await debt(ledger);
    await spend(ledger);
    return ledger;
  }

  Future<List<String>> prints(LocalLedgerStore ledger) async {
    final all = await ledger.readableExpenseBooks(await ledger.database);
    return [for (final book in all.books) ExpenseBook.fingerprint(book)];
  }

  test('a phone without expenses keeps its old fingerprint', () async {
    final ledger = phone();
    await ledger.create('دفتري', 'YER');
    await debt(ledger);
    final copy = await ledger.backupAll();
    // As every installed version calculates it today.
    final old = sha256
        .convert(
          utf8.encode(
            (await ledger.notebooks())
                .map(LocalLedgerStore.transferFingerprint)
                .join(','),
          ),
        )
        .toString();
    expect(copy.fingerprint, old);
    expect((jsonDecode(copy.text) as Map).containsKey('expenses'), isFalse);
    await ledger.markBackedUp(old);
    expect((await ledger.backupStatus()).hasUnbackedChanges, isFalse);
    // An older file, without the field.
    final result = await phone().restoreDetailed(copy.text);
    expect([result.added, result.expensesAdded], [1, 0]);
  });

  test('expenses come back on a new phone', () async {
    final ledger = await both();
    for (final password in [null, 'kalimat-sirr-1']) {
      final copy = await ledger.backupAll(password: password);
      final other = phone();
      final result = await other.restoreDetailed(copy.text, password: password);
      expect([result.added, result.expensesAdded], [1, 1]);
      expect(await prints(other), await prints(ledger));
    }
  });

  test('restoring twice changes nothing', () async {
    final ledger = await both();
    final result = await ledger.restoreDetailed(
      (await ledger.backupAll()).text,
    );
    expect([result.added, result.expensesAdded], [0, 0]);
    expect(result.expenseConflicts, isEmpty);
    expect(result.skippedReasons, isEmpty);
  });

  test('a different book is never replaced by itself', () async {
    final ledger = await both();
    final copy = await ledger.backupAll();
    await spend(ledger, 7);
    final now = await prints(ledger);
    final result = await ledger.restoreDetailed(copy.text);
    expect(result.expensesAdded, 0);
    expect(await prints(ledger), now);
    final conflict = result.expenseConflicts.single;
    expect(ExpenseBook.ops(conflict.kept), hasLength(2));
    expect(ExpenseBook.ops(conflict.backup), hasLength(1));

    await ledger.replaceExpenseBook(conflict);
    final books = await of(ledger).books();
    expect(ExpenseBook.ops(books.single), hasLength(1));
  });

  test('a book of another start is a conflict too', () async {
    final copy = await (await both()).backupAll();
    final other = phone();
    await spend(other, 9);
    final result = await other.restoreDetailed(copy.text);
    expect(result.added, 1);
    await other.replaceExpenseBook(result.expenseConflicts.single);
    final books = await of(other).books();
    expect(ExpenseBook.ops(books.single).single['minor'], 50000);
  });

  test('another account\'s book is not shown', () async {
    final ledger = await both();
    final before = await ledger.backupAll();
    viewer = alice;
    await ledger.reserveTransfer(alice);
    await ledger.markTransferCheckpoint(alice, 'verified');
    await ledger.completeTransfer(alice, bob);
    await spend(ledger, 7);
    final hers = await prints(ledger);
    viewer = bob;
    // Made before the move, so it carries the same book.
    final result = await ledger.restoreDetailed(before.text);
    expect(result.expenseConflicts, isEmpty);
    expect(result.expensesAdded, 0);
    expect(result.skippedReasons.join(), contains('حسابًا آخر'));
    expect(await prints(ledger), isEmpty);
    viewer = alice;
    expect(await prints(ledger), hers);
    // Hers stays hers after she chooses the older one.
    final own = await ledger.restoreDetailed(before.text);
    await ledger.replaceExpenseBook(own.expenseConflicts.single);
    expect((await of(ledger).books()).single['owner_id'], alice);
  });

  test('another account cannot replace a private book', () async {
    final ledger = await both();
    viewer = alice;
    await ledger.reserveTransfer(alice);
    await ledger.markTransferCheckpoint(alice, 'verified');
    await ledger.completeTransfer(alice, bob);
    final mine = (await of(ledger).books()).single;
    viewer = bob;
    await expectLater(
      ledger.replaceExpenseBook((kept: mine, backup: mine)),
      throwsStateError,
    );
    expect(
      await ledger.backupAll().then((c) => c.text, onError: (_) => ''),
      isNot(contains(mine['id'] as String)),
    );
  });

  test('two books in one file both come back', () async {
    final ledger = await both();
    final db = await ledger.database;
    final second = ExpenseBook.create(currency: 'SAR');
    ExpenseBook.setMonthStart(second, 9);
    await writeExpenseBook(db, second);
    final copy = await ledger.backupAll();
    final other = phone();
    final result = await other.restoreDetailed(copy.text);
    expect(result.expensesAdded, 2);
    expect(result.expenseConflicts, isEmpty);
  });

  test('a file with expenses only', () async {
    final ledger = phone();
    await spend(ledger);
    expect((await ledger.backupStatus()).hasData, isTrue);
    final copy = await ledger.backupAll();
    final other = phone();
    final result = await other.restoreDetailed(copy.text);
    expect([result.restored, result.expensesAdded], [0, 1]);
    expect(await other.current(), isNull);
    // The open notebook of a phone that has one stays open.
    final third = phone();
    await third.create('دفتري', 'YER');
    await third.restoreDetailed(copy.text);
    expect((await third.current())!['name'], 'دفتري');
  });

  test('nothing at all is still refused', () async {
    await expectLater(phone().backupAll(), throwsStateError);
  });

  test('conflicting notebooks do not stop the expenses', () async {
    final ledger = phone();
    await ledger.create('دفتري', 'YER');
    await debt(ledger);
    await spend(ledger);
    final copy = await ledger.backupAll();
    // The same notebook moved to an account with other contents.
    final id = (await of(ledger).books()).single['id'] as String;
    await of(ledger).delete(id);
    await debt(ledger, 'علي');
    viewer = alice;
    await ledger.reserveTransfer(alice);
    final result = await ledger.restoreDetailed(copy.text);
    expect([result.restored, result.expensesAdded], [0, 1]);
    expect(result.skippedReasons, hasLength(1));
  });

  test('a damaged expenses part does not stop the debts', () async {
    final copy = await (await both()).backupAll();
    Map<String, dynamic> changed(void Function(Map<String, dynamic>) change) {
      final envelope = jsonDecode(copy.text) as Map<String, dynamic>;
      change(envelope);
      return envelope;
    }

    for (final change in <void Function(Map<String, dynamic>)>[
      (e) => (e['expenses'] as List).first['sha256'] = 'x',
      (e) => e['expenses'] = 'x',
      (e) => (e['expenses'] as List).add((e['expenses'] as List).first),
    ]) {
      final other = phone();
      final result = await other.restoreDetailed(jsonEncode(changed(change)));
      expect([result.added, result.expensesAdded], [1, 0]);
      expect(result.skippedReasons.single, contains('المصروفات'));
      expect(await prints(other), isEmpty);
      // Without a notebook there is nothing to bring back.
      await expectLater(
        phone().restoreDetailed(
          jsonEncode(changed(change)..['notebooks'] = <Object>[]),
        ),
        throwsFormatException,
      );
    }
    await expectLater(
      phone().restoreDetailed(
        jsonEncode(
          changed(
            (e) => e
              ..['notebooks'] = <Object>[]
              ..remove('expenses'),
          ),
        ),
      ),
      throwsFormatException,
    );
  });

  test('a private copy of a device book is not offered to others', () async {
    final first = await both();
    final second = phone();
    await second.restoreDetailed((await first.backupAll()).text);
    viewer = alice;
    await second.reserveTransfer(alice);
    await second.markTransferCheckpoint(alice, 'verified');
    await second.completeTransfer(alice, bob);
    await spend(second, 7);
    final hers = (await second.backupAll()).text;
    for (final other in [null, bob]) {
      viewer = other;
      final before = await prints(first);
      final result = await first.restoreDetailed(hers);
      expect(result.expenseConflicts, isEmpty);
      expect(result.skippedReasons.join(), contains('حسابًا آخر'));
      expect(await prints(first), before);
    }
  });

  test('a copy for someone else can leave the expenses out', () async {
    final ledger = await both();
    final copy = await ledger.backupAll(includeExpenses: false);
    expect(jsonDecode(copy.text), isNot(contains('expenses')));
    // The expenses still have no copy.
    await ledger.markBackedUp(copy.fingerprint);
    expect((await ledger.backupStatus()).hasUnbackedChanges, isTrue);
    final only = phone();
    await spend(only);
    await expectLater(only.backupAll(includeExpenses: false), throwsStateError);
  });

  test('a new expense needs a new backup', () async {
    final ledger = await both();
    await ledger.markBackedUp((await ledger.backupAll()).fingerprint);
    expect((await ledger.backupStatus()).hasUnbackedChanges, isFalse);
    await of(ledger).books();
    expect((await ledger.backupStatus()).hasUnbackedChanges, isFalse);
    await spend(ledger);
    expect((await ledger.backupStatus()).hasUnbackedChanges, isTrue);
  });

  test('a damaged book does not stop the debts from being saved', () async {
    final ledger = phone();
    await ledger.create('دفتري', 'YER');
    await debt(ledger);
    final db = await ledger.database;
    await ensureExpenseTable(db);
    await db.insert('expense_books', {'id': 'broken', 'document': 'x'});
    expect((await ledger.backupStatus()).hasData, isTrue);
    expect((await ledger.backupAll()).text, contains('notebooks'));
  });

  test('cloud copy without a notebook says why', () async {
    var calls = 0;
    final client = SupabaseClient(
      'https://example.test',
      'anon',
      httpClient: MockClient((request) async {
        calls++;
        return http.Response('{}', 200, request: request);
      }),
    );
    String jwt(Map<String, Object> body) =>
        '${base64Url.encode(utf8.encode('{"alg":"HS256"}'))}.'
                '${base64Url.encode(utf8.encode(jsonEncode(body)))}.c2ln'
            .replaceAll('=', '');
    final expires =
        DateTime.now().add(const Duration(hours: 2)).millisecondsSinceEpoch ~/
        1000;
    await client.auth.recoverSession(
      jsonEncode({
        'access_token': jwt({'sub': alice, 'exp': expires}),
        'refresh_token': 'r',
        'token_type': 'bearer',
        'expires_in': 7200,
        'expires_at': expires,
        'user': {
          'id': alice,
          'aud': 'authenticated',
          'app_metadata': <String, Object>{},
          'user_metadata': <String, Object>{},
          'created_at': '2026-01-01T00:00:00Z',
        },
      }),
    );
    calls = 0;
    viewer = alice;
    final ledger = phone();
    await spend(ledger);
    final backup = NotebookCloudBackup(store: ledger, client: client);
    await backup.enable();
    await expectLater(
      backup.backUp(),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          'النسخ السحابي يحتاج دفترًا على الجهاز. '
              'احفظ مصروفاتك بخيار «حفظ نسخة على الجهاز».',
        ),
      ),
    );
    expect(calls, 0);
    expect((await backup.state()).error, contains('يحتاج دفترًا'));
  });

  test('moving to a store does not carry expenses', () async {
    final ledger = await both();
    final book = (await of(ledger).books()).single;
    viewer = alice;
    final sent = jsonEncode(await ledger.reserveTransfer(alice));
    for (final trace in ['expense', 'ops', book['id'] as String]) {
      expect(sent, isNot(contains(trace)));
    }
    expect(await ledger.backup(), isNot(contains(book['id'] as String)));
  });

  testWidgets('sharing says the expenses are in the copy', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late LocalLedgerStore ledger;
    await tester.runAsync(() async => ledger = await both());
    await tester.pumpWidget(
      MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: LocalLedgerScreen(store: ledger),
        ),
      ),
    );
    Future<void> settle() async {
      for (var i = 0; i < 12; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 60));
      }
    }

    await settle();
    final screen = tester.state(find.byType(LocalLedgerScreen)) as dynamic;
    final asked = screen.backup() as Future<void>;
    await settle();
    expect(find.text('تضمين «مصروفاتي»'), findsOneWidget);
    await tester.tap(find.text('إلغاء'));
    await settle();
    await asked;
  });

  testWidgets('the first expense without a notebook can be backed up', (
    tester,
  ) async {
    late LocalLedgerStore ledger;
    await tester.runAsync(() async {
      ledger = phone();
      await ledger.database;
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: LocalLedgerScreen(store: ledger),
        ),
      ),
    );
    Future<void> settle() async {
      for (var i = 0; i < 12; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 60));
      }
    }

    await settle();
    final screen = tester.state(find.byType(LocalLedgerScreen)) as dynamic;
    expect(screen.canBackUp, isFalse);
    final saved = spend(ledger);
    await settle();
    await saved;
    await settle();
    expect(screen.canBackUp, isTrue);
  });

  testWidgets('a restored copy asks before replacing the expenses', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late LocalLedgerStore ledger;
    late LocalRestoreResult result;
    await tester.runAsync(() async {
      ledger = await both();
      final copy = await ledger.backupAll();
      await spend(ledger, 7);
      result = await ledger.restoreDetailed(copy.text);
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: LocalLedgerScreen(store: ledger),
        ),
      ),
    );
    Future<void> settle() async {
      for (var i = 0; i < 12; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 60));
      }
    }

    await settle();
    final screen = tester.state(find.byType(LocalLedgerScreen)) as dynamic;
    for (final (choice, count) in [
      ('أبقِ الموجود', 2),
      ('استبدله بما في النسخة', 1),
    ]) {
      final asked = screen.showRestored(result) as Future<void>;
      await settle();
      expect(find.text('مصروفاتك على الجهاز تختلف عن النسخة'), findsOneWidget);
      await tester.tap(find.text(choice));
      await settle();
      await asked;
      final books = await tester.runAsync(() => of(ledger).books());
      expect(ExpenseBook.ops(books!.single), hasLength(count));
      await tester.pump(const Duration(seconds: 6));
    }
  });
}
