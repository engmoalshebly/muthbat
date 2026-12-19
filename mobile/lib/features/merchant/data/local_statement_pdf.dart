import 'package:muthbat/core/constants/asset_paths.dart';
import 'package:muthbat/core/pdf/pdf_text.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'models/ledger_entry_item_model.dart';
import 'models/statement_model.dart';
import 'statement_period.dart';
import '../../../core/finance/money.dart';

/// Renders the same immutable local rows used to calculate the preview totals.
///
/// The document says plainly that it comes from this device and is not the
/// server-verified statement, marks entries that have not reached the server,
/// and carries everything a reader needs to place it: issuer, customer,
/// period, issue time, page numbers and a running balance.
Future<Uint8List> localStatementPdf(
  StatementModel statement,
  String customer, {
  String? businessName,
  DateTime? generatedAt,
  Map<String, List<LedgerEntryItemModel>> itemsByEntryId = const {},
}) async {
  // Names and descriptions are user text; see pdfSafe.
  customer = pdfSafe(customer);
  businessName = businessName == null ? null : pdfSafe(businessName);
  final font = pw.Font.ttf(
    await rootBundle.load(AssetPaths.fontRegular),
  );
  final issuedAt = generatedAt ?? DateTime.now();
  final dateFormat = DateFormat('yyyy/MM/dd');
  final issuedLabel = DateFormat('yyyy/MM/dd HH:mm').format(issuedAt);
  final pdf = pw.Document(
    title: 'كشف حساب $customer',
    author: businessName ?? 'مُثبَت',
    creator: 'مُثبَت',
  );
  final statements = statement.combinedStatements.isEmpty
      ? [statement]
      : statement.combinedStatements;
  for (final item in statements) {
    if (item.localEntries.any(
      (e) =>
          e['currency_code'] != item.currencyCode ||
          e['business_customer_id'] != item.businessCustomerId,
    )) {
      throw StateError('الكشف يحتوي عملية لحساب أو عملة مختلفة');
    }
  }

  // Exact grouped text built from integer minor units: at least two
  // decimals, and never a stored non-zero digit dropped, so three- and
  // four-decimal amounts print exactly as recorded.
  String amount(Money value) => formatStatementAmount(value);
  String signed(Money value) => value.minorUnits < 0
      ? '${amount(Money.fromMinorUnits(-value.minorUnits))} له'
      : amount(value);
  Money money(Object? value) => Money.fromNum((value as num?) ?? 0);
  String entryDate(Object? iso) {
    final parsed = DateTime.tryParse(iso?.toString() ?? '');
    return parsed == null ? '' : dateFormat.format(parsed.toLocal());
  }

  for (final item in statements) {
    final opening = money(item.openingBalance);
    final closing = money(item.closingBalance);
    final from = dateFormat.format(StatementPeriod.firstDayOf(item.periodFrom));
    final to = dateFormat.format(StatementPeriod.lastDayOf(item.periodTo));
    var running = opening;
    var hasUnsynced = false;
    final rows = <List<String>>[];
    for (final e in item.localEntries) {
      final value = money(e['amount']);
      final credit = e['direction'] == 'credit';
      running = credit ? running - value : running + value;
      final unsynced = (e['sync_status'] as String? ?? 'synced') != 'synced';
      hasUnsynced = hasUnsynced || unsynced;
      final notes = [
        if (e['entry_type'] == 'reversal') 'قيد عكسي',
        if (e['is_reversed'] == 1 || e['is_reversed'] == true) 'معكوس',
        if (unsynced) 'لم يُرسل بعد',
      ];
      final description = pdfSafe(e['description']?.toString().trim() ?? '');
      final entryId = e['id']?.toString() ?? '';
      final items = itemsByEntryId[entryId] ?? const [];
      final itemLines = items
          .map(
            (it) =>
                '• ${pdfSafe(it.itemName)}: ${LedgerEntryItemModel.formatTrimmedDecimal(it.quantity, 3)}'
                '${it.unit != null ? ' ${it.unit}' : ''} × ${amount(Money.fromNum(it.unitPrice))} = ${amount(Money.fromNum(it.lineTotal))}',
          )
          .join('\n');
      final mainText = [
        description,
        if (notes.isNotEmpty) '(${notes.join('، ')})',
      ].where((part) => part.isNotEmpty).join(' ');
      rows.add([
        signed(running),
        credit ? amount(value) : '',
        credit ? '' : amount(value),
        itemLines.isEmpty ? mainText : '$mainText\n$itemLines',
        entryDate(e['occurred_at']),
      ]);
    }

    pw.Widget summaryCell(String label, String value) => pw.Expanded(
      child: pw.Container(
        padding: const pw.EdgeInsets.all(6),
        decoration: pw.BoxDecoration(
          border: pw.Border.all(color: PdfColors.grey400, width: 0.5),
        ),
        child: pw.Column(
          children: [
            pw.Text(
              label,
              style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700),
            ),
            pw.SizedBox(height: 2),
            pw.Text(value, style: const pw.TextStyle(fontSize: 10)),
          ],
        ),
      ),
    );

    pdf.addPage(
      pw.MultiPage(
        // Roughly 35 rows fit a page; the margin keeps headers and notes.
        maxPages: (item.localEntries.length ~/ 20) + 10,
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.fromLTRB(28, 28, 28, 36),
        theme: pw.ThemeData.withFont(base: font, bold: font),
        textDirection: pw.TextDirection.rtl,
        header: (context) => pw.Container(
          padding: const pw.EdgeInsets.only(bottom: 6),
          margin: const pw.EdgeInsets.only(bottom: 8),
          decoration: const pw.BoxDecoration(
            border: pw.Border(
              bottom: pw.BorderSide(color: PdfColors.grey400, width: 0.5),
            ),
          ),
          child: pw.Row(
            mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
            children: [
              pw.Text(
                businessName ?? 'كشف حساب',
                style: const pw.TextStyle(fontSize: 11),
              ),
              pw.Text(
                '$customer • ${item.currencyCode}',
                style: const pw.TextStyle(
                  fontSize: 9,
                  color: PdfColors.grey700,
                ),
              ),
            ],
          ),
        ),
        footer: (context) => pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Text(
              'نسخة من بيانات الجهاز • ليست نسخة موثقة من الخادم',
              style: const pw.TextStyle(fontSize: 7, color: PdfColors.grey600),
            ),
            pw.Text(
              'صفحة ${context.pageNumber} من ${context.pagesCount}',
              style: const pw.TextStyle(fontSize: 7, color: PdfColors.grey600),
            ),
            pw.Text(
              'أُنشئ $issuedLabel',
              style: const pw.TextStyle(fontSize: 7, color: PdfColors.grey600),
            ),
          ],
        ),
        build: (_) => [
          pw.Text(
            'كشف حساب • $customer',
            style: const pw.TextStyle(fontSize: 18),
          ),
          pw.SizedBox(height: 4),
          pw.Text('العملة: ${item.currencyCode} • الفترة: من $from إلى $to'),
          pw.SizedBox(height: 10),
          pw.Row(
            children: [
              summaryCell('رصيد البداية', signed(opening)),
              summaryCell('عليه (مدين)', amount(money(item.totalDebits))),
              summaryCell('له (دائن)', amount(money(item.totalCredits))),
              summaryCell(
                closing.minorUnits < 0 ? 'رصيد دائن للعميل' : 'الرصيد المستحق',
                amount(
                  closing.minorUnits < 0
                      ? Money.fromMinorUnits(-closing.minorUnits)
                      : closing,
                ),
              ),
            ],
          ),
          pw.SizedBox(height: 12),
          if (rows.isEmpty) pw.Text('لا توجد حركات خلال الفترة المحددة.'),
          if (rows.isNotEmpty)
            pw.TableHelper.fromTextArray(
              headers: ['الرصيد', 'له', 'عليه', 'البيان', 'التاريخ'],
              data: rows,
              headerStyle: const pw.TextStyle(fontSize: 9),
              cellStyle: const pw.TextStyle(fontSize: 8.5),
              headerDecoration: const pw.BoxDecoration(
                color: PdfColors.grey200,
              ),
              columnWidths: {
                0: const pw.FlexColumnWidth(1.4),
                1: const pw.FlexColumnWidth(1.2),
                2: const pw.FlexColumnWidth(1.2),
                3: const pw.FlexColumnWidth(3.2),
                4: const pw.FlexColumnWidth(1.3),
              },
              cellAlignments: {
                0: pw.Alignment.centerLeft,
                1: pw.Alignment.centerLeft,
                2: pw.Alignment.centerLeft,
                3: pw.Alignment.centerRight,
                4: pw.Alignment.center,
              },
            ),
          if (rows.isNotEmpty)
            pw.Padding(
              padding: const pw.EdgeInsets.only(top: 6),
              child: pw.Text(
                'رصيد النهاية: ${signed(closing)}',
                style: const pw.TextStyle(fontSize: 10),
              ),
            ),
          if (hasUnsynced)
            pw.Padding(
              padding: const pw.EdgeInsets.only(top: 8),
              child: pw.Text(
                '«لم يُرسل بعد»: عملية محفوظة على هذا الجهاز ولم تصل إلى الخادم؛ '
                'قد تتغير إن رفضها الخادم.',
                style: const pw.TextStyle(
                  fontSize: 8,
                  color: PdfColors.grey700,
                ),
              ),
            ),
        ],
      ),
    );
  }
  return pdf.save();
}

/// Grouped decimal text of [value] with at least [minDecimals] places that
/// keeps every non-zero stored digit (up to [Money.scale]).
String formatStatementAmount(Money value, {int minDecimals = 2}) {
  final text = value.toDecimalString();
  final negative = text.startsWith('-');
  final parts = (negative ? text.substring(1) : text).split('.');
  var fraction = parts.length > 1 ? parts[1] : '';
  while (fraction.length > minDecimals && fraction.endsWith('0')) {
    fraction = fraction.substring(0, fraction.length - 1);
  }
  final whole = parts.first.replaceAllMapped(
    RegExp(r'\B(?=(\d{3})+(?!\d))'),
    (_) => ',',
  );
  return '${negative ? '-' : ''}$whole${fraction.isEmpty ? '' : '.$fraction'}';
}
