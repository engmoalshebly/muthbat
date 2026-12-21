import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/features/merchant/data/advanced_accounting_helpers.dart';

void main() {
  group('TrialBalanceSummary & TrialBalanceRowView', () {
    test('preserves abnormal/contra balances instead of clamping to zero', () {
      final summary = TrialBalanceSummary.fromMaps([
        {
          'account_id': 'a-ar',
          'account_code': '1100',
          'account_name': 'Accounts receivable',
          'account_class': 'asset',
          'normal_balance': 'debit',
          'currency_code': 'SAR',
          'total_debits': '100.0000',
          'total_credits': '350.0000',
          'signed_balance': '-250.0000',
          'normal_balance_amount': '0.0000',
        },
        {
          'account_id': 'a-cash',
          'account_code': '1000',
          'account_name': 'Cash on hand',
          'account_class': 'asset',
          'normal_balance': 'debit',
          'currency_code': 'SAR',
          'total_debits': '350.0000',
          'total_credits': '0.0000',
          'signed_balance': '350.0000',
          'normal_balance_amount': '350.0000',
        },
        {
          'account_id': 'a-rev',
          'account_code': '4000',
          'account_name': 'Sales revenue',
          'account_class': 'revenue',
          'normal_balance': 'credit',
          'currency_code': 'SAR',
          'total_debits': '0.0000',
          'total_credits': '100.0000',
          'signed_balance': '-100.0000',
          'normal_balance_amount': '100.0000',
        },
      ]);

      final ar = summary.rows.first;
      expect(ar.isAbnormal, isTrue);
      expect(ar.creditBalance.toCompactString(), '250');
      expect(ar.debitBalance.minorUnits, 0);
      expect(ar.balanceSideLabel, 'دائن');

      expect(summary.isBalanced, isTrue);
      expect(summary.totalDebits.toCompactString(), '450');
      expect(summary.totalCredits.toCompactString(), '450');
      expect(summary.totalDebitBalances.toCompactString(), '350');
      expect(summary.totalCreditBalances.toCompactString(), '350');
    });

    test('detects imbalanced trial balance accurately', () {
      final summary = TrialBalanceSummary.fromMaps([
        {
          'account_id': 'a1',
          'account_code': '1000',
          'account_name': 'Cash',
          'account_class': 'asset',
          'normal_balance': 'debit',
          'currency_code': 'USD',
          'total_debits': '100.5000',
          'total_credits': '0.0000',
          'signed_balance': '100.5000',
        },
        {
          'account_id': 'a2',
          'account_code': '4000',
          'account_name': 'Sales',
          'account_class': 'revenue',
          'normal_balance': 'credit',
          'currency_code': 'USD',
          'total_debits': '0.0000',
          'total_credits': '100.0000',
          'signed_balance': '-100.0000',
        },
      ]);

      expect(summary.isBalanced, isFalse);
      expect(summary.difference.toCompactString(), '0.5');
    });
  });

  group('ReconciliationStatus', () {
    test('reports all four sources when customer projection drifts', () {
      final status = ReconciliationStatus.fromMap({
        'currency_code': 'KWD',
        'ledger_balance': '10.1250',
        'customer_balance': '10.0000',
        'journal_ar_balance': '10.1250',
        'trial_balance': '10.1250',
        'is_reconciled': false,
      });

      expect(status.isReconciled, isFalse);
      final msg = status.message();
      expect(msg, contains('10.125'));
      expect(msg, contains('10'));
      expect(msg, contains('أرصدة العملاء'));
      expect(msg, contains('ميزان المراجعة'));
    });
  });

  group('validateManualJournalLines', () {
    test('handles 0.1 + 0.2 == 0.3 without floating-point error', () {
      final result = validateManualJournalLines(
        currencyCode: 'USD',
        lines: const [
          ManualJournalLineInput(
            accountId: 'acc-1',
            isDebit: true,
            amountText: '0.1',
            note: 'سطر أول',
          ),
          ManualJournalLineInput(
            accountId: 'acc-2',
            isDebit: true,
            amountText: '0.2',
            note: '',
          ),
          ManualJournalLineInput(
            accountId: 'acc-3',
            isDebit: false,
            amountText: '0.3',
            note: 'طرف دائن',
          ),
        ],
      );

      expect(result.isValid, isTrue);
      expect(result.isBalanced, isTrue);
      expect(result.totalDebit.toCompactString(), '0.3');
      expect(result.totalCredit.toCompactString(), '0.3');
      expect(result.payloadLines[0]['description'], 'سطر أول');
      expect(result.payloadLines[1].containsKey('description'), isFalse);
    });

    test('enforces currency decimal scale', () {
      final usdTooMany = validateManualJournalLines(
        currencyCode: 'USD',
        lines: const [
          ManualJournalLineInput(
            accountId: 'a1',
            isDebit: true,
            amountText: '1.234',
            note: '',
          ),
          ManualJournalLineInput(
            accountId: 'a2',
            isDebit: false,
            amountText: '1.234',
            note: '',
          ),
        ],
      );
      expect(usdTooMany.isValid, isFalse);

      final kwdThreeDecimals = validateManualJournalLines(
        currencyCode: 'KWD',
        lines: const [
          ManualJournalLineInput(
            accountId: 'a1',
            isDebit: true,
            amountText: '1.234',
            note: '',
          ),
          ManualJournalLineInput(
            accountId: 'a2',
            isDebit: false,
            amountText: '1.234',
            note: '',
          ),
        ],
      );
      expect(kwdThreeDecimals.isValid, isTrue);
    });
  });

  group('isDateInClosedPeriod', () {
    final periods = [
      {
        'period_start': '2026-01-01',
        'period_end': '2026-01-31',
        'status': 'closed',
      },
      {
        'period_start': '2026-02-01',
        'period_end': '2026-02-28',
        'status': 'open',
      },
    ];

    test('returns true on inclusive closed bounds and false outside', () {
      expect(isDateInClosedPeriod(DateTime(2026, 1, 1), periods), isTrue);
      expect(isDateInClosedPeriod(DateTime(2026, 1, 15), periods), isTrue);
      expect(isDateInClosedPeriod(DateTime(2026, 1, 31), periods), isTrue);
      expect(isDateInClosedPeriod(DateTime(2026, 2, 10), periods), isFalse);
      expect(isDateInClosedPeriod(DateTime(2025, 12, 31), periods), isFalse);
    });
  });

  group('localizedAccountingAccountName', () {
    test('returns Arabic custom names directly and maps English seeds', () {
      expect(
        localizedAccountingAccountName('1000', 'Cash on hand'),
        'النقدية بالصندوق',
      );
      expect(
        localizedAccountingAccountName('5200', 'مصروفات الكهرباء'),
        'مصروفات الكهرباء',
      );
    });
  });
}
