import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:sqflite_sqlcipher/sqflite.dart';

import 'expense_book.dart';

/// Fires after any expense book on this device changed, moved to an account
/// or came back from a backup.
final expenseBooksChanged = ValueNotifier<int>(0);

// Created on first use, like backup_state, so existing notebook files never
// need a migration that could touch the debts in them.
Future<void> ensureExpenseTable(DatabaseExecutor db) => db.execute(
  'CREATE TABLE IF NOT EXISTS expense_books ('
  'id TEXT PRIMARY KEY, document TEXT NOT NULL)',
);

/// Every book in the file, whoever it belongs to, and whether one of them
/// could not be read. A damaged book must never stop the debts.
Future<({List<BookMap> books, bool damaged})> readExpenseBooks(
  DatabaseExecutor db,
) async {
  await ensureExpenseTable(db);
  final books = <BookMap>[];
  var damaged = false;
  for (final row in await db.query('expense_books', orderBy: 'id')) {
    try {
      final book = jsonDecode(row['document'] as String) as BookMap;
      ExpenseBook.validate(book);
      books.add(book);
    } catch (_) {
      damaged = true;
    }
  }
  return (books: books, damaged: damaged);
}

Future<void> writeExpenseBook(DatabaseExecutor db, BookMap book) async {
  ExpenseBook.validate(book);
  await ensureExpenseTable(db);
  await db.insert('expense_books', {
    'id': book['id'],
    'document': jsonEncode(book),
  }, conflictAlgorithm: ConflictAlgorithm.replace);
}

Future<void> removeExpenseBook(DatabaseExecutor db, String id) =>
    db.delete('expense_books', where: 'id=?', whereArgs: [id]);
