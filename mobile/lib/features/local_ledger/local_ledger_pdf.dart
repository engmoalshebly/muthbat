import 'package:flutter/services.dart';
import 'package:muthbat/core/finance/currency_info.dart';
import 'package:muthbat/core/finance/money.dart';
import 'package:muthbat/core/pdf/official_document.dart';
import 'package:muthbat/core/pdf/pdf_text.dart';
import 'local_ledger_store.dart';

Future<Uint8List> localLedgerPdf(
  JsonMap doc,
  JsonMap customer, {
  DateTime? generatedAt,
}) async {
  final notebook = pdfSafe(doc['name']?.toString() ?? 'دفتري');
  final customerName = pdfSafe(customer['name']?.toString() ?? '');
  final phone = (customer['phone'] ?? '').toString().trim();
  final pdf = await OfficialDocument.create(
    title: 'كشف حساب $customerName',
    author: notebook,
  );
  String amount(int minor) => documentAmount(Money.fromMinorUnits(minor));
  String signed(int minor) =>
      minor < 0 ? '${amount(-minor)} له' : amount(minor);

  final own = LocalLedgerStore.chronological(
    doc['entries'] as List,
  ).where((e) => e['customer_id'] == customer['id']).toList();
  final notebookCurrency = doc['currency']?.toString() ?? '';
  // One page per currency: balances in different currencies never mix.
  final codes =
      {for (final e in own) LocalLedgerStore.entryCurrency(doc, e)}.toList()
        ..sort((a, b) {
          int rank(String c) => c == notebookCurrency
              ? -1
              : LocalLedgerStore.supportedCurrencies.indexOf(c);
          return rank(a).compareTo(rank(b));
        });
  if (codes.isEmpty) codes.add(notebookCurrency);
  final multi = codes.length > 1;
  for (final currencyCode in codes) {
    final currency = CurrencyCatalog.forCode(currencyCode);
    var running = 0;
    int debits = 0, credits = 0;
    final rows = <List<DocumentCell>>[];
    for (final e in own) {
      if (LocalLedgerStore.entryCurrency(doc, e) != currencyCode) continue;
      final minor = e['minor'] as int;
      final debit = e['direction'] == 'debit';
      running += debit ? minor : -minor;
      if (debit) {
        debits += minor;
      } else {
        credits += minor;
      }
      final category = e['category']?.toString().trim() ?? '';
      final date = DateTime.tryParse(e['occurred_at']?.toString() ?? '');
      rows.add([
        DocumentCell('${rows.length + 1}', tone: DocumentTone.muted),
        DocumentCell(
          date == null
              ? ''
              : OfficialDocument.dateFormat.format(date.toLocal()),
        ),
        DocumentCell(
          LocalLedgerStore.labels[e['type']] ?? e['type']?.toString() ?? '',
          tone: debit ? DocumentTone.debt : DocumentTone.credit,
          bold: true,
        ),
        DocumentCell(
          pdfSafe(e['description']?.toString().trim() ?? '—'),
          detail: category.isEmpty ? 'غير مصنف' : category,
        ),
        DocumentCell(debit ? amount(minor) : '', tone: DocumentTone.debt),
        DocumentCell(debit ? '' : amount(minor), tone: DocumentTone.credit),
        DocumentCell(signed(running)),
      ]);
    }
    final (label, tone) = running > 0
        ? ('المتبقي على العميل', DocumentTone.debt)
        : running < 0
        ? ('رصيد مقدم للعميل', DocumentTone.credit)
        : ('الحساب مسدد بالكامل', DocumentTone.brand);

    pdf.addPage(
      issuer: notebook,
      issuerDetail: 'دفتر شخصي محفوظ على هذا الجهاز',
      title: multi ? 'كشف حساب عميل • ${currency.name}' : 'كشف حساب عميل',
      info: [
        DocumentInfo('العميل', customerName, flex: 2),
        if (phone.isNotEmpty) DocumentInfo('الهاتف', phone, ltr: true, flex: 2),
        DocumentInfo('العملة', '${currency.name} ($currencyCode)'),
        DocumentInfo('عدد الحركات', '${rows.length}'),
      ],
      notice: 'كشف محلي من دفتر الجهاز • لا يحمل تحققًا سحابيًا',
      issuedAt: generatedAt ?? DateTime.now(),
      runningTitle: customerName,
      body: [
        pdf.figures([
          DocumentFigure(
            'إجمالي المدين',
            amount(debits),
            tone: DocumentTone.debt,
          ),
          DocumentFigure(
            'إجمالي الدائن',
            amount(credits),
            tone: DocumentTone.credit,
          ),
          DocumentFigure(label, amount(running.abs()), tone: tone),
        ]),
        pdf.section('تفاصيل الحركات', trailing: 'من الأقدم إلى الأحدث'),
        pdf.table(
          columns: const [
            DocumentColumn('م', flex: .4, center: true),
            DocumentColumn('التاريخ', flex: 1.2, center: true),
            DocumentColumn('النوع', flex: .8),
            DocumentColumn('البيان والتصنيف', flex: 2.4),
            DocumentColumn('مدين', flex: 1.15, numeric: true),
            DocumentColumn('دائن', flex: 1.15, numeric: true),
            DocumentColumn('الرصيد', flex: 1.3, numeric: true),
          ],
          rows: rows,
          emptyText: 'لا توجد حركات مسجلة لهذا العميل.',
          total: rows.isEmpty
              ? null
              : [
                  const DocumentCell(''),
                  const DocumentCell(''),
                  const DocumentCell(''),
                  const DocumentCell('الإجمالي'),
                  DocumentCell(amount(debits), tone: DocumentTone.debt),
                  DocumentCell(amount(credits), tone: DocumentTone.credit),
                  DocumentCell(signed(running)),
                ],
        ),
        pdf.balance(
          label: label,
          value: amount(running.abs()),
          unit: currency.symbol,
          tone: tone,
          caption: 'المدين والدائن يشملان التسويات وعكس القيود',
        ),
      ],
    );
  }
  return pdf.save();
}
