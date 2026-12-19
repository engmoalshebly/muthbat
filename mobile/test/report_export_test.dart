import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/features/merchant/data/models/ledger_entry_model.dart';
import 'package:muthbat/features/merchant/data/report_export.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final now = DateTime(2026, 12, 19, 12);
  LedgerEntryModel entry(
    String id,
    String type,
    double amount,
    DateTime at, {
    String currency = 'YER',
    bool reversed = false,
  }) => LedgerEntryModel(
    id: id,
    businessId: 'b',
    businessCustomerId: 'c1',
    entryType: type,
    direction: type == 'debt' ? 'debit' : 'credit',
    amount: amount,
    currencyCode: currency,
    description: 'بيان $id',
    occurredAt: at.toUtc().toIso8601String(),
    clientRequestId: id,
    isReversed: reversed,
    syncStatus: 'synced',
  );

  ReportExportData data() => ReportExportData(
    businessName: 'السلام ماركت',
    currency: 'YER',
    days: 30,
    now: now,
    ledgerEntries: [
      entry('e1', 'debt', 150, now.subtract(const Duration(days: 2))),
      entry('e2', 'payment', 100, now.subtract(const Duration(days: 1))),
      entry('old', 'debt', 999, now.subtract(const Duration(days: 90))),
      entry('sar', 'debt', 5, now, currency: 'SAR'),
    ],
    balances: const [('أحمد علي', 50.0), ('سعيد', -20.0)],
    customerNames: const {'c1': 'أحمد علي'},
  );

  test('only operations in the period and currency are exported', () {
    expect(data().entries.map((e) => e.id), ['e1', 'e2']);
  });

  test('csv levels add balances, then every operation', () {
    String csv(ReportLevel level) {
      final bytes = buildReportCsv(data(), level);
      expect(bytes.take(3), [0xEF, 0xBB, 0xBF]);
      return utf8.decode(bytes.skip(3).toList());
    }

    final summary = csv(ReportLevel.summary);
    expect(summary, contains('"ديون مسجلة","150"'));
    expect(summary, contains('"دفعات مستلمة","100"'));
    expect(summary, isNot(contains('أرصدة العملاء')));

    final balances = csv(ReportLevel.balances);
    expect(balances, contains('"أحمد علي","50","عليه"'));
    expect(balances, contains('"سعيد","20","له"'));
    expect(balances, isNot(contains('بيان e1')));

    final detailed = csv(ReportLevel.detailed);
    expect(detailed, contains('بيان e1'));
    expect(detailed, contains('بيان e2'));
    expect(detailed, isNot(contains('بيان old')));
    expect(detailed, isNot(contains('بيان sar')));
  });

  test('pdf builds for every level', () async {
    for (final level in ReportLevel.values) {
      final bytes = await buildReportPdf(data(), level);
      expect(ascii.decode(bytes.take(4).toList()), '%PDF');
    }
  });

  test('names with vowel marks on hamza letters still build', () async {
    final marked = ReportExportData(
      businessName: 'بقالة أَحمد',
      currency: 'YER',
      days: 7,
      now: now,
      ledgerEntries: [
        entry('m', 'debt', 10, now.subtract(const Duration(hours: 1))),
      ],
      balances: const [('أُسامة إِبراهيم', 10.0)],
      customerNames: const {'c1': 'أُسامة'},
    );
    final bytes = await buildReportPdf(marked, ReportLevel.detailed);
    expect(ascii.decode(bytes.take(4).toList()), '%PDF');
  });
}
