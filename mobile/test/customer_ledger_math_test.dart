import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/features/customer/data/customer_ledger_math.dart';

void main() {
  Map<String, dynamic> row(String id, num amount, {bool credit = false}) => {
    'id': id,
    'amount': amount,
    'direction': credit ? 'credit' : 'debit',
  };
  // Newest first: a debt of 300, a payment of 150, then a debt of 500.
  final rows = [row('c', 500), row('b', 150, credit: true), row('a', 300)];

  test('each entry shows the balance right after it', () {
    expect(balancesAfter(rows, 650), {'c': 650.0, 'b': 150.0, 'a': 300.0});
  });

  test('totals are given only when they add up to the balance', () {
    final totals = ledgerTotals(rows, 650);
    expect(totals?.debits, 800);
    expect(totals?.credits, 150);
    // An older page is missing: no totals rather than wrong ones.
    expect(ledgerTotals(rows.take(2).toList(), 650), isNull);
  });

  test('fractions do not drift', () {
    final many = [for (var i = 0; i < 300; i++) row('e$i', 0.1)];
    expect(ledgerTotals(many, 30), isNotNull);
  });
}
