import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/features/merchant/data/models/ledger_entry_model.dart';
import 'package:muthbat/features/merchant/data/period_activity.dart';
import 'package:muthbat/features/auth/presentation/widgets/workspace_switcher.dart';
import 'package:muthbat/shared/widgets/account_components.dart';

void main() {
  final now = DateTime(2026, 12, 16, 13);
  LedgerEntryModel row(
    String type,
    double amount, {
    String currency = 'SAR',
    DateTime? date,
    bool reversed = false,
    String status = 'synced',
  }) => LedgerEntryModel(
    id: type,
    businessId: 'b',
    businessCustomerId: 'c',
    entryType: type,
    direction: type == 'debt' ? 'debit' : 'credit',
    amount: amount,
    currencyCode: currency,
    description: '',
    occurredAt: (date ?? now).toUtc().toIso8601String(),
    clientRequestId: type,
    isReversed: reversed,
    syncStatus: status,
  );
  test('seven local calendar days, precision, currency and rejected rows', () {
    final a = PeriodActivity.calculate(
      [
        row('debt', 1.2345, date: DateTime(2026, 12, 10)),
        row('payment', .3),
        row('discount', .1),
        row('payment', 20, status: 'dead_letter'),
        row('debt', 99, currency: 'USD'),
        row('debt', 2, date: DateTime(2026, 12, 9, 23, 59)),
        row('payment', 1, date: now.add(const Duration(minutes: 1))),
      ],
      currency: 'SAR',
      days: 7,
      now: now,
    );
    expect(a.count, 3);
    expect(a.issued, 12345);
    expect(a.paid, 3000);
    expect(a.discounts, 1000);
    expect(a.net, 8345);
    expect(a.buckets.first.debit, 12345);
  });
  test('counter entry cancels debt; collection without debt has no ratio', () {
    final a = PeriodActivity.calculate(
      [row('debt', 4, reversed: true), row('reversal', 4), row('payment', 2)],
      currency: 'SAR',
      days: 30,
      now: now,
    );
    expect(a.net, -20000);
    expect(a.issued, 0);
    expect(a.paymentRatio, isNull);
    expect(a.buckets.length, 6);
  });
  test('annual chart covers all 365 dates exactly once', () {
    final a = PeriodActivity.calculate(
      [
        for (var i = 0; i < 365; i++)
          row('debt', 1, date: DateTime(now.year, now.month, now.day - i)),
      ],
      currency: 'SAR',
      days: 365,
      now: now,
    );
    expect(a.buckets.fold<int>(0, (s, b) => s + b.debit), 3650000);
  });
  testWidgets('compact account switch and long settings at large scale', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(2)),
            child: Directionality(
              textDirection: TextDirection.rtl,
              child: ListView(
                children: [
                  const Row(
                    children: [
                      Expanded(
                        child: WorkspaceSwitcherButton(
                          currentKind: 'customer',
                          name: 'محمد عبدالله علي',
                        ),
                      ),
                      SizedBox(width: 120),
                    ],
                  ),
                  const AccountIdentity(
                    title: 'متجر المدينة',
                    heading: 'حساب التاجر',
                    icon: Icons.storefront_outlined,
                    badge: 'المالك',
                    stats: [('العملاء', '12'), ('المدينة', 'عدن')],
                    phone: '+966 50 000 0000',
                  ),
                  AccountOption(
                    icon: Icons.settings,
                    title: 'الإشعارات والتنبيهات',
                    subtitle: 'اختيار التنبيهات التي تصلك',
                    onTap: () {},
                  ),
                  const ReportMetrics([
                    (
                      'الدفعات مقابل الديون الجديدة',
                      '12345.67 SAR',
                      Icons.wallet,
                      Colors.green,
                    ),
                  ]),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.text('أهلًا وسهلًا، محمد'), findsOneWidget);
    expect(find.text('عرض الحسابات'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
