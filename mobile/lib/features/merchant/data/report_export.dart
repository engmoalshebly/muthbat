import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../../core/constants/asset_paths.dart';
import '../../../core/finance/currency_info.dart';
import '../../../core/finance/money.dart';
import '../../../core/pdf/pdf_text.dart';
import 'local_statement_totals.dart';
import 'models/ledger_entry_model.dart';
import 'period_activity.dart';

/// How much of the analytics a report carries.
enum ReportLevel {
  /// Figures for the period and the movement by sub-period.
  summary,

  /// Summary plus every customer's current balance.
  balances,

  /// Everything above plus every operation in the period.
  detailed,
}

enum ReportFormat { pdf, excel }

extension ReportLevelText on ReportLevel {
  String get title => switch (this) {
    ReportLevel.summary => 'ملخص الفترة',
    ReportLevel.balances => 'الملخص وأرصدة العملاء',
    ReportLevel.detailed => 'تقرير تفصيلي كامل',
  };

  String get description => switch (this) {
    ReportLevel.summary =>
      'المؤشرات الرئيسية وحركة المدين والدائن خلال الفترة',
    ReportLevel.balances => 'الملخص مع الرصيد الحالي لكل عميل وإجمالي الذمم',
    ReportLevel.detailed => 'الملخص والأرصدة مع كل عملية مسجلة خلال الفترة',
  };
}

/// Everything a report shows, taken from the same local rows as the screen.
class ReportExportData {
  ReportExportData({
    required this.businessName,
    required this.currency,
    required this.days,
    required this.now,
    required Iterable<LedgerEntryModel> ledgerEntries,
    required this.balances,
    required this.customerNames,
  }) : activity = PeriodActivity.calculate(
         ledgerEntries,
         currency: currency,
         days: days,
         now: now,
       ),
       generatedAt = DateTime.now() {
    entries =
        ledgerEntries.where((row) {
          if (row.currencyCode.toUpperCase() != currency.toUpperCase() ||
              !LocalStatementTotals.countsInStatement(row.syncStatus)) {
            return false;
          }
          final date = DateTime.tryParse(row.occurredAt)?.toLocal();
          return date != null &&
              !date.isBefore(activity.start) &&
              !date.isAfter(now);
        }).toList()..sort(
          (a, b) => a.occurredAt.compareTo(b.occurredAt),
        );
  }

  final String businessName;
  final String currency;
  final int days;
  final DateTime now;
  final DateTime generatedAt;
  final PeriodActivity activity;

  /// Current balance per customer in [currency], positive = owes the shop.
  final List<(String, double)> balances;
  final Map<String, String> customerNames;
  late final List<LedgerEntryModel> entries;

  String get currencyName => CurrencyCatalog.forCode(currency).name;
  String get periodLabel =>
      'من ${_date.format(activity.start)} إلى ${_date.format(now)}';

  String fileName(ReportLevel level, ReportFormat format) {
    final kind = switch (level) {
      ReportLevel.summary => 'summary',
      ReportLevel.balances => 'balances',
      ReportLevel.detailed => 'detailed',
    };
    final stamp = DateFormat('yyyyMMdd').format(now);
    return 'muthbat-report-$kind-$currency-$stamp.'
        '${format == ReportFormat.pdf ? 'pdf' : 'csv'}';
  }
}

final _date = DateFormat('yyyy/MM/dd');
final _dateTime = DateFormat('yyyy/MM/dd HH:mm');

String _amount(num value, String currency) =>
    formatAmountNumber(value, currency);
String _minor(int minor, String currency) =>
    _amount(Money.fromMinorUnits(minor).toDouble(), currency);

String _typeLabel(String type) => switch (type) {
  'debt' => 'دين',
  'payment' => 'سداد',
  'discount' => 'خصم',
  'reversal' => 'قيد عكسي',
  'opening_balance' => 'رصيد افتتاحي',
  'adjustment' => 'تسوية',
  _ => type,
};

String _bucketLabel(PeriodActivity a, ActivityBucket b, int days) {
  final end = b.end.subtract(const Duration(microseconds: 1));
  if (days == 7) return _date.format(b.start);
  if (days == 365) return DateFormat('yyyy/MM').format(b.start);
  return '${_date.format(b.start)} – ${_date.format(end)}';
}

List<List<String>> _kpis(ReportExportData d) {
  final a = d.activity;
  final ratio = a.paymentRatio;
  return [
    ['ديون مسجلة', _minor(a.issued, d.currency)],
    ['دفعات مستلمة', _minor(a.paid, d.currency)],
    ['خصومات ممنوحة', _minor(a.discounts, d.currency)],
    ['صافي حركة الفترة', _minor(a.net, d.currency)],
    ['عدد القيود', '${a.count}'],
    [
      'الدفعات مقابل الديون الجديدة',
      ratio == null ? 'لا ديون جديدة' : '${ratio.toStringAsFixed(1)}%',
    ],
  ];
}

List<List<String>> _movementRows(ReportExportData d) => [
  for (final b in d.activity.buckets)
    [
      _bucketLabel(d.activity, b, d.days),
      _minor(b.debit, d.currency),
      _minor(b.credit, d.currency),
      _minor(b.debit - b.credit, d.currency),
    ],
];

List<List<String>> _balanceRows(ReportExportData d) => [
  for (final (name, balance) in d.balances)
    [
      name,
      _amount(balance.abs(), d.currency),
      balance > 0 ? 'عليه' : 'له',
    ],
];

List<List<String>> _entryRows(ReportExportData d) => [
  for (final e in d.entries)
    [
      _dateTime.format(DateTime.parse(e.occurredAt).toLocal()),
      d.customerNames[e.businessCustomerId] ?? '—',
      _typeLabel(e.entryType),
      e.description.trim(),
      e.direction == 'credit' ? '' : _amount(e.amount, d.currency),
      e.direction == 'credit' ? _amount(e.amount, d.currency) : '',
      [
        if (e.isReversed) 'ملغى',
        if (e.syncStatus != 'synced') 'لم يُرسل بعد',
      ].join('، '),
    ],
];

/// Excel-friendly CSV: UTF-8 with a byte-order mark so Arabic opens
/// correctly, one titled section per table.
Uint8List buildReportCsv(ReportExportData d, ReportLevel level) {
  final out = StringBuffer();
  String cell(String v) => '"${v.replaceAll('"', '""')}"';
  void row(List<String> cells) => out.writeln(cells.map(cell).join(','));
  void section(String title, List<String> headers, List<List<String>> rows) {
    out.writeln();
    row([title]);
    row(headers);
    rows.forEach(row);
  }

  row(['تقرير مالي', d.businessName]);
  row(['المستوى', level.title]);
  row(['العملة', '${d.currencyName} (${d.currency})']);
  row(['الفترة', d.periodLabel]);
  row(['تاريخ الإنشاء', _dateTime.format(d.generatedAt)]);
  section('المؤشرات الرئيسية', ['المؤشر', 'القيمة'], _kpis(d));
  section('حركة الفترة', [
    'الفترة',
    'مدين',
    'دائن',
    'الصافي',
  ], _movementRows(d));
  if (level != ReportLevel.summary) {
    section('أرصدة العملاء', [
      'العميل',
      'الرصيد',
      'الحالة',
    ], _balanceRows(d));
  }
  if (level == ReportLevel.detailed) {
    section('العمليات', [
      'التاريخ',
      'العميل',
      'النوع',
      'البيان',
      'مدين',
      'دائن',
      'ملاحظات',
    ], _entryRows(d));
  }
  return Uint8List.fromList([0xEF, 0xBB, 0xBF, ...utf8.encode('$out')]);
}

const _green = PdfColor.fromInt(0xFF086452);
const _greenSoft = PdfColor.fromInt(0xFFE3F4EE);
const _ink = PdfColor.fromInt(0xFF1A2B27);
const _muted = PdfColor.fromInt(0xFF66736F);
const _line = PdfColor.fromInt(0xFFDCE5E2);

Future<Uint8List> buildReportPdf(ReportExportData d, ReportLevel level) async {
  final businessName = pdfSafe(d.businessName);
  final regular = pw.Font.ttf(await rootBundle.load(AssetPaths.fontRegular));
  final bold = pw.Font.ttf(await rootBundle.load(AssetPaths.fontBold));
  final doc = pw.Document(
    title: 'تقرير مالي • $businessName',
    author: businessName,
    creator: 'مُثبَت',
  );

  pw.Widget sectionTitle(String text) => pw.Padding(
    padding: const pw.EdgeInsets.only(top: 16, bottom: 6),
    child: pw.Row(
      children: [
        pw.Container(width: 3, height: 12, color: _green),
        pw.SizedBox(width: 6),
        pw.Text(
          text,
          style: pw.TextStyle(font: bold, fontSize: 12, color: _ink),
        ),
      ],
    ),
  );

  pw.Widget table(
    List<String> headers,
    List<List<String>> rows, {
    Map<int, pw.TableColumnWidth>? widths,
    Set<int> numeric = const {},
  }) {
    if (rows.isEmpty) {
      return pw.Text(
        'لا توجد بيانات لهذه الفترة.',
        style: const pw.TextStyle(fontSize: 9, color: _muted),
      );
    }
    return pw.TableHelper.fromTextArray(
      headers: headers,
      data: [
        for (final row in rows) [for (final cell in row) pdfSafe(cell)],
      ],
      columnWidths: widths,
      border: const pw.TableBorder(
        horizontalInside: pw.BorderSide(color: _line, width: .5),
        bottom: pw.BorderSide(color: _line, width: .5),
      ),
      headerStyle: pw.TextStyle(font: bold, fontSize: 9, color: PdfColors.white),
      headerDecoration: const pw.BoxDecoration(color: _green),
      cellStyle: const pw.TextStyle(fontSize: 8.5, color: _ink),
      oddRowDecoration: const pw.BoxDecoration(color: PdfColor.fromInt(0xFFF6FAF8)),
      cellPadding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 4),
      cellAlignments: {
        for (var i = 0; i < headers.length; i++)
          i: numeric.contains(i)
              ? pw.Alignment.centerLeft
              : pw.Alignment.centerRight,
      },
    );
  }

  final kpis = _kpis(d);
  final totalOwed = d.balances
      .where((b) => b.$2 > 0)
      .fold<double>(0, (sum, b) => sum + b.$2);
  final totalCredit = d.balances
      .where((b) => b.$2 < 0)
      .fold<double>(0, (sum, b) => sum + b.$2.abs());

  doc.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.fromLTRB(28, 26, 28, 30),
      textDirection: pw.TextDirection.rtl,
      theme: pw.ThemeData.withFont(base: regular, bold: bold),
      maxPages: 200,
      header: (context) => context.pageNumber == 1
          ? pw.SizedBox()
          : pw.Container(
              padding: const pw.EdgeInsets.only(bottom: 6),
              margin: const pw.EdgeInsets.only(bottom: 8),
              decoration: const pw.BoxDecoration(
                border: pw.Border(bottom: pw.BorderSide(color: _line)),
              ),
              child: pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Text(businessName, style: const pw.TextStyle(fontSize: 9)),
                  pw.Text(
                    '${level.title} • ${d.currencyName}',
                    style: const pw.TextStyle(fontSize: 8, color: _muted),
                  ),
                ],
              ),
            ),
      footer: (context) => pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Text(
            'أعد من بيانات الدفتر على الجهاز • مثبت',
            style: const pw.TextStyle(fontSize: 7, color: _muted),
          ),
          pw.Text(
            'صفحة ${context.pageNumber} من ${context.pagesCount}',
            style: const pw.TextStyle(fontSize: 7, color: _muted),
          ),
        ],
      ),
      build: (context) => [
        // Title band.
        pw.Container(
          padding: const pw.EdgeInsets.all(16),
          decoration: const pw.BoxDecoration(
            color: _green,
            borderRadius: pw.BorderRadius.all(pw.Radius.circular(10)),
          ),
          child: pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Expanded(
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(
                      businessName,
                      style: pw.TextStyle(
                        font: bold,
                        fontSize: 17,
                        color: PdfColors.white,
                      ),
                    ),
                    pw.SizedBox(height: 3),
                    pw.Text(
                      'تقرير مالي • ${level.title}',
                      style: const pw.TextStyle(
                        fontSize: 10,
                        color: PdfColor.fromInt(0xFFCFE8E0),
                      ),
                    ),
                  ],
                ),
              ),
              pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.end,
                children: [
                  pw.Text(
                    '${d.currencyName} (${d.currency})',
                    style: pw.TextStyle(
                      font: bold,
                      fontSize: 10,
                      color: PdfColors.white,
                    ),
                  ),
                  pw.SizedBox(height: 3),
                  pw.Text(
                    d.periodLabel,
                    style: const pw.TextStyle(
                      fontSize: 9,
                      color: PdfColor.fromInt(0xFFCFE8E0),
                    ),
                  ),
                  pw.Text(
                    'أنشئ ${_dateTime.format(d.generatedAt)}',
                    style: const pw.TextStyle(
                      fontSize: 8,
                      color: PdfColor.fromInt(0xFFCFE8E0),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        sectionTitle('المؤشرات الرئيسية'),
        pw.GridView(
          crossAxisCount: 3,
          childAspectRatio: .32,
          crossAxisSpacing: 6,
          mainAxisSpacing: 6,
          children: [
            for (final k in kpis)
              pw.Container(
                padding: const pw.EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 6,
                ),
                decoration: const pw.BoxDecoration(
                  color: _greenSoft,
                  borderRadius: pw.BorderRadius.all(pw.Radius.circular(6)),
                ),
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  mainAxisAlignment: pw.MainAxisAlignment.center,
                  children: [
                    pw.Text(
                      k[0],
                      style: const pw.TextStyle(fontSize: 8, color: _muted),
                    ),
                    pw.SizedBox(height: 2),
                    pw.Text(
                      k[1],
                      style: pw.TextStyle(font: bold, fontSize: 12, color: _ink),
                    ),
                  ],
                ),
              ),
          ],
        ),
        pw.Padding(
          padding: const pw.EdgeInsets.only(top: 4),
          child: pw.Text(
            'المبالغ بعملة ${d.currencyName}. تستبعد المؤشرات القيود الملغاة، '
            'ويشمل صافي الحركة قيود العكس.',
            style: const pw.TextStyle(fontSize: 7.5, color: _muted),
          ),
        ),
        sectionTitle('حركة المدين والدائن'),
        table(
          ['الفترة', 'مدين', 'دائن', 'الصافي'],
          _movementRows(d),
          widths: {
            0: const pw.FlexColumnWidth(2.4),
            1: const pw.FlexColumnWidth(1.4),
            2: const pw.FlexColumnWidth(1.4),
            3: const pw.FlexColumnWidth(1.4),
          },
          numeric: {1, 2, 3},
        ),
        if (level != ReportLevel.summary) ...[
          sectionTitle('أرصدة العملاء'),
          pw.Row(
            children: [
              pw.Text(
                'إجمالي المستحق على العملاء: ${_amount(totalOwed, d.currency)}',
                style: pw.TextStyle(font: bold, fontSize: 9, color: _ink),
              ),
              pw.SizedBox(width: 16),
              pw.Text(
                'أرصدة لصالح العملاء: ${_amount(totalCredit, d.currency)}',
                style: const pw.TextStyle(fontSize: 9, color: _muted),
              ),
            ],
          ),
          pw.SizedBox(height: 6),
          table(
            ['العميل', 'الرصيد', 'الحالة'],
            _balanceRows(d),
            widths: {
              0: const pw.FlexColumnWidth(3),
              1: const pw.FlexColumnWidth(1.6),
              2: const pw.FlexColumnWidth(1),
            },
            numeric: {1},
          ),
        ],
        if (level == ReportLevel.detailed) ...[
          sectionTitle('العمليات خلال الفترة (${d.entries.length})'),
          table(
            ['التاريخ', 'العميل', 'النوع', 'البيان', 'مدين', 'دائن', 'ملاحظات'],
            _entryRows(d),
            widths: {
              0: const pw.FlexColumnWidth(1.5),
              1: const pw.FlexColumnWidth(1.5),
              2: const pw.FlexColumnWidth(.9),
              3: const pw.FlexColumnWidth(2.2),
              4: const pw.FlexColumnWidth(1.1),
              5: const pw.FlexColumnWidth(1.1),
              6: const pw.FlexColumnWidth(1),
            },
            numeric: {4, 5},
          ),
        ],
      ],
    ),
  );
  return doc.save();
}
