@Timeout(Duration(minutes: 3))
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:muthbat/features/auth/presentation/controllers/auth_controller.dart';
import 'package:muthbat/features/auth/presentation/screens/workspaces_screen.dart';
import 'package:muthbat/features/expenses/data/expense_book.dart';
import 'package:muthbat/features/expenses/data/expense_store.dart';
import 'package:muthbat/features/expenses/data/expense_table.dart';
import 'package:muthbat/features/expenses/presentation/expenses_card.dart';
import 'package:muthbat/features/expenses/presentation/expenses_screen.dart';
import 'package:muthbat/features/local_ledger/local_ledger_screen.dart';
import 'package:muthbat/features/local_ledger/local_ledger_store.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:uuid/uuid.dart';

const alice = '3f1b1f0e-6a0c-4f52-9a57-8f8f5f3c1a11';

class _Auth extends StateNotifier<AuthState> implements AuthController {
  _Auth() : super(AuthState());
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

void main() {
  late Directory folder;
  late LocalLedgerStore ledger;
  String? viewer;
  var counter = 0;
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    sqfliteFfiInit();
    LocalLedgerStore.debugDatabaseFactory = databaseFactoryFfi;
    await initializeDateFormatting('ar');
  });
  setUp(() async {
    viewer = null;
    folder = await Directory.systemTemp.createTemp('expenses-entry-');
    ledger = LocalLedgerStore(
      factory: databaseFactoryFfi,
      databasePath: '${folder.path}/store-${counter++}.db',
      viewer: () => viewer,
    );
    await ledger.database;
  });
  tearDown(() async {
    await ledger.close();
    await folder.delete(recursive: true);
  });

  Future<void> debt([String name = 'سالم']) => ledger.record(
    description: 'بضاعة',
    customerName: name,
    type: 'debt',
    amount: '100',
  );
  Future<void> spend(int amount, {int? have}) =>
      ExpenseStore(ledger: ledger).edit((book, today) {
        if (have != null) {
          ExpenseBook.setBalance(
            book,
            requestId: const Uuid().v4(),
            minor: have * 10000,
            currency: 'YER',
            today: today,
          );
        }
        ExpenseBook.addExpense(
          book,
          requestId: const Uuid().v4(),
          minor: amount * 10000,
          currency: 'YER',
          category: 'food',
          day: today,
          today: today,
        );
      });

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 60));
    }
  }

  Future<void> open(WidgetTester tester, Widget home) async {
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [authControllerProvider.overrideWith((_) => _Auth())],
        child: MaterialApp(
          home: Directionality(textDirection: TextDirection.rtl, child: home),
        ),
      ),
    );
    await settle(tester);
  }

  Finder inCard(String text) => find.descendant(
    of: find.byType(ExpensesCard),
    matching: find.textContaining(text),
  );

  testWidgets('without any notebook it invites and opens', (tester) async {
    await open(tester, LocalLedgerScreen(store: ledger));
    expect(inCard('سجّل مصروفاتك والتزاماتك الشهرية'), findsOneWidget);
    await tester.ensureVisible(find.byType(ExpensesCard));
    await tester.tap(find.byType(ExpensesCard));
    await settle(tester);
    expect(find.byType(ExpensesScreen), findsOneWidget);
  });

  testWidgets('coming back in a new month shows that month', (tester) async {
    await tester.runAsync(() => spend(30));
    var now = DateTime.now();
    await open(
      tester,
      Scaffold(
        body: ExpensesCard(
          store: ExpenseStore(ledger: ledger, clock: () => now),
        ),
      ),
    );
    expect(inCard('30'), findsOneWidget);
    now = DateTime(now.year, now.month + 1, 3);
    for (final state in const [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await settle(tester);
    expect(inCard('صرفت هذا الشهر'), findsOneWidget);
    expect(inCard('30'), findsNothing);
  });

  testWidgets('a notebook shows spent, then what is left', (tester) async {
    await tester.runAsync(() async {
      await ledger.create('دفتري', 'YER');
      await debt();
      await spend(30);
    });
    await open(tester, LocalLedgerScreen(store: ledger));
    expect(inCard('صرفت هذا الشهر'), findsOneWidget);
    expect(inCard('30'), findsOneWidget);
    // A debt changes nothing here.
    await tester.runAsync(() => debt('خالد'));
    await open(tester, const SizedBox());
    await open(tester, LocalLedgerScreen(store: ledger));
    expect(inCard('30'), findsOneWidget);
    await tester.runAsync(() => spend(5, have: 500));
    await open(tester, const SizedBox());
    await open(tester, LocalLedgerScreen(store: ledger));
    expect(inCard('المتاح للصرف'), findsOneWidget);
    expect(inCard('495'), findsOneWidget);
  });

  testWidgets('the card shows the currency in use', (tester) async {
    await tester.runAsync(
      () => ExpenseStore(ledger: ledger).edit(
        (book, today) => ExpenseBook.addExpense(
          book,
          requestId: const Uuid().v4(),
          minor: 70000,
          currency: 'SAR',
          category: 'food',
          day: today,
          today: today,
        ),
      ),
    );
    await open(tester, LocalLedgerScreen(store: ledger));
    expect(inCard('ر.س'), findsOneWidget);
    expect(inCard('7'), findsOneWidget);
  });

  testWidgets('a moved notebook still has it, for its account only', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await ledger.create('دفتري', 'YER');
      await debt();
      await spend(30);
      viewer = alice;
      await ledger.reserveTransfer(alice);
      await ledger.markTransferCheckpoint(alice, 'verified');
      await ledger.completeTransfer(alice, alice);
    });
    await open(tester, LocalLedgerScreen(store: ledger));
    expect(inCard('30'), findsOneWidget);
    // Signing out hides the number without leaving the page.
    viewer = null;
    expenseBooksChanged.value++;
    await settle(tester);
    expect(inCard('30'), findsNothing);
  });

  testWidgets('a damaged book hides only its number', (tester) async {
    await tester.runAsync(() async {
      await ledger.create('دفتري', 'YER');
      final db = await ledger.database;
      await ensureExpenseTable(db);
      await db.insert('expense_books', {'id': 'broken', 'document': 'x'});
    });
    await open(tester, LocalLedgerScreen(store: ledger));
    expect(inCard('مصروفاتي'), findsOneWidget);
    expect(inCard('هذا الشهر'), findsNothing);
    expect(find.text('دفتري'), findsWidgets);
  });

  testWidgets('it is in the workspaces page', (tester) async {
    await tester.runAsync(() async {
      await databaseFactoryFfi.setDatabasesPath(folder.path);
      await LocalLedgerStore.instance.database;
    });
    addTearDown(LocalLedgerStore.instance.close);
    await open(tester, const WorkspacesScreen());
    expect(find.byType(ExpensesCard), findsOneWidget);
  });

  test('the transfer dialog says where the expenses go', () {
    final device = ExpenseBook.create(currency: 'YER');
    final own = ExpenseBook.create(currency: 'YER', ownerId: alice);
    expect(ExpenseStore.transferNote([], alice), isNull);
    expect(ExpenseStore.transferNote([own], alice), isNull);
    expect(
      ExpenseStore.transferNote([device], alice),
      'مصروفاتك الشخصية لا تنتقل إلى المتجر. ستبقى على هذا الهاتف وتظهر لك '
      'وأنت داخل بحسابك فقط.',
    );
    expect(
      ExpenseStore.transferNote([own, device], alice),
      'مصروفاتك الشخصية لا تنتقل إلى المتجر، وتبقى على هذا الهاتف كما هي.',
    );
  });
}
