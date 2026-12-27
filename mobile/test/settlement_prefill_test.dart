import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/features/merchant/data/models/ledger_entry_model.dart';
import 'package:muthbat/features/merchant/data/settlement_prefill.dart';

LedgerEntryModel _entry(
  double amount, {
  String type = 'debt',
  String direction = 'debit',
  bool reversed = false,
  String sync = 'synced',
  String currency = 'YER',
}) => LedgerEntryModel(
  id: 'e',
  businessId: 'b',
  businessCustomerId: 'c',
  entryType: type,
  direction: direction,
  amount: amount,
  currencyCode: currency,
  description: 'سكر ودقيق',
  occurredAt: '2026-12-01T00:00:00Z',
  clientRequestId: 'r',
  isReversed: reversed,
  syncStatus: sync,
);

void main() {
  test('settling all takes the whole balance in its own currency', () {
    final all = SettlementPrefill.all(balance: 1250.5, currencyCode: 'sar')!;
    expect(all.amountText, '1250.5');
    expect(all.currencyCode, 'SAR');
    expect(all.description, 'سداد كامل الرصيد');
    expect(all.noticeId, isNull);
  });

  test('nothing owed means nothing to settle', () {
    expect(SettlementPrefill.all(balance: 0, currencyCode: 'YER'), isNull);
    expect(SettlementPrefill.all(balance: -20, currencyCode: 'YER'), isNull);
    expect(SettlementPrefill.all(balance: 0.004, currencyCode: 'YER'), isNull);
  });

  test('a sum of doubles still gives an amount the form accepts', () {
    expect(
      SettlementPrefill.all(
        balance: 0.1 + 0.2,
        currencyCode: 'SAR',
      )!.amountText,
      '0.3',
    );
    // Rounded down, never above what is owed.
    expect(
      SettlementPrefill.all(balance: 10.019, currencyCode: 'SAR')!.amountText,
      '10.01',
    );
    expect(
      SettlementPrefill.all(balance: 100.9, currencyCode: 'JPY')!.amountText,
      '100',
    );
  });

  test('a debt is settled up to what is still owed', () {
    expect(
      SettlementPrefill.debt(entry: _entry(300), balance: 1000)!.amountText,
      '300',
    );
    expect(
      SettlementPrefill.debt(entry: _entry(300), balance: 120)!.amountText,
      '120',
    );
    expect(
      SettlementPrefill.debt(entry: _entry(300), balance: 120)!.description,
      'سداد: سكر ودقيق',
    );
    expect(SettlementPrefill.debt(entry: _entry(300), balance: 0), isNull);
  });

  test('payments, cancelled and refused entries cannot be settled', () {
    for (final entry in [
      _entry(300, type: 'payment', direction: 'credit'),
      _entry(300, type: 'reversal'),
      _entry(300, reversed: true),
      _entry(300, sync: 'dead_letter'),
    ]) {
      expect(SettlementPrefill.debt(entry: entry, balance: 1000), isNull);
    }
    expect(
      SettlementPrefill.debt(
        entry: _entry(300, type: 'opening_balance'),
        balance: 1000,
      ),
      isNotNull,
    );
  });
}
