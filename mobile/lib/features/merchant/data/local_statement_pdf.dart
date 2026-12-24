import 'package:flutter/services.dart';
import '../../../core/formatting/entry_description.dart';
import 'package:muthbat/core/finance/currency_info.dart';
import 'package:muthbat/core/pdf/official_document.dart';
import 'package:muthbat/core/pdf/pdf_text.dart';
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
  final issuedAt = generatedAt ?? DateTime.now();
  final dateFormat = OfficialDocument.dateFormat;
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
  final doc = await OfficialDocument.create(
    title: 'كشف حساب $customer',
    author: businessName,
  );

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

  const columns = [
    DocumentColumn('التاريخ', flex: 1.25, center: true),
    DocumentColumn('البيان', flex: 3.3),
    DocumentColumn('عليه (مدين)', flex: 1.3, numeric: true),
    DocumentColumn('له (دائن)', flex: 1.3, numeric: true),
    DocumentColumn('الرصيد', flex: 1.45, numeric: true),
  ];

  for (final item in statements) {
    final opening = money(item.openingBalance);
    final closing = money(item.closingBalance);
    final from = dateFormat.format(StatementPeriod.firstDayOf(item.periodFrom));
    final to = dateFormat.format(StatementPeriod.lastDayOf(item.periodTo));
    final currency = CurrencyCatalog.forCode(item.currencyCode);
    var running = opening;
    var hasUnsynced = false;
    final rows = <List<DocumentCell>>[
      [
        DocumentCell(from, tone: DocumentTone.muted),
        const DocumentCell('رصيد أول المدة', bold: true),
        const DocumentCell(''),
        const DocumentCell(''),
        DocumentCell(signed(opening), bold: true),
      ],
    ];
    for (final e in item.localEntries) {
      final value = money(e['amount']);
      final credit = e['direction'] == 'credit';
      running = credit ? running - value : running + value;
      final unsynced = (e['sync_status'] as String? ?? 'synced') != 'synced';
      hasUnsynced = hasUnsynced || unsynced;
      final reversed = e['is_reversed'] == 1 || e['is_reversed'] == true;
      final notes = [
        if (e['entry_type'] == 'reversal') 'قيد عكسي',
        if (reversed) 'معكوس',
        if (unsynced) 'لم يُرسل بعد',
      ];
      final description = pdfSafe(
        readableEntryDescription(e['description']).trim(),
      );
      final entryId = e['id']?.toString() ?? '';
      final items = itemsByEntryId[entryId] ?? const [];
      final detail = [
        if (notes.isNotEmpty) notes.join(' • '),
        for (final it in items)
          '${pdfSafe(it.itemName)}: ${LedgerEntryItemModel.formatTrimmedDecimal(it.quantity, 3)}'
              '${it.unit != null ? ' ${it.unit}' : ''} × ${amount(Money.fromNum(it.unitPrice))} = ${amount(Money.fromNum(it.lineTotal))}',
      ].join('\n');
      final tone = reversed ? DocumentTone.muted : DocumentTone.neutral;
      rows.add([
        DocumentCell(entryDate(e['occurred_at'])),
        DocumentCell(
          description.isEmpty ? 'حركة مالية' : description,
          tone: tone,
          detail: detail,
        ),
        DocumentCell(
          credit ? '' : amount(value),
          tone: reversed ? DocumentTone.muted : DocumentTone.debt,
        ),
        DocumentCell(
          credit ? amount(value) : '',
          tone: reversed ? DocumentTone.muted : DocumentTone.credit,
        ),
        DocumentCell(signed(running)),
      ]);
    }
    final owed = closing.minorUnits >= 0;

    doc.addPage(
      // Roughly 35 rows fit a page; the margin keeps headers and notes.
      maxPages: (item.localEntries.length ~/ 20) + 10,
      issuer: businessName ?? 'مُثبَت',
      issuerDetail: 'كشف صادر من دفتر المتجر',
      title: 'كشف حساب عميل',
      subtitle: statements.length > 1
          ? 'الحساب بعملة ${currency.name} • ضمن كشف متعدد العملات'
          : null,
      info: [
        DocumentInfo('العميل', customer, flex: 2),
        DocumentInfo('العملة', '${currency.name} (${item.currencyCode})'),
        DocumentInfo('الفترة', 'من $from إلى $to', flex: 2),
        DocumentInfo('عدد الحركات', '${item.localEntries.length}'),
      ],
      notice: 'نسخة من بيانات الجهاز • ليست نسخة موثقة من الخادم',
      issuedAt: issuedAt,
      runningTitle: '$customer • ${item.currencyCode}',
      body: [
        doc.figures([
          DocumentFigure('رصيد أول المدة', signed(opening)),
          DocumentFigure(
            'إجمالي عليه (مدين)',
            amount(money(item.totalDebits)),
            tone: DocumentTone.debt,
          ),
          DocumentFigure(
            'إجمالي له (دائن)',
            amount(money(item.totalCredits)),
            tone: DocumentTone.credit,
          ),
          DocumentFigure(
            owed ? 'الرصيد المستحق' : 'رصيد دائن للعميل',
            amount(owed ? closing : Money.fromMinorUnits(-closing.minorUnits)),
            tone: owed ? DocumentTone.brand : DocumentTone.credit,
          ),
        ]),
        doc.section('تفاصيل الحركات', trailing: 'المبالغ بـ${currency.name}'),
        doc.table(
          columns: columns,
          rows: rows,
          total: rows.length == 1
              ? null
              : [
                  const DocumentCell(''),
                  const DocumentCell('الإجمالي ورصيد آخر المدة'),
                  DocumentCell(
                    amount(money(item.totalDebits)),
                    tone: DocumentTone.debt,
                  ),
                  DocumentCell(
                    amount(money(item.totalCredits)),
                    tone: DocumentTone.credit,
                  ),
                  DocumentCell(signed(closing)),
                ],
        ),
        if (item.localEntries.isEmpty)
          doc.note('لا توجد حركات خلال الفترة المحددة.'),
        doc.balance(
          label: owed
              ? (closing.minorUnits == 0
                    ? 'الحساب مسدد بالكامل'
                    : 'الرصيد المستحق على العميل')
              : 'رصيد دائن لصالح العميل',
          value: amount(
            owed ? closing : Money.fromMinorUnits(-closing.minorUnits),
          ),
          unit: currency.symbol,
          tone: owed
              ? (closing.minorUnits == 0
                    ? DocumentTone.brand
                    : DocumentTone.debt)
              : DocumentTone.credit,
          caption: 'رصيد النهاية: ${signed(closing)} • حتى $to',
        ),
        if (hasUnsynced)
          doc.note(
            '«لم يُرسل بعد»: عملية محفوظة على هذا الجهاز ولم تصل إلى الخادم؛ '
            'قد تتغير إن رفضها الخادم.',
          ),
      ],
    );
  }
  return doc.save();
}

/// Grouped decimal text of [value] with at least [minDecimals] places that
/// keeps every non-zero stored digit (up to [Money.scale]).
String formatStatementAmount(Money value, {int minDecimals = 2}) =>
    documentAmount(value, minDecimals: minDecimals);
