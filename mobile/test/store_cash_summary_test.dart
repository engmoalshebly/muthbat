import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/core/finance/money.dart';
import 'package:muthbat/features/store_cash/data/store_cash_entry.dart';
import 'package:muthbat/features/store_cash/data/store_cash_summary.dart';

var _next = 0;

/// An entry of [amount] whole units.
StoreCashEntry entry(
  int amount, {
  DateTime? date,
  CashEntryKind kind = CashEntryKind.expense,
  String category = 'goods',
  String currency = 'YER',
  String paymentMethod = 'cash',
  String note = '',
  String payee = '',
  CashEntryStatus status = CashEntryStatus.synced,
  bool voided = false,
  bool voidPending = false,
  bool amended = false,
  bool amendPending = false,
}) => StoreCashEntry(
  requestId: 'r${_next++}',
  businessId: 'b1',
  kind: kind,
  category: category,
  amountMinor: amount * Money.factor,
  currency: currency,
  paymentMethod: paymentMethod,
  date: date ?? DateTime(2026, 12, 10),
  note: note,
  payee: payee,
  status: status,
  voided: voided,
  voidPending: voidPending,
  amended: amended,
  amendPending: amendPending,
);

final december = DateTime(2026, 12);
final november = DateTime(2026, 11, 15);

CashMonthSummary summarize(List<StoreCashEntry> all) =>
    summarizeMonth(all, december, 'YER');

void main() {
  group('summarizeMonth', () {
    test('totals the month and compares it with the month before', () {
      final s = summarize([
        entry(100000),
        entry(85000),
        entry(165179, date: november),
        entry(240000, kind: CashEntryKind.income, category: 'sales'),
        entry(
          252632,
          kind: CashEntryKind.income,
          category: 'sales',
          date: november,
        ),
      ]);

      expect(s.expenses, 185000 * Money.factor);
      expect(s.income, 240000 * Money.factor);
      expect(s.expensesChangePercent, 12);
      expect(s.incomeChangePercent, -5);
    });

    test('gives no percent when the month before is empty', () {
      final s = summarize([entry(500)]);

      expect(s.expensesChangePercent, isNull);
      expect(s.incomeChangePercent, isNull);
    });

    test('stops the percent at 999', () {
      final s = summarize([entry(1, date: november), entry(100000)]);

      expect(s.expensesChangePercent, 999);
    });

    test('rounds a half away from zero', () {
      expect(
        summarize([
          entry(200, date: november),
          entry(201),
        ]).expensesChangePercent,
        1,
      );
      expect(
        summarize([
          entry(200, date: november),
          entry(199),
        ]).expensesChangePercent,
        -1,
      );
    });

    test('compares January with December of the year before', () {
      final s = summarizeMonth(
        [
          entry(150, date: DateTime(2027, 1, 3)),
          entry(100, date: DateTime(2026, 12, 31)),
          entry(999, date: DateTime(2026, 1, 3)),
        ],
        DateTime(2027, 1),
        'YER',
      );

      expect(s.expenses, 150 * Money.factor);
      expect(s.expensesChangePercent, 50);
    });

    test('never mixes currencies', () {
      final s = summarize([
        entry(100),
        entry(900, currency: 'SAR'),
        entry(50, date: november),
        entry(7, date: november, currency: 'SAR'),
      ]);

      expect(s.expenses, 100 * Money.factor);
      expect(s.expensesChangePercent, 100);
      expect(s.expenseCategories, [('goods', 100 * Money.factor, 100)]);
    });

    test('sorts categories by size, with percents that add up to 100', () {
      final s = summarize([
        entry(100, category: 'rent'),
        entry(100, category: 'goods'),
        entry(60, category: 'fees'),
        entry(40, category: 'rent'),
        entry(5000, kind: CashEntryKind.income, category: 'sales'),
      ]);

      // 140, 100 and 60 of 300 round down to 46, 33 and 20.
      expect(s.expenseCategories, [
        ('rent', 140 * Money.factor, 47),
        ('goods', 100 * Money.factor, 33),
        ('fees', 60 * Money.factor, 20),
      ]);
    });

    test('rounds up the categories that lost most to rounding down', () {
      final s = summarize([
        entry(50000, category: 'rent'),
        entry(12500, category: 'goods'),
        entry(7500, category: 'maintenance'),
      ]);

      // 71.4, 17.9 and 10.7: the two missing are not the largest's.
      expect([for (final c in s.expenseCategories) c.$3], [71, 18, 11]);
    });

    test('splits three equal categories into 100', () {
      final s = summarize([
        entry(10, category: 'rent'),
        entry(10, category: 'goods'),
        entry(10, category: 'fees'),
      ]);

      expect([for (final c in s.expenseCategories) c.$3], [34, 33, 33]);
    });

    test('has no categories without an expense', () {
      expect(
        summarize([
          entry(10, kind: CashEntryKind.income, category: 'sales'),
        ]).expenseCategories,
        isEmpty,
      );
    });

    test('counts a replacement and not what it replaces or cancels', () {
      final s = summarize([
        entry(1000, voided: true),
        entry(2000, voidPending: true),
        // Corrected and already sent.
        entry(3000, voided: true, amended: true),
        entry(3500),
        // Corrected on this device only.
        entry(4000, amendPending: true),
        entry(4500, status: CashEntryStatus.pending),
        entry(5000, status: CashEntryStatus.refused),
      ]);

      expect(s.expenses, 8000 * Money.factor);
    });
  });

  group('matchesQuery', () {
    test('finds an amount however it is typed', () {
      final e = entry(15000);

      for (final q in [
        '15000',
        '15,000',
        '15 000',
        ' 15000 ',
        '١٥٠٠٠',
        '۱۵۰۰۰',
        '١٥٬٠٠٠',
        '500',
      ]) {
        expect(matchesQuery(e, q), isTrue, reason: q);
      }
      expect(matchesQuery(e, '16000'), isFalse);
      expect(matchesQuery(entry(15), '00'), isFalse);
      expect(matchesQuery(e, ','), isFalse);
      expect(matchesQuery(e, '.'), isFalse);
    });

    test('finds a fraction', () {
      final e = StoreCashEntry(
        requestId: 'f',
        businessId: 'b1',
        kind: CashEntryKind.expense,
        category: 'goods',
        amountMinor: Money.fromText('12.50').minorUnits,
        currency: 'YER',
        paymentMethod: 'cash',
        date: DateTime(2026, 12, 10),
      );

      expect(matchesQuery(e, '12.5'), isTrue);
      expect(matchesQuery(e, '12.50'), isTrue);
      expect(matchesQuery(e, '.5'), isTrue);
      expect(matchesQuery(e, '٫٥'), isTrue);
      expect(matchesQuery(e, '١٢٫٥'), isTrue);
      expect(matchesQuery(e, '125'), isFalse);
    });

    test('finds the category by its Arabic name', () {
      expect(matchesQuery(entry(1, category: 'utilities'), 'كهربا'), isTrue);
      expect(matchesQuery(entry(1, category: 'rent'), 'كهربا'), isFalse);
    });

    test('finds the payee and the note', () {
      final e = entry(1, payee: 'مؤسسة النور', note: 'Invoice 42');

      expect(matchesQuery(e, 'مؤسسة'), isTrue);
      expect(matchesQuery(e, 'invoice'), isTrue);
      expect(matchesQuery(e, '٤٢'), isTrue);
      expect(matchesQuery(e, 'غير موجود'), isFalse);
    });

    test('ignores tashkeel, tatweel and the hamza on alef', () {
      final e = entry(1, payee: 'أَحْمَــد إبراهيم آل علي');

      expect(matchesQuery(e, 'احمد'), isTrue);
      expect(matchesQuery(e, 'ابراهيم ال'), isTrue);
      expect(matchesQuery(entry(1, note: 'ايجار'), 'إِيجار'), isTrue);
    });

    test('finds everything with an empty query', () {
      expect(matchesQuery(entry(1), ''), isTrue);
      expect(matchesQuery(entry(1), '   '), isTrue);
    });
  });

  group('filterEntries', () {
    test('keeps the month and currency chosen', () {
      final kept = entry(1);
      final all = [
        kept,
        entry(2, date: november),
        entry(3, currency: 'SAR'),
        entry(4, date: DateTime(2025, 12, 10)),
      ];

      expect(filterEntries(all, CashFilter(month: december, currency: 'YER')), [
        kept,
      ]);
    });

    test('filters by kind, category, payment method and query together', () {
      final wanted = entry(
        10,
        category: 'other',
        paymentMethod: 'transfer',
        note: 'x',
      );
      final all = [
        wanted,
        entry(
          10,
          kind: CashEntryKind.income,
          category: 'other',
          paymentMethod: 'transfer',
          note: 'x',
        ),
        entry(10, category: 'rent', paymentMethod: 'transfer', note: 'x'),
        entry(10, category: 'other', note: 'x'),
        entry(10, category: 'other', paymentMethod: 'transfer', note: 'y'),
      ];

      expect(
        filterEntries(
          all,
          CashFilter(
            month: december,
            currency: 'YER',
            kind: CashEntryKind.expense,
            category: 'other',
            paymentMethod: 'transfer',
            query: 'x',
          ),
        ),
        [wanted],
      );
    });

    test('hides cancelled and amended entries until asked for', () {
      final plain = entry(1);
      final cancelled = entry(2, voided: true);
      final amended = entry(3, voided: true, amended: true);
      final onlyAmended = entry(4, amended: true);
      final all = [plain, cancelled, amended, onlyAmended];
      final filter = CashFilter(month: december, currency: 'YER');

      expect(filterEntries(all, filter), [plain]);
      expect(filterEntries(all, filter.copyWith(showCancelled: true)), all);
    });

    test('keeps an unsent one, still under the other filters', () {
      final waiting = entry(1, voided: true, voidPending: true);
      final filter = CashFilter(month: december, currency: 'YER');

      expect(filterEntries([waiting], filter), [waiting]);
      expect(
        filterEntries([waiting], filter.copyWith(category: 'rent')),
        isEmpty,
      );
      expect(
        filterEntries([waiting], filter.copyWith(month: november)),
        isEmpty,
      );
    });
  });

  test('copyWith keeps what is left out and clears when asked', () {
    final filter = CashFilter(
      month: december,
      currency: 'YER',
      kind: CashEntryKind.expense,
      category: 'rent',
      paymentMethod: 'cash',
      query: 'a',
      showCancelled: true,
    );
    final same = filter.copyWith();

    expect(same.month, december);
    expect(same.currency, 'YER');
    expect(same.kind, CashEntryKind.expense);
    expect(same.category, 'rent');
    expect(same.paymentMethod, 'cash');
    expect(same.query, 'a');
    expect(same.showCancelled, isTrue);

    final cleared = filter.copyWith(
      clearKind: true,
      clearCategory: true,
      clearPaymentMethod: true,
    );

    expect(cleared.kind, isNull);
    expect(cleared.category, isNull);
    expect(cleared.paymentMethod, isNull);
    expect(cleared.query, 'a');
  });

  group('groupByDay', () {
    test('puts the newest day first and keeps the order within a day', () {
      final a = entry(1, date: DateTime(2026, 12, 2));
      final b = entry(2, date: DateTime(2026, 12, 9));
      final c = entry(
        3,
        date: DateTime(2026, 12, 2),
        kind: CashEntryKind.income,
        category: 'sales',
      );
      final days = groupByDay([a, b, c]);

      expect(
        [for (final d in days) d.$1],
        [DateTime(2026, 12, 9), DateTime(2026, 12, 2)],
      );
      expect(days[1].$2, 1 * Money.factor);
      expect(days[1].$3, 3 * Money.factor);
      expect(days[1].$4, [a, c]);
    });

    test('leaves cancelled entries out of a day total even when shown', () {
      final shown = [entry(100), entry(900, voided: true)];
      final day = groupByDay(shown).single;

      expect(day.$2, 100 * Money.factor);
      expect(day.$4, shown);
    });
  });
}
