import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../app/theme/app_colors.dart';
import '../../app/theme/app_decorations.dart';
import '../../app/theme/app_icons.dart';
import '../../app/theme/app_scale.dart';
import '../../app/theme/app_typography.dart';
import '../../core/finance/currency_info.dart';
import '../../core/finance/money.dart';
import '../../shared/widgets/account_components.dart';
import '../../shared/widgets/home_components.dart';
import '../../shared/widgets/report_components.dart';
import '../merchant/data/models/ledger_entry_model.dart';
import '../merchant/data/period_activity.dart';
import '../merchant/data/report_export.dart';
import '../merchant/presentation/widgets/report_export_sheet.dart';
import 'local_category_filter.dart';
import 'local_ledger_store.dart';

/// The notebook's financial report.
///
/// It is the merchant workspace's report: same layout, same period
/// calculation ([PeriodActivity]) and the same export, fed from the
/// notebook's own entries. Every figure is in one currency at a time.
class LocalReports extends StatefulWidget {
  const LocalReports({super.key, required this.document, this.onOpenCustomer});
  final JsonMap document;
  final ValueChanged<String>? onOpenCustomer;

  /// The notebook's entries as ledger rows, so the shared report code can
  /// read them. Reversed originals are marked like in the merchant ledger.
  static List<LedgerEntryModel> ledgerRows(JsonMap doc) {
    final entries = doc['entries'] as List;
    final reversed = {
      for (final e in entries)
        if (e['reverses'] != null) e['reverses'] as String,
    };
    return [
      for (final e in entries)
        LedgerEntryModel(
          id: e['id'] as String,
          businessId: 'device-notebook',
          businessCustomerId: e['customer_id'] as String,
          entryType: e['type'] as String,
          direction: e['direction'] as String,
          amount: Money.fromMinorUnits(e['minor'] as int).toDouble(),
          currencyCode: LocalLedgerStore.entryCurrency(doc, e),
          localCategoryLabel: e['category']?.toString(),
          description: e['description']?.toString() ?? '',
          occurredAt: e['occurred_at'] as String,
          clientRequestId: e['id'] as String,
          isReversed: reversed.contains(e['id']),
        ),
    ];
  }

  @override
  State<LocalReports> createState() => _LocalReportsState();
}

class _LocalReportsState extends State<LocalReports> {
  int days = 30;
  String? reportCurrency;

  @override
  Widget build(BuildContext context) {
    final doc = widget.document;
    final currencies = LocalLedgerStore.currenciesIn(doc);
    final currency = currencies.contains(reportCurrency)
        ? reportCurrency!
        : currencies.first;
    final now = DateTime.now();
    final rows = LocalReports.ledgerRows(doc);
    final report = PeriodActivity.calculate(
      rows,
      currency: currency,
      days: days,
      now: now,
    );
    final formatter = NumberFormat('#,##0.##', 'ar');
    final symbol = CurrencyCatalog.forCode(currency).symbol;
    String amount(int minor) =>
        '\u2066${formatter.format(Money.fromMinorUnits(minor).toDouble())}\u2069 $symbol';
    final date = DateFormat('yyyy/MM/dd', 'ar');
    final ratio = report.paymentRatio;
    final customers = List<Map>.from(doc['customers'] as List);

    // Current balances in the selected currency, independent of the period.
    final balances = <(Map, int)>[
      for (final c in customers)
        (
          c,
          LocalLedgerStore.balance(doc, c['id'] as String, currency: currency),
        ),
    ];
    final topDebtors = balances.where((b) => b.$2 > 0).toList()
      ..sort((a, b) => b.$2.compareTo(a.$2));

    ReportExportData exportData() => ReportExportData(
      businessName: (doc['name'] ?? '').toString().trim().isEmpty
          ? 'دفتري'
          : doc['name'].toString(),
      currency: currency,
      days: days,
      now: now,
      ledgerEntries: rows,
      balances: [
        for (final b in balances)
          if (b.$2 != 0)
            (b.$1['name'].toString(), Money.fromMinorUnits(b.$2).toDouble()),
      ]..sort((x, y) => y.$2.compareTo(x.$2)),
      customerNames: {
        for (final c in customers) c['id'] as String: c['name'].toString(),
      },
    );

    // Period totals per category, from the same rows as the figures above.
    final categories = <String, List<int>>{};
    for (final row in rows) {
      if (row.currencyCode != currency || row.isReversed) continue;
      final at = DateTime.tryParse(row.occurredAt)?.toLocal();
      if (at == null || at.isBefore(report.start) || at.isAfter(now)) continue;
      final slot = const ['debt', 'payment', 'discount'].indexOf(row.entryType);
      if (slot < 0) continue;
      final label = ledgerCategory({'category': row.localCategoryLabel});
      categories.putIfAbsent(label, () => [0, 0, 0])[slot] += Money.fromNum(
        row.amount,
      ).minorUnits;
    }
    final sortedCategories = categories.entries.toList()
      ..sort(
        (a, b) => b.value
            .fold<int>(0, (v, n) => v + n)
            .compareTo(a.value.fold<int>(0, (v, n) => v + n)),
      );

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'التحليلات المالية',
                  style: AppTypography.titleLarge(),
                ),
              ),
              FilledButton.icon(
                onPressed: () => ReportExportSheet.show(context, exportData()),
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, 42),
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                ),
                icon: const Icon(Icons.ios_share_rounded, size: 18),
                label: const Text('تصدير'),
              ),
            ],
          ),
          const SizedBox(height: 14),
          // Filters: one card, each row labelled.
          Container(
            padding: const EdgeInsets.all(AppSpace.md),
            decoration: BoxDecoration(
              color: AppColors.white,
              borderRadius: AppDecorations.roundedMedium,
              border: Border.all(color: AppColors.borderLight),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('الفترة', style: AppTypography.caption()),
                const SizedBox(height: 6),
                SegmentedPills<int>(
                  options: const [(7, 'أسبوع'), (30, 'شهر'), (365, 'سنة')],
                  selected: days,
                  onSelected: (d) => setState(() => days = d),
                ),
                if (currencies.length > 1) ...[
                  const SizedBox(height: 12),
                  Text('العملة', style: AppTypography.caption()),
                  const SizedBox(height: 6),
                  SegmentedPills<String>(
                    options: [
                      for (final code in currencies)
                        (code, CurrencyCatalog.forCode(code).name),
                    ],
                    selected: currency,
                    onSelected: (code) => setState(() => reportCurrency = code),
                  ),
                ],
                const SizedBox(height: 10),
                Row(
                  children: [
                    const Icon(
                      Icons.date_range_outlined,
                      size: 16,
                      color: AppColors.textMuted,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      '${date.format(report.start)} – ${date.format(now)}',
                      style: AppTypography.caption(),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          BalanceHeroCarousel(
            key: ValueKey('report-$currency-$days'),
            inset: false,
            title: 'صافي حركة الفترة',
            icon: Icons.insights_outlined,
            pages: [
              BalanceHeroPage(
                currencyCode: currency,
                label: 'المدين ناقص الدائن، بما فيه قيود العكس',
                amount: Money.fromMinorUnits(report.net).toDouble(),
                stats: [
                  ('القيود', '${report.count}'),
                  (
                    'التحصيل',
                    ratio == null
                        ? '—'
                        : '${NumberFormat('0.#', 'ar').format(ratio)}%',
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 12),
          ReportMetrics([
            (
              'ديون مسجلة',
              amount(report.issued),
              AppIcons.debt,
              AppColors.debtRed,
            ),
            (
              'دفعات مستلمة',
              amount(report.paid),
              AppIcons.payment,
              AppColors.paymentGreen,
            ),
            (
              'خصومات ممنوحة',
              amount(report.discounts),
              Icons.discount_outlined,
              AppColors.warning,
            ),
            (
              'الدفعات مقابل الديون الجديدة',
              ratio == null
                  ? 'لا ديون جديدة'
                  : '${NumberFormat('0.#', 'ar').format(ratio)}%',
              Icons.percent_rounded,
              AppColors.primary,
            ),
          ]),
          const SizedBox(height: 10),
          Text(
            'تستبعد المؤشرات القيود المعكوسة. قد تتجاوز النسبة 100٪ إذا شملت الدفعات ديونًا سابقة.',
            style: AppTypography.caption(),
          ),
          const SizedBox(height: 14),
          AnalyticsCard(
            title: 'حركة المدين والدائن',
            subtitle:
                'بعملة ${CurrencyCatalog.forCode(currency).name} • تشمل التسويات والعكس',
            child: MovementColumnsChart(
              key: ValueKey('chart-$currency-$days'),
              format: (v) => formatter.format(v / Money.factor),
              rows: [
                for (final b in report.buckets)
                  (
                    days == 7
                        ? DateFormat('EEEE d/M', 'ar').format(b.start)
                        : days == 365
                        ? DateFormat('MMMM yyyy', 'ar').format(b.start)
                        : '${date.format(b.start)} – ${date.format(b.end.subtract(const Duration(microseconds: 1)))}',
                    days == 7
                        ? DateFormat('EEE', 'ar').format(b.start)
                        : days == 365
                        ? DateFormat('MMM', 'ar').format(b.start)
                        : DateFormat('d/M').format(b.start),
                    b.debit,
                    b.credit,
                  ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          AnalyticsCard(
            title: 'أعلى العملاء مديونية',
            subtitle: 'الرصيد الحالي مستقل عن نطاق الفترة',
            child: TopDebtorsList(
              items: [
                for (final (customer, minor) in topDebtors)
                  (
                    customer['name'].toString(),
                    amount(minor),
                    Money.fromMinorUnits(minor).toDouble(),
                    widget.onOpenCustomer == null
                        ? null
                        : () =>
                              widget.onOpenCustomer!(customer['id'] as String),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          AnalyticsCard(
            title: 'العمليات حسب التصنيف',
            subtitle:
                'إجماليات الفترة • بعملة ${CurrencyCatalog.forCode(currency).name}',
            child: sortedCategories.isEmpty
                ? const Padding(
                    padding: EdgeInsets.symmetric(vertical: 18),
                    child: Center(child: Text('لا توجد عمليات في هذه الفترة')),
                  )
                : Column(
                    children: [
                      for (final c in sortedCategories)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 7),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: Text(
                                  c.key,
                                  style: AppTypography.titleSmall(),
                                ),
                              ),
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  for (final (label, value, color) in [
                                    ('ديون', c.value[0], AppColors.debtRed),
                                    (
                                      'دفعات',
                                      c.value[1],
                                      AppColors.paymentGreen,
                                    ),
                                    ('خصومات', c.value[2], AppColors.warning),
                                  ])
                                    if (value > 0)
                                      Text(
                                        '$label  ${amount(value)}',
                                        style: AppTypography.caption(
                                          color: color,
                                        ).copyWith(fontWeight: FontWeight.w600),
                                      ),
                                ],
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
          ),
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}
