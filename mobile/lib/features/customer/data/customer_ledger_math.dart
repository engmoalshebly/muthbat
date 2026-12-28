/// Figures a customer's statement shows beside its entries. Every entry
/// counts, a reversed one and its correction included, as in the PDF
/// statement, so the figures always add up to the balance.
library;

/// What an entry adds to what the customer owes: a debit raises it.
double signedAmount(Map<String, dynamic> row) {
  final amount = (row['amount'] as num?)?.toDouble() ?? 0;
  return row['direction'] == 'credit' ? -amount : amount;
}

bool _same(double a, double b) => (a - b).abs() < 0.0005;

/// Totals of a complete statement, or null when [rows] do not add up to
/// [balance] (part of the statement is missing, so any total would mislead).
({double debits, double credits})? ledgerTotals(
  List<Map<String, dynamic>> rows,
  double balance,
) {
  var debits = 0.0, credits = 0.0;
  for (final row in rows) {
    final value = signedAmount(row);
    if (value >= 0) {
      debits += value;
    } else {
      credits -= value;
    }
  }
  return _same(debits - credits, balance)
      ? (debits: debits, credits: credits)
      : null;
}

/// The balance right after each entry, by entry id. [rows] are newest first
/// and end at [balance]; older pages may be missing, the result still holds.
Map<String, double> balancesAfter(
  List<Map<String, dynamic>> rows,
  double balance,
) {
  final result = <String, double>{};
  var running = balance;
  for (final row in rows) {
    result['${row['id']}'] = running;
    running -= signedAmount(row);
  }
  return result;
}
