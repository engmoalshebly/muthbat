import 'package:flutter/services.dart';
import 'package:muthbat/core/finance/currency_info.dart';
import 'package:muthbat/core/finance/money.dart';
import 'package:muthbat/core/pdf/official_document.dart';
import 'package:muthbat/core/pdf/pdf_text.dart';
import '../../merchant/data/models/ledger_entry_item_model.dart';
import 'models/customer_summary_model.dart';

/// Exports a single account/currency. Complete exports require a server snapshot.
Future<Uint8List> customerLedgerPdf({
  required CustomerBusinessSummary summary,
  required List<Map<String, dynamic>> entries,
  required String updatedAt,
  bool isComplete = false,
  Map<String, List<LedgerEntryItemModel>> itemsByEntryId = const {},
  DateTime? generatedAt,
}) async {
  if (entries.isEmpty) throw ArgumentError('لا توجد حركات محمّلة للتصدير');
  if (entries.any(
    (e) =>
        e['business_customer_id'] != summary.businessCustomerId ||
        e['currency_code'] != summary.currencyCode,
  )) {
    throw ArgumentError('لا يمكن خلط حسابات البقالات أو العملات في هذا الكشف');
  }
  const labels = {
    'opening_balance': 'رصيد افتتاحي',
    'debt': 'دين',
    'payment': 'دفعة',
    'discount': 'خصم',
    'reversal': 'عكس',
  };
  final businessName = pdfSafe(summary.businessName);
  final currency = CurrencyCatalog.forCode(summary.currencyCode);
  final doc = await OfficialDocument.create(
    title: 'كشف حركات الحساب • $businessName',
    author: businessName,
  );
  String amount(num value) => documentAmountOf(value);

  var debits = Money.fromMinorUnits(0);
  var credits = Money.fromMinorUnits(0);
  final rows = <List<DocumentCell>>[];
  for (final e in entries) {
    final entry = CustomerPendingEntry.fromMap(e);
    final parsed = DateTime.tryParse(entry.occurredAt)?.toLocal();
    final date = parsed == null
        ? '-'
        : OfficialDocument.dateFormat.format(parsed);
    final reversed = e['is_reversed'] == true || e['is_reversed'] == 1;
    final disputed = e['dispute_status'] == 'open';
    final (status, statusTone) = reversed
        ? ('معكوسة', DocumentTone.muted)
        : disputed
        ? ('اعتراض مفتوح', DocumentTone.debt)
        : ('مسجلة', DocumentTone.brand);
    final credit = entry.direction == 'credit';
    final value = Money.fromNum(entry.amount);
    if (credit) {
      credits += value;
    } else {
      debits += value;
    }
    final items = itemsByEntryId[e['id']?.toString() ?? ''] ?? const [];
    final itemLines = items
        .map(
          (it) =>
              '${pdfSafe(it.itemName)}: ${LedgerEntryItemModel.formatTrimmedDecimal(it.quantity, 3)}'
              '${it.unit != null ? ' ${it.unit}' : ''} × ${amount(it.unitPrice)} = ${amount(it.lineTotal)}',
        )
        .join('\n');
    final description = pdfSafe(entry.description.trim());
    rows.add([
      DocumentCell(date),
      DocumentCell(
        labels[entry.entryType] ?? entry.entryType,
        tone: reversed ? DocumentTone.muted : DocumentTone.neutral,
        bold: true,
      ),
      DocumentCell(
        description.isEmpty ? '—' : description,
        tone: reversed ? DocumentTone.muted : DocumentTone.neutral,
        detail: itemLines,
      ),
      DocumentCell(
        credit ? '' : amount(entry.amount),
        tone: reversed ? DocumentTone.muted : DocumentTone.debt,
      ),
      DocumentCell(
        credit ? amount(entry.amount) : '',
        tone: reversed ? DocumentTone.muted : DocumentTone.credit,
      ),
      DocumentCell(status, tone: statusTone),
    ]);
  }

  final balance = summary.currentBalance;
  doc.addPage(
    maxPages: entries.length + 10,
    issuer: businessName,
    issuerDetail: 'حسابك لدى المتجر',
    title: 'كشف حركات الحساب',
    subtitle: isComplete
        ? 'يشمل جميع حركات الحساب بهذه العملة حتى وقت اللقطة.'
        : 'الحركات المحمّلة فقط؛ قد توجد حركات أخرى لم تُحمّل أو تغيّرت بعد التحديث.',
    info: [
      DocumentInfo('المتجر', businessName, flex: 2),
      DocumentInfo('العملة', '${currency.name} (${summary.currencyCode})'),
      DocumentInfo('آخر تحديث للبيانات', updatedAt, flex: 2),
      DocumentInfo('عدد الحركات', '${entries.length}'),
    ],
    notice:
        '${isComplete ? 'كشف كامل حتى وقت اللقطة' : 'الحركات المحمّلة فقط'} • ليس إقرارًا بالدين',
    issuedAt: generatedAt ?? DateTime.now(),
    runningTitle: summary.currencyCode,
    body: [
      doc.figures([
        DocumentFigure(
          'إجمالي عليه (مدين)',
          documentAmount(debits),
          tone: DocumentTone.debt,
        ),
        DocumentFigure(
          'إجمالي له (دائن)',
          documentAmount(credits),
          tone: DocumentTone.credit,
        ),
        DocumentFigure(
          balance > 0
              ? 'الرصيد المستحق عليك'
              : balance < 0
              ? 'رصيد لصالحك'
              : 'الرصيد',
          amount(balance.abs()),
          tone: balance > 0
              ? DocumentTone.debt
              : balance < 0
              ? DocumentTone.credit
              : DocumentTone.brand,
        ),
      ]),
      doc.section('الحركات', trailing: 'المبالغ بـ${currency.name}'),
      doc.table(
        columns: const [
          DocumentColumn('التاريخ', flex: 1.2, center: true),
          DocumentColumn('النوع', flex: .8),
          DocumentColumn('البيان', flex: 2.6),
          DocumentColumn('عليه (مدين)', flex: 1.2, numeric: true),
          DocumentColumn('له (دائن)', flex: 1.2, numeric: true),
          DocumentColumn('الحالة', flex: 1.1, center: true),
        ],
        rows: rows,
        total: [
          const DocumentCell(''),
          const DocumentCell(''),
          const DocumentCell('الإجمالي'),
          DocumentCell(documentAmount(debits), tone: DocumentTone.debt),
          DocumentCell(documentAmount(credits), tone: DocumentTone.credit),
          const DocumentCell(''),
        ],
      ),
      doc.balance(
        label: balance > 0
            ? 'الرصيد المستحق عليك'
            : balance < 0
            ? 'رصيد لصالحك لدى المتجر'
            : 'الحساب مسدد بالكامل',
        value: amount(balance.abs()),
        unit: currency.symbol,
        tone: balance > 0
            ? DocumentTone.debt
            : balance < 0
            ? DocumentTone.credit
            : DocumentTone.brand,
        caption: 'الرصيد الحالي للحساب كما في آخر تحديث للبيانات',
      ),
      doc.note(
        'الحركات المعكوسة تبقى ظاهرة للأمانة ويقابلها قيد عكس، '
        'والاعتراض المفتوح لم يُحسم بعد.',
      ),
    ],
  );
  return doc.save();
}
