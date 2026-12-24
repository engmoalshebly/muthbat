import 'dart:convert';
import 'dart:typed_data';

import 'package:intl/intl.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../../core/finance/currency_info.dart';
import '../../../core/finance/money.dart';
import '../../../core/pdf/official_document.dart';
import '../../../core/pdf/pdf_text.dart';
import '../../store_cash/data/store_cash_entry.dart';
import '../../store_cash/data/store_profit.dart';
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
    ReportLevel.summary => 'المؤشرات الرئيسية وحركة المدين والدائن خلال الفترة',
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
    this.profit,
  }) : activity = PeriodActivity.calculate(
         ledgerEntries,
         currency: currency,
         days: days,
         now: now,
       ),
       generatedAt = DateTime.now() {
    entries = ledgerEntries.where((row) {
      if (row.currencyCode.toUpperCase() != currency.toUpperCase() ||
          !LocalStatementTotals.countsInStatement(row.syncStatus)) {
        return false;
      }
      final date = DateTime.tryParse(row.occurredAt)?.toLocal();
      return date != null &&
          !date.isBefore(activity.start) &&
          !date.isAfter(now);
    }).toList()..sort((a, b) => a.occurredAt.compareTo(b.occurredAt));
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

  /// Null for a member who may not see the store's profit, or with nothing
  /// to show.
  final StoreProfit? profit;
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

List<List<String>> _profitRows(ReportExportData d) {
  final p = d.profit!;
  return [
    ['مبيعات آجلة', _minor(p.creditSales, d.currency)],
    ['دخل نقدي', _minor(p.cashIncome, d.currency)],
    ['خصومات', _minor(-p.discounts, d.currency)],
    ['مصروفات', _minor(-p.expenses, d.currency)],
    [
      p.profit < 0 ? 'خسارة تقديرية' : 'الربح التقديري',
      _minor(p.profit, d.currency),
    ],
    ['صافي النقد خلال الفترة', _minor(p.netCash, d.currency)],
  ];
}

List<List<String>> _expenseRows(ReportExportData d) => [
  for (final item in d.profit!.categoriesBySize)
    [
      cashCategory(CashEntryKind.expense, item.key).$2,
      _minor(item.value, d.currency),
    ],
];

const _profitNote =
    'الربح تقدير من العمليات المسجلة: المبيعات الآجلة والدخل النقدي ناقص '
    'الخصومات والمصروفات. شراء البضاعة يُحسب يوم الشراء لا يوم البيع.';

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
    [name, _amount(balance.abs(), d.currency), balance > 0 ? 'عليه' : 'له'],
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
  if (d.profit != null) {
    section('الأرباح والمصروفات', ['البند', 'القيمة'], _profitRows(d));
    row([_profitNote]);
    if (d.profit!.byCategory.isNotEmpty) {
      section('المصروفات حسب النوع', ['النوع', 'القيمة'], _expenseRows(d));
    }
  }
  section('حركة الفترة', [
    'الفترة',
    'مدين',
    'دائن',
    'الصافي',
  ], _movementRows(d));
  if (level != ReportLevel.summary) {
    section('أرصدة العملاء', ['العميل', 'الرصيد', 'الحالة'], _balanceRows(d));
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

Future<Uint8List> buildReportPdf(ReportExportData d, ReportLevel level) async {
  final businessName = pdfSafe(d.businessName);
  final doc = await OfficialDocument.create(
    title: 'تقرير مالي • $businessName',
    author: businessName,
  );
  String money(num value) => documentAmountOf(value);
  String minor(int value) => documentAmount(Money.fromMinorUnits(value));
  final a = d.activity;
  final ratio = a.paymentRatio;
  final totalOwed = d.balances
      .where((b) => b.$2 > 0)
      .fold<double>(0, (sum, b) => sum + b.$2);
  final totalCredit = d.balances
      .where((b) => b.$2 < 0)
      .fold<double>(0, (sum, b) => sum + b.$2.abs());
  var bucketDebit = 0, bucketCredit = 0;
  for (final b in a.buckets) {
    bucketDebit += b.debit;
    bucketCredit += b.credit;
  }

  doc.addPage(
    // Only a guard against endless layout; a page always holds several rows.
    maxPages: 200 + d.balances.length + d.entries.length,
    issuer: businessName,
    issuerDetail: 'تقرير صادر من دفتر المتجر',
    title: 'التقرير المالي',
    subtitle: '${level.title} • ${level.description}',
    info: [
      DocumentInfo('العملة', '${d.currencyName} (${d.currency})', flex: 2),
      DocumentInfo('الفترة', d.periodLabel, flex: 3),
      DocumentInfo('نوع التقرير', level.title, flex: 3),
      DocumentInfo('عدد القيود', '${a.count}', flex: 1),
    ],
    notice: 'أُعد من بيانات الدفتر على الجهاز • تستبعد المؤشرات القيود الملغاة',
    issuedAt: d.generatedAt,
    runningTitle: '${level.title} • ${d.currency}',
    body: [
      doc.section('المؤشرات الرئيسية'),
      doc.figureGrid([
        DocumentFigure('ديون مسجلة', minor(a.issued), tone: DocumentTone.debt),
        DocumentFigure(
          'دفعات مستلمة',
          minor(a.paid),
          tone: DocumentTone.credit,
        ),
        DocumentFigure('خصومات ممنوحة', minor(a.discounts)),
        DocumentFigure(
          'صافي حركة الفترة',
          minor(a.net),
          tone: DocumentTone.brand,
        ),
        DocumentFigure('عدد القيود', '${a.count}'),
        DocumentFigure(
          'الدفعات مقابل الديون الجديدة',
          ratio == null ? '—' : '${ratio.toStringAsFixed(1)}%',
          caption: ratio == null ? 'لا ديون جديدة في الفترة' : null,
        ),
      ]),
      doc.note(
        'المبالغ بعملة ${d.currencyName}. تستبعد المؤشرات القيود الملغاة، '
        'ويشمل صافي الحركة قيود العكس.',
      ),
      if (d.profit != null) ...[
        doc.section('الأرباح والمصروفات'),
        doc.table(
          columns: const [
            DocumentColumn('البند', flex: 3),
            DocumentColumn('القيمة', flex: 1.6, numeric: true),
          ],
          rows: [
            for (final item in _profitRows(d))
              [DocumentCell(item[0]), DocumentCell(item[1])],
          ],
        ),
        if (d.profit!.byCategory.isNotEmpty) ...[
          pw.SizedBox(height: 8),
          doc.table(
            columns: const [
              DocumentColumn('المصروفات حسب النوع', flex: 3),
              DocumentColumn('القيمة', flex: 1.6, numeric: true),
            ],
            rows: [
              for (final item in _expenseRows(d))
                [DocumentCell(item[0]), DocumentCell(item[1])],
            ],
          ),
        ],
        doc.note(_profitNote),
      ],
      doc.section('حركة المدين والدائن'),
      doc.table(
        columns: const [
          DocumentColumn('الفترة', flex: 2.4),
          DocumentColumn('مدين', flex: 1.4, numeric: true),
          DocumentColumn('دائن', flex: 1.4, numeric: true),
          DocumentColumn('الصافي', flex: 1.4, numeric: true),
        ],
        rows: [
          for (final b in a.buckets)
            [
              DocumentCell(_bucketLabel(a, b, d.days)),
              DocumentCell(minor(b.debit), tone: DocumentTone.debt),
              DocumentCell(minor(b.credit), tone: DocumentTone.credit),
              DocumentCell(minor(b.debit - b.credit), bold: true),
            ],
        ],
        total: [
          const DocumentCell('الإجمالي'),
          DocumentCell(minor(bucketDebit), tone: DocumentTone.debt),
          DocumentCell(minor(bucketCredit), tone: DocumentTone.credit),
          DocumentCell(minor(bucketDebit - bucketCredit)),
        ],
      ),
      if (level != ReportLevel.summary) ...[
        doc.section('أرصدة العملاء', trailing: '${d.balances.length} عميل'),
        doc.figures([
          DocumentFigure(
            'إجمالي المستحق على العملاء',
            money(totalOwed),
            tone: DocumentTone.debt,
          ),
          DocumentFigure(
            'أرصدة لصالح العملاء',
            money(totalCredit),
            tone: DocumentTone.credit,
          ),
          DocumentFigure(
            'صافي الذمم',
            money(totalOwed - totalCredit),
            tone: DocumentTone.brand,
          ),
        ]),
        pw.SizedBox(height: 8),
        doc.table(
          columns: const [
            DocumentColumn('م', flex: .45, center: true),
            DocumentColumn('العميل', flex: 3),
            DocumentColumn('الرصيد', flex: 1.6, numeric: true),
            DocumentColumn('الحالة', flex: 1, center: true),
          ],
          rows: [
            for (var i = 0; i < d.balances.length; i++)
              () {
                final (name, balance) = d.balances[i];
                final tone = balance > 0
                    ? DocumentTone.debt
                    : balance < 0
                    ? DocumentTone.credit
                    : DocumentTone.muted;
                return [
                  DocumentCell('${i + 1}', tone: DocumentTone.muted),
                  DocumentCell(name),
                  DocumentCell(money(balance.abs()), tone: tone),
                  DocumentCell(
                    balance > 0
                        ? 'عليه'
                        : balance < 0
                        ? 'له'
                        : 'مسدد',
                    tone: tone,
                  ),
                ];
              }(),
          ],
        ),
      ],
      if (level == ReportLevel.detailed) ...[
        doc.section(
          'العمليات خلال الفترة',
          trailing: '${d.entries.length} عملية',
        ),
        doc.table(
          columns: const [
            DocumentColumn('التاريخ', flex: 1.5, center: true),
            DocumentColumn('العميل', flex: 1.5),
            DocumentColumn('النوع', flex: .9),
            DocumentColumn('البيان', flex: 2.2),
            DocumentColumn('مدين', flex: 1.1, numeric: true),
            DocumentColumn('دائن', flex: 1.1, numeric: true),
          ],
          rows: [
            for (final e in d.entries)
              () {
                final notes = [
                  if (e.isReversed) 'ملغى',
                  if (e.syncStatus != 'synced') 'لم يُرسل بعد',
                ].join(' • ');
                final muted = e.isReversed;
                final credit = e.direction == 'credit';
                return [
                  DocumentCell(
                    _dateTime.format(DateTime.parse(e.occurredAt).toLocal()),
                  ),
                  DocumentCell(d.customerNames[e.businessCustomerId] ?? '—'),
                  DocumentCell(
                    _typeLabel(e.entryType),
                    tone: muted ? DocumentTone.muted : DocumentTone.neutral,
                  ),
                  DocumentCell(
                    e.description.trim().isEmpty ? '—' : e.description.trim(),
                    tone: muted ? DocumentTone.muted : DocumentTone.neutral,
                    detail: notes,
                  ),
                  DocumentCell(
                    credit ? '' : money(e.amount),
                    tone: muted ? DocumentTone.muted : DocumentTone.debt,
                  ),
                  DocumentCell(
                    credit ? money(e.amount) : '',
                    tone: muted ? DocumentTone.muted : DocumentTone.credit,
                  ),
                ];
              }(),
          ],
        ),
      ],
    ],
  );
  return doc.save();
}
