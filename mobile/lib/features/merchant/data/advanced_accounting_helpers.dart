import 'package:muthbat/core/finance/currency_info.dart';
import 'package:muthbat/core/finance/money.dart';

/// Standard account presets offered when expanding a store's chart of accounts.
class ChartAccountPreset {
  const ChartAccountPreset({
    required this.code,
    required this.name,
    required this.accountClass,
  });

  final String code;
  final String name;
  final String accountClass;

  static const defaults = <ChartAccountPreset>[
    ChartAccountPreset(
      code: '1010',
      name: 'البنك / الحسابات المصرفية',
      accountClass: 'asset',
    ),
    ChartAccountPreset(
      code: '2100',
      name: 'الموردون / الذمم الدائنة',
      accountClass: 'liability',
    ),
    ChartAccountPreset(
      code: '3000',
      name: 'رأس المال',
      accountClass: 'equity',
    ),
    ChartAccountPreset(
      code: '5200',
      name: 'مصروفات تشغيلية',
      accountClass: 'expense',
    ),
    ChartAccountPreset(
      code: '5300',
      name: 'الإيجار والرواتب',
      accountClass: 'expense',
    ),
  ];
}

/// Arabic label for `account_class`.
String accountClassLabel(String? accountClass) => switch (accountClass) {
  'asset' => 'أصل',
  'liability' => 'التزام',
  'equity' => 'حقوق ملكية',
  'revenue' => 'إيراد',
  'expense' => 'مصروف',
  _ => accountClass ?? '',
};

/// Localized display name for a chart account.
///
/// Built-in English seed names receive clear Arabic titles; custom Arabic
/// names created by the merchant are returned directly without duplication.
String localizedAccountingAccountName(String? code, String fallback) {
  final trimmed = fallback.trim();
  final hasArabic = RegExp(r'[\u0600-\u06FF]').hasMatch(trimmed);
  if (hasArabic) return trimmed;
  return switch (code) {
    '1000' => 'النقدية بالصندوق',
    '1010' => 'البنك / الحسابات المصرفية',
    '1100' => 'ذمم العملاء المدينة',
    '3100' => 'رصيد افتتاحي / حقوق الملكية',
    '4000' => 'إيرادات المبيعات',
    '5100' => 'الخصومات المسموح بها',
    _ => trimmed.isEmpty ? (code ?? '') : trimmed,
  };
}

Money parseServerMoney(dynamic raw) {
  if (raw == null) return const Money.fromMinorUnits(0);
  if (raw is Money) return raw;
  if (raw is int) return Money.fromMinorUnits(raw * Money.factor);
  if (raw is num) return Money.tryParse(raw.toString()) ?? const Money.fromMinorUnits(0);
  return Money.tryParse(raw.toString()) ?? const Money.fromMinorUnits(0);
}

/// Parsed trial-balance row that preserves signed/contra balances instead of
/// clamping abnormal balances to zero.
class TrialBalanceRowView {
  const TrialBalanceRowView({
    required this.accountId,
    required this.accountCode,
    required this.accountName,
    required this.accountClass,
    required this.normalBalance,
    required this.currencyCode,
    required this.totalDebits,
    required this.totalCredits,
    required this.signedBalance,
  });

  factory TrialBalanceRowView.fromMap(Map<String, dynamic> row) {
    final debits = parseServerMoney(row['total_debits']);
    final credits = parseServerMoney(row['total_credits']);
    final signed = row.containsKey('signed_balance') && row['signed_balance'] != null
        ? parseServerMoney(row['signed_balance'])
        : Money.fromMinorUnits(debits.minorUnits - credits.minorUnits);
    return TrialBalanceRowView(
      accountId: row['account_id']?.toString() ?? '',
      accountCode: row['account_code']?.toString() ?? '',
      accountName: row['account_name']?.toString() ?? '',
      accountClass: row['account_class']?.toString() ?? '',
      normalBalance: row['normal_balance']?.toString() ?? 'debit',
      currencyCode: row['currency_code']?.toString() ?? '',
      totalDebits: debits,
      totalCredits: credits,
      signedBalance: signed,
    );
  }

  final String accountId;
  final String accountCode;
  final String accountName;
  final String accountClass;
  final String normalBalance;
  final String currencyCode;
  final Money totalDebits;
  final Money totalCredits;

  /// `totalDebits - totalCredits`. Positive means net debit; negative means net credit.
  final Money signedBalance;

  /// Net debit balance (>= 0).
  Money get debitBalance => signedBalance.minorUnits > 0
      ? signedBalance
      : const Money.fromMinorUnits(0);

  /// Net credit balance (>= 0).
  Money get creditBalance => signedBalance.minorUnits < 0
      ? Money.fromMinorUnits(-signedBalance.minorUnits)
      : const Money.fromMinorUnits(0);

  /// True when the account has a non-zero balance opposite to its normal side.
  bool get isAbnormal =>
      (normalBalance == 'debit' && signedBalance.minorUnits < 0) ||
      (normalBalance == 'credit' && signedBalance.minorUnits > 0);

  /// Display magnitude (>= 0).
  Money get absoluteBalance => Money.fromMinorUnits(signedBalance.minorUnits.abs());

  /// Arabic side label for the current balance (`مدين` / `دائن` / `متعادل`).
  String get balanceSideLabel {
    if (signedBalance.minorUnits > 0) return 'مدين';
    if (signedBalance.minorUnits < 0) return 'دائن';
    return 'متعادل';
  }
}

/// Exact fixed-point totals for a single-currency trial balance.
class TrialBalanceSummary {
  const TrialBalanceSummary({
    required this.rows,
    required this.totalDebits,
    required this.totalCredits,
    required this.totalDebitBalances,
    required this.totalCreditBalances,
  });

  factory TrialBalanceSummary.fromMaps(Iterable<Map<String, dynamic>> rawRows) {
    final parsed = rawRows.map(TrialBalanceRowView.fromMap).toList();
    var debits = 0;
    var credits = 0;
    var debitBal = 0;
    var creditBal = 0;
    for (final row in parsed) {
      debits += row.totalDebits.minorUnits;
      credits += row.totalCredits.minorUnits;
      debitBal += row.debitBalance.minorUnits;
      creditBal += row.creditBalance.minorUnits;
    }
    return TrialBalanceSummary(
      rows: parsed,
      totalDebits: Money.fromMinorUnits(debits),
      totalCredits: Money.fromMinorUnits(credits),
      totalDebitBalances: Money.fromMinorUnits(debitBal),
      totalCreditBalances: Money.fromMinorUnits(creditBal),
    );
  }

  final List<TrialBalanceRowView> rows;
  final Money totalDebits;
  final Money totalCredits;
  final Money totalDebitBalances;
  final Money totalCreditBalances;

  bool get isBalanced =>
      totalDebits.minorUnits == totalCredits.minorUnits &&
      totalDebitBalances.minorUnits == totalCreditBalances.minorUnits;

  Money get difference =>
      Money.fromMinorUnits((totalDebits.minorUnits - totalCredits.minorUnits).abs());
}

/// Formatted reconciliation diagnosis covering all four backend sources.
class ReconciliationStatus {
  const ReconciliationStatus({
    required this.currencyCode,
    required this.ledgerBalance,
    required this.customerBalance,
    required this.journalArBalance,
    required this.trialBalance,
    required this.isReconciled,
  });

  factory ReconciliationStatus.fromMap(Map<String, dynamic> map) {
    final ledger = parseServerMoney(map['ledger_balance']);
    final customer = parseServerMoney(map['customer_balance']);
    final journalAr = parseServerMoney(map['journal_ar_balance']);
    final trial = parseServerMoney(map['trial_balance']);
    final serverFlag = map['is_reconciled'];
    final reconciled = serverFlag is bool
        ? serverFlag
        : (ledger.minorUnits == customer.minorUnits &&
            ledger.minorUnits == journalAr.minorUnits &&
            ledger.minorUnits == trial.minorUnits);
    return ReconciliationStatus(
      currencyCode: map['currency_code']?.toString() ?? '',
      ledgerBalance: ledger,
      customerBalance: customer,
      journalArBalance: journalAr,
      trialBalance: trial,
      isReconciled: reconciled,
    );
  }

  final String currencyCode;
  final Money ledgerBalance;
  final Money customerBalance;
  final Money journalArBalance;
  final Money trialBalance;
  final bool isReconciled;

  String message() {
    final curr = currencyCode.isEmpty ? '' : ' ($currencyCode)';
    if (isReconciled) {
      return 'المطابقة المحاسبية$curr: الدفتر العام وميزان المراجعة متطابقان تمامًا مع أرصدة العملاء.';
    }
    String fmt(Money m) => formatAmountNumber(m.toDouble(), currencyCode);
    final parts = <String>[
      'العمليات ${fmt(ledgerBalance)}',
      'أرصدة العملاء ${fmt(customerBalance)}',
      'يومية الذمم ${fmt(journalArBalance)}',
      'ميزان المراجعة ${fmt(trialBalance)}',
    ];
    return 'فرق مطابقة$curr — ${parts.join(' • ')}';
  }
}

/// Input model for validating a manual journal draft with exact `Money` math.
class ManualJournalLineInput {
  const ManualJournalLineInput({
    required this.accountId,
    required this.isDebit,
    required this.amountText,
    required this.note,
  });

  final String? accountId;
  final bool isDebit;
  final String amountText;
  final String note;
}

class ManualJournalValidationResult {
  const ManualJournalValidationResult({
    required this.totalDebit,
    required this.totalCredit,
    required this.payloadLines,
    this.errorMessage,
  });

  final Money totalDebit;
  final Money totalCredit;
  final List<Map<String, dynamic>> payloadLines;
  final String? errorMessage;

  bool get isValid => errorMessage == null;
  bool get isBalanced =>
      totalDebit.minorUnits > 0 &&
      totalDebit.minorUnits == totalCredit.minorUnits;
}

/// Validates and totals manual journal lines using fixed-point [Money]
/// respecting the currency's [decimalScale].
ManualJournalValidationResult validateManualJournalLines({
  required List<ManualJournalLineInput> lines,
  required String currencyCode,
}) {
  final scale = CurrencyCatalog.forCode(currencyCode).decimalScale.clamp(0, 4);
  if (lines.length < 2) {
    return const ManualJournalValidationResult(
      totalDebit: Money.fromMinorUnits(0),
      totalCredit: Money.fromMinorUnits(0),
      payloadLines: [],
      errorMessage: 'يتطلب القيد اليدوي سطرين على الأقل.',
    );
  }

  var debitMinor = 0;
  var creditMinor = 0;
  final payload = <Map<String, dynamic>>[];

  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (line.accountId == null || line.accountId!.isEmpty) {
      return ManualJournalValidationResult(
        totalDebit: Money.fromMinorUnits(debitMinor),
        totalCredit: Money.fromMinorUnits(creditMinor),
        payloadLines: const [],
        errorMessage: 'اختر الحساب في السطر ${i + 1}.',
      );
    }

    final raw = line.amountText.trim();
    if (raw.isEmpty) {
      return ManualJournalValidationResult(
        totalDebit: Money.fromMinorUnits(debitMinor),
        totalCredit: Money.fromMinorUnits(creditMinor),
        payloadLines: const [],
        errorMessage: 'أدخل مبلغًا أكبر من صفر في السطر ${i + 1}.',
      );
    }

    Money amount;
    try {
      amount = Money.fromCurrencyText(raw, decimalScale: scale);
    } on FormatException {
      return ManualJournalValidationResult(
        totalDebit: Money.fromMinorUnits(debitMinor),
        totalCredit: Money.fromMinorUnits(creditMinor),
        payloadLines: const [],
        errorMessage: scale == 0
            ? 'المبلغ في السطر ${i + 1} غير صالح (العملة $currencyCode لا تقبل كسورًا عشرية).'
            : 'المبلغ في السطر ${i + 1} غير صالح (العملة $currencyCode تقبل حتى $scale خانات عشرية).',
      );
    }

    if (amount.minorUnits <= 0) {
      return ManualJournalValidationResult(
        totalDebit: Money.fromMinorUnits(debitMinor),
        totalCredit: Money.fromMinorUnits(creditMinor),
        payloadLines: const [],
        errorMessage: 'أدخل مبلغًا أكبر من صفر في السطر ${i + 1}.',
      );
    }

    if (line.isDebit) {
      debitMinor += amount.minorUnits;
    } else {
      creditMinor += amount.minorUnits;
    }

    final note = line.note.trim();
    payload.add({
      'account_id': line.accountId,
      'debit_amount': line.isDebit ? amount.toCompactString() : 0,
      'credit_amount': line.isDebit ? 0 : amount.toCompactString(),
      if (note.isNotEmpty) 'description': note,
    });
  }

  final totalDebit = Money.fromMinorUnits(debitMinor);
  final totalCredit = Money.fromMinorUnits(creditMinor);
  if (debitMinor != creditMinor) {
    return ManualJournalValidationResult(
      totalDebit: totalDebit,
      totalCredit: totalCredit,
      payloadLines: const [],
      errorMessage:
          'القيد غير متوازن: يجب أن يساوي إجمالي المدين إجمالي الدائن.',
    );
  }

  return ManualJournalValidationResult(
    totalDebit: totalDebit,
    totalCredit: totalCredit,
    payloadLines: payload,
  );
}

/// Computes live fixed-point totals for the manual journal summary bar without
/// throwing on partially-typed amounts.
({Money debit, Money credit, bool balanced}) computeLiveManualTotals(
  Iterable<ManualJournalLineInput> lines,
) {
  var debitMinor = 0;
  var creditMinor = 0;
  for (final line in lines) {
    final parsed = Money.tryParse(line.amountText);
    if (parsed == null || parsed.minorUnits <= 0) continue;
    if (line.isDebit) {
      debitMinor += parsed.minorUnits;
    } else {
      creditMinor += parsed.minorUnits;
    }
  }
  return (
    debit: Money.fromMinorUnits(debitMinor),
    credit: Money.fromMinorUnits(creditMinor),
    balanced: debitMinor > 0 && debitMinor == creditMinor,
  );
}

/// Returns true if [date] falls inside any closed accounting period.
bool isDateInClosedPeriod(
  DateTime date,
  Iterable<Map<String, dynamic>> periods,
) {
  final day = DateTime(date.year, date.month, date.day);
  for (final p in periods) {
    if (p['status'] != 'closed') continue;
    final start = DateTime.tryParse(p['period_start']?.toString() ?? '');
    final end = DateTime.tryParse(p['period_end']?.toString() ?? '');
    if (start == null || end == null) continue;
    final s = DateTime(start.year, start.month, start.day);
    final e = DateTime(end.year, end.month, end.day);
    if (!day.isBefore(s) && !day.isAfter(e)) {
      return true;
    }
  }
  return false;
}
