import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/features/merchant/data/models/ledger_entry_item_model.dart';

/// Expected values are what Postgres returns for
/// `round(quantity::numeric(14,3) * unit_price::numeric(20,4), scale)`,
/// which is how the server checks that items add up to the entry amount.
void main() {
  group('computeLineTotal matches Postgres numeric rounding', () {
    test('binary floating-point halves round up like numeric', () {
      // 1.5 * 0.67 is 1.00499999... as a double but exactly 1.005 in numeric.
      expect(LedgerEntryItemModel.computeLineTotal(1.5, 0.67, decimalScale: 2), 1.01);
      expect(LedgerEntryItemModel.computeLineTotal(0.5, 2.01, decimalScale: 2), 1.01);
      expect(LedgerEntryItemModel.computeLineTotal(0.75, 1.34, decimalScale: 2), 1.01);
    });

    test('uses the 4-decimal price that is actually sent', () {
      final item = LedgerEntryItemModel(
        lineNo: 1,
        itemName: 'صنف',
        quantity: 3,
        unitPrice: 2.333,
        lineTotal: LedgerEntryItemModel.computeLineTotal(3, 2.333, decimalScale: 2),
      );
      expect(item.lineTotal, 7.00); // round(6.999, 2)
      expect(item.toRpcJson(decimalScale: 2)['unit_price'], '2.333');
    });

    test('extra input digits are dropped the same way on both sides', () {
      // Quantity is sent with 3 decimals, price with 4.
      final item = LedgerEntryItemModel(
        lineNo: 1,
        itemName: 'صنف',
        quantity: 1.23456,
        unitPrice: 10.123456,
        lineTotal: 0,
      );
      final json = item.toRpcJson(decimalScale: 2);
      expect(json['quantity'], '1.235');
      expect(json['unit_price'], '10.1235');
      // 1.235 * 10.1235 = 12.5025225 -> 12.50
      expect(
        LedgerEntryItemModel.computeLineTotal(1.23456, 10.123456, decimalScale: 2),
        12.50,
      );
    });

    test('currency scales 0, 2 and 3', () {
      expect(LedgerEntryItemModel.computeLineTotal(1.5, 333.33, decimalScale: 2), 500.00);
      expect(LedgerEntryItemModel.computeLineTotal(1.5, 1001, decimalScale: 0), 1502); // 1501.5
      expect(LedgerEntryItemModel.computeLineTotal(0.5, 0.0015, decimalScale: 3), 0.001); // 0.00075
      expect(LedgerEntryItemModel.computeLineTotal(2, 15000, decimalScale: 2), 30000);
    });

    test('large values do not overflow', () {
      expect(
        LedgerEntryItemModel.computeLineTotal(99999999.999, 99999.9999, decimalScale: 2),
        9999999989900.00,
      );
    });
  });

  test('sums are exact in currency units', () {
    final lines = List.filled(10, (1.0, 0.1));
    // Ten lines of 0.10 must total exactly 1.00, not 0.9999999.
    expect(LedgerEntryItemModel.sumQuantityPrices(lines, decimalScale: 2), 1.0);
    expect(
      LedgerEntryItemModel.sumQuantityPrices(
        [(1.5, 0.67), (0.5, 2.01), (0.75, 1.34)],
        decimalScale: 2,
      ),
      3.03,
    );
  });
}
