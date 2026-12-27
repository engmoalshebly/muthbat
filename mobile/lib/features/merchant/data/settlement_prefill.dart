import 'dart:math' as math;

import '../../../core/finance/currency_info.dart';
import '../../../core/finance/money.dart';
import 'local_statement_totals.dart';
import 'models/ledger_entry_model.dart';

/// What the payment page opens with. Every field stays editable, and nothing
/// is recorded until the merchant saves.
class SettlementPrefill {
  const SettlementPrefill({
    required this.amountText,
    required this.currencyCode,
    required this.description,
    this.paymentMethod = 'cash',
    this.referenceNumber,
    this.noticeId,
  });

  final String amountText;
  final String currencyCode;
  final String description;
  final String paymentMethod;
  final String? referenceNumber;

  /// The customer's payment notice being confirmed. The entry carries it as
  /// its request id, so one notice can only ever become one payment.
  final String? noticeId;

  /// The whole [balance] owed in one currency; null when nothing is owed.
  static SettlementPrefill? all({
    required double balance,
    required String currencyCode,
  }) => _of(balance, currencyCode, 'سداد كامل الرصيد');

  /// One debt, but never more than the [balance] still owed in its currency.
  static SettlementPrefill? debt({
    required LedgerEntryModel entry,
    required double balance,
  }) {
    if (entry.direction != 'debit' ||
        entry.entryType == 'reversal' ||
        entry.isReversed ||
        !LocalStatementTotals.countsInStatement(entry.syncStatus)) {
      return null;
    }
    final about = entry.description.trim();
    final description = about.isEmpty ? 'سداد دين' : 'سداد: $about';
    return _of(
      math.min(entry.amount, balance),
      entry.currencyCode,
      description.length > 500 ? description.substring(0, 500) : description,
    );
  }

  static SettlementPrefill? _of(
    double amount,
    String currencyCode,
    String description,
  ) {
    final code = currencyCode.trim().toUpperCase();
    final text = amountTextFor(amount, code);
    if (text == null) return null;
    return SettlementPrefill(
      amountText: text,
      currencyCode: code,
      description: description,
    );
  }

  /// [amount] in the smallest unit the currency allows, rounded down so it is
  /// never above what is owed; null when that leaves nothing.
  static String? amountTextFor(double amount, String currencyCode) {
    if (!amount.isFinite || amount <= 0) return null;
    // Balances are sums of doubles: 0.1 + 0.2 has more decimals than Money.
    final money = Money.fromText(amount.toStringAsFixed(Money.scale));
    final scale = CurrencyCatalog.forCode(
      currencyCode,
    ).decimalScale.clamp(0, Money.scale);
    final unit = math.pow(10, Money.scale - scale).toInt();
    final minor = money.minorUnits ~/ unit * unit;
    return minor <= 0 ? null : Money.fromMinorUnits(minor).toCompactString();
  }
}
