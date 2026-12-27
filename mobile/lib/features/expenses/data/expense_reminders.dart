import 'expense_book.dart';

/// One notice shown by the phone itself, without a connection. It names the
/// bill and never its amount: a lock screen is read by anyone.
class ExpenseReminder {
  const ExpenseReminder(this.at, this.title, this.body);

  /// Local time.
  final DateTime at;
  final String title, body;
}

const _hour = 9;
const maxExpenseReminders = 100;

/// What to remind about after [now], the nearest first: bills the day before
/// and on their day, grouped by day, and regular income on its day. Expects
/// books as `ExpenseStore.books` returns them, with the coming bills in.
List<ExpenseReminder> expenseReminders(List<BookMap> books, DateTime now) {
  final bills = <DateTime, List<String>>{};
  final notices = <ExpenseReminder>[];
  for (final book in books) {
    for (final due in ExpenseBook.dues(book)) {
      if (!ExpenseBook.isOpen(book, due)) continue;
      final day = parseDay(due['due_on'] as String);
      final name = due['name'] as String;
      if (due['kind'] == 'income') {
        notices.add(
          ExpenseReminder(
            DateTime(day.year, day.month, day.day, _hour),
            'هل استلمت $name؟',
            'سجّله ليُضاف إلى ما معك.',
          ),
        );
      } else {
        bills.putIfAbsent(day, () => []).add(name);
      }
    }
  }
  bills.forEach((day, names) {
    final text = names.join('، ');
    notices
      ..add(
        ExpenseReminder(
          DateTime(day.year, day.month, day.day - 1, _hour),
          'التزام غدًا',
          text,
        ),
      )
      ..add(
        ExpenseReminder(
          DateTime(day.year, day.month, day.day, _hour),
          'التزام اليوم',
          text,
        ),
      );
  });
  final last = now.add(const Duration(days: ExpenseBook.daysAhead));
  notices
    ..removeWhere((n) => !n.at.isAfter(now) || n.at.isAfter(last))
    ..sort((a, b) => a.at.compareTo(b.at));
  return notices.take(maxExpenseReminders).toList();
}
