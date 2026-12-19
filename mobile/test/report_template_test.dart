import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/features/customer/data/customer_ledger_pdf.dart';
import 'package:muthbat/features/customer/data/models/customer_summary_model.dart';
import 'package:muthbat/features/local_ledger/local_ledger_pdf.dart';
import 'package:muthbat/features/local_ledger/local_ledger_store.dart';
import 'package:muthbat/features/merchant/data/local_statement_pdf.dart';
import 'package:muthbat/features/merchant/data/models/ledger_entry_item_model.dart';
import 'package:muthbat/features/merchant/data/models/ledger_entry_model.dart';
import 'package:muthbat/features/merchant/data/models/statement_model.dart';
import 'package:muthbat/features/merchant/data/report_export.dart';

/// Builds every PDF the app issues from one realistic data set. With
/// WRITE_PDF_QA=1 the files land in ../output/pdf for a visual check.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final now = DateTime(2026, 12, 19, 10, 30);
  const descriptions = [
    'مواد غذائية للأسرة',
    'سداد نقدي',
    'أرز وسكر وزيت',
    'تحويل بنكي',
    'خضروات وفواكه',
    'خصم نهاية الشهر',
    'منظفات ومستلزمات منزلية',
  ];

  Future<void> write(String name, List<int> bytes) async {
    expect(String.fromCharCodes(bytes.take(4)), '%PDF');
    if (Platform.environment['WRITE_PDF_QA'] != '1') return;
    final folder = Directory('../output/pdf');
    await folder.create(recursive: true);
    await File('${folder.path}/$name.pdf').writeAsBytes(bytes);
  }

  test('merchant statement', () async {
    final entries = [
      for (var i = 0; i < 46; i++)
        {
          'id': 'e$i',
          'business_customer_id': 'bc',
          'currency_code': 'YER',
          'direction': i % 3 == 1 ? 'credit' : 'debit',
          'entry_type': i % 3 == 1 ? 'payment' : 'debt',
          'amount': 1500 + i * 250,
          'description': descriptions[i % descriptions.length],
          'occurred_at': now
              .subtract(Duration(days: 46 - i))
              .toUtc()
              .toIso8601String(),
          'sync_status': i == 44 ? 'pending_insert' : 'synced',
          'is_reversed': i == 10 ? 1 : 0,
        },
    ];
    var debits = 0.0, credits = 0.0;
    for (final e in entries) {
      if (e['direction'] == 'credit') {
        credits += e['amount'] as int;
      } else {
        debits += e['amount'] as int;
      }
    }
    final statement = StatementModel(
      id: 's',
      scope: 'business_customer',
      businessCustomerId: 'bc',
      periodFrom: '2026-11-01T00:00:00Z',
      periodTo: '2026-12-19T00:00:00Z',
      openingBalance: 12000,
      totalDebits: debits,
      totalCredits: credits,
      closingBalance: 12000 + debits - credits,
      verificationCode: '',
      localEntries: entries,
    );
    final bytes = await localStatementPdf(
      statement,
      'أحمد علي سعيد',
      businessName: 'بقالة الأمانة',
      generatedAt: now,
      itemsByEntryId: {
        'e2': const [
          LedgerEntryItemModel(
            lineNo: 1,
            itemName: 'أرز بسمتي',
            unit: 'كيس',
            quantity: 2,
            unitPrice: 1250,
            lineTotal: 2500,
          ),
          LedgerEntryItemModel(
            lineNo: 2,
            itemName: 'زيت طبخ',
            quantity: 1,
            unitPrice: 1000,
            lineTotal: 1000,
          ),
        ],
      },
    );
    await write('1-merchant-statement', bytes);
  });

  test('customer ledger', () async {
    const summary = CustomerBusinessSummary(
      businessCustomerId: 'bc',
      businessId: 'b',
      businessName: 'بقالة الأمانة - عدن',
      currencyCode: 'YER',
      currentBalance: 20,
      entryCount: 1,
    );
    final rows = [
      for (var i = 0; i < 30; i++)
        <String, dynamic>{
          'id': 'e$i',
          'business_customer_id': 'bc',
          'entry_type': i % 4 == 1 ? 'payment' : 'debt',
          'direction': i % 4 == 1 ? 'credit' : 'debit',
          'amount': 1200 + i * 100,
          'currency_code': 'YER',
          'description': descriptions[i % descriptions.length],
          'occurred_at': now
              .subtract(Duration(days: 30 - i))
              .toUtc()
              .toIso8601String(),
          'dispute_status': i == 5 ? 'open' : null,
          'is_reversed': i == 8,
        },
    ];
    final bytes = await customerLedgerPdf(
      summary: summary,
      entries: rows,
      updatedAt: '2026/12/19 10:30',
      isComplete: true,
    );
    await write('2-customer-ledger', bytes);
  });

  test('financial report, every level', () async {
    LedgerEntryModel entry(int i) => LedgerEntryModel(
      id: 'r$i',
      businessId: 'b',
      businessCustomerId: 'c${i % 4}',
      entryType: i % 3 == 1 ? 'payment' : 'debt',
      direction: i % 3 == 1 ? 'credit' : 'debit',
      amount: 900.0 + i * 175,
      currencyCode: 'YER',
      description: descriptions[i % descriptions.length],
      occurredAt: now
          .subtract(Duration(days: 29 - i))
          .toUtc()
          .toIso8601String(),
      clientRequestId: 'r$i',
      syncStatus: 'synced',
    );
    final data = ReportExportData(
      businessName: 'بقالة الأمانة',
      currency: 'YER',
      days: 30,
      now: now,
      ledgerEntries: [for (var i = 0; i < 28; i++) entry(i)],
      balances: const [
        ('أحمد علي سعيد', 15400.0),
        ('محمد عبدالله', 8250.0),
        ('سعيد ناصر', -1200.0),
        ('خالد عمر', 0.0),
      ],
      customerNames: const {
        'c0': 'أحمد علي سعيد',
        'c1': 'محمد عبدالله',
        'c2': 'سعيد ناصر',
        'c3': 'خالد عمر',
      },
    );
    for (final level in ReportLevel.values) {
      await write('3-report-${level.name}', await buildReportPdf(data, level));
    }
  });

  test('device notebook statement', () async {
    final doc = JsonMap.from({
      'name': 'دفتري الخاص',
      'currency': 'YER',
      'entries': [
        for (var i = 0; i < 18; i++)
          {
            'customer_id': 'c',
            'direction': i % 3 == 1 ? 'credit' : 'debit',
            'type': i % 3 == 1 ? 'payment' : 'debt',
            'minor': (1500 + i * 300) * 10000,
            'category': i % 3 == 1 ? 'دفعات نقدية' : 'مشتريات المنزل',
            'description': descriptions[i % descriptions.length],
            'occurred_at': now
                .subtract(Duration(days: 18 - i))
                .toUtc()
                .toIso8601String(),
          },
      ],
    });
    final customer = JsonMap.from({
      'id': 'c',
      'name': 'أبو محمد',
      'phone': '+967 777 123 456',
    });
    await write('4-device-notebook', await localLedgerPdf(doc, customer));
  });
}
