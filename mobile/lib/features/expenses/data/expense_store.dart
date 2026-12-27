import 'package:flutter/foundation.dart';
import 'package:sqflite_sqlcipher/sqflite.dart';

import '../../local_ledger/local_ledger_store.dart';
import 'expense_book.dart';
import 'expense_table.dart';

/// The expense books the person using the phone may see. Kept inside the
/// encrypted notebook file and never sent to a store.
class ExpenseStore {
  ExpenseStore({LocalLedgerStore? ledger, DateTime Function()? clock})
    : _ledger = ledger,
      _clock = clock ?? DateTime.now;

  static final instance = ExpenseStore();

  static ValueNotifier<int> get changes => expenseBooksChanged;

  final LocalLedgerStore? _ledger;
  final DateTime Function() _clock;

  LocalLedgerStore get ledger => _ledger ?? LocalLedgerStore.instance;

  DateTime get today => dayOf(_clock());

  /// The signed-in person's own book first, then the latest changed. Throws
  /// a [FormatException] when the only one there is cannot be read.
  Future<List<BookMap>> books() async => _visible(await ledger.database);

  Future<List<BookMap>> _visible(DatabaseExecutor db) async {
    final all = await ledger.readableExpenseBooks(db);
    if (all.books.isEmpty && all.damaged) {
      throw const FormatException('تعذر فتح مصروفاتك.');
    }
    for (final book in all.books) {
      ExpenseBook.fillDues(book, today);
    }
    return all.books;
  }

  /// The currency to start on before anything is recorded.
  Future<String> firstCurrency() async =>
      (await ledger.openNotebook(await ledger.database))?['currency']
          as String? ??
      'YER';

  /// Changes one book, or the first one when [bookId] is not given, and
  /// saves it only if [action] succeeds. The first change creates the book.
  Future<T> edit<T>(
    T Function(BookMap book, DateTime today) action, {
    String? bookId,
  }) async {
    final db = await ledger.database;
    final result = await db.transaction((txn) async {
      final books = await _visible(txn);
      final BookMap book;
      if (bookId != null) {
        book = _find(books, bookId);
      } else if (books.isNotEmpty) {
        book = books.first;
      } else {
        final open = await ledger.openNotebook(txn);
        book = ExpenseBook.create(
          currency: open?['currency'] as String? ?? 'YER',
          // Beside a local notebook it stays the device's, and follows the
          // notebook once a transfer completes. Without one it is private
          // to whoever is signed in, so the next person does not see it.
          ownerId: switch (open?['transfer_state']) {
            null => ledger.signedInId,
            'complete' => open!['owner_id'] as String?,
            _ => null,
          },
          now: _clock(),
        );
      }
      final value = action(book, today);
      book['updated_at'] = _clock().toUtc().toIso8601String();
      await writeExpenseBook(txn, book);
      return value;
    });
    changes.value++;
    return result;
  }

  Future<void> delete(String bookId) async {
    final db = await ledger.database;
    await db.transaction((txn) async {
      _find(await _visible(txn), bookId);
      await removeExpenseBook(txn, bookId);
    });
    changes.value++;
  }

  /// What moving the open notebook to [userId] does to the person's own
  /// expenses; null when this device has none of its own.
  static String? transferNote(List<BookMap> books, String userId) {
    if (!books.any((book) => book['owner_id'] == null)) return null;
    return books.any((book) => book['owner_id'] == userId)
        ? 'مصروفاتك الشخصية لا تنتقل إلى المتجر، وتبقى على هذا الهاتف كما هي.'
        : 'مصروفاتك الشخصية لا تنتقل إلى المتجر. ستبقى على هذا الهاتف وتظهر '
              'لك وأنت داخل بحسابك فقط.';
  }

  static BookMap _find(List<BookMap> books, String id) => books.firstWhere(
    (book) => book['id'] == id,
    orElse: () => throw StateError('السجل غير موجود. أعد فتح مصروفاتي.'),
  );
}
