import 'package:muthbat/app/theme/app_decorations.dart';
import 'package:muthbat/app/theme/app_scale.dart';
import 'package:flutter/material.dart';
import '../../app/theme/app_colors.dart';
import 'local_ledger_store.dart';
import 'local_palette.dart';
import 'local_category_filter.dart';
import '../../app/theme/app_icons.dart';
import '../../app/theme/app_typography.dart';
import '../../core/finance/money.dart';
import '../../shared/widgets/customer_balance_row.dart';
import '../../shared/widgets/home_components.dart';

/// Local-only directory: filtering never changes the stored ledger.
class LocalDirectory extends StatefulWidget {
  const LocalDirectory({
    super.key,
    required this.document,
    required this.onOpen,
    required this.onReverse,
    required this.onPdf,
    this.customerId,
    this.busy = false,
    this.onEntry,
    this.onAddCustomer,
  });
  final JsonMap document;
  final String? customerId;
  final bool busy;
  final ValueChanged<String> onOpen;
  final ValueChanged<JsonMap> onReverse;
  final VoidCallback onPdf;

  /// Opens the entry form for a customer with a type (debt / payment).
  final void Function(String customerId, String type)? onEntry;
  final VoidCallback? onAddCustomer;
  @override
  State<LocalDirectory> createState() => _LocalDirectoryState();
}

class _LocalDirectoryState extends State<LocalDirectory> {
  String query = '';
  String? category;
  int filter = 0;
  bool largestFirst = false;
  String? expandedMovement;
  final search = TextEditingController();

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  /// Positive when the customer owes in any currency, negative when they
  /// only hold credit, zero when every currency is settled.
  static int customerState(Map<String, int> balances) =>
      balances.values.any((v) => v > 0)
      ? 1
      : balances.values.any((v) => v < 0)
      ? -1
      : 0;

  Widget badge(String text, Color color) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
    decoration: BoxDecoration(
      color: color.withValues(alpha: .08),
      borderRadius: BorderRadius.circular(AppDecorations.radiusSmall),
    ),
    child: Text(
      text,
      style: TextStyle(
        color: color,
        fontSize: AppTypeSize.detail,
        fontWeight: FontWeight.w500,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final d = widget.document;
    final detail = widget.customerId != null;
    final entries = LocalLedgerStore.chronological(d['entries'] as List);
    final notebookCurrency = d['currency'].toString();
    // Balances are kept per customer and per currency; currencies never mix.
    final balances = <String, Map<String, int>>{};
    final counts = <String, int>{};
    final reversed = <String>{};
    for (final e in entries) {
      final id = e['customer_id'] as String;
      final code = LocalLedgerStore.entryCurrency(d, e);
      final perCurrency = balances.putIfAbsent(id, () => <String, int>{});
      perCurrency[code] =
          (perCurrency[code] ?? 0) +
          (e['direction'] == 'debit'
              ? e['minor'] as int
              : -(e['minor'] as int));
      counts[id] = (counts[id] ?? 0) + 1;
      if (e['reverses'] != null) reversed.add(e['reverses'] as String);
    }
    final customers =
        (d['customers'] as List).where((c) {
          final balance = balances[c['id']] ?? const <String, int>{};
          return LocalLedgerStore.matchesCustomer(c, query) &&
              (filter == 0 ||
                  filter == 1 && balance.values.any((v) => v > 0) ||
                  filter == 2 && balance.values.every((v) => v == 0) ||
                  filter == 3 && balance.values.any((v) => v < 0));
        }).toList()..sort(
          (a, b) => largestFirst
              ? (balances[b['id']]?[notebookCurrency] ?? 0).compareTo(
                  balances[a['id']]?[notebookCurrency] ?? 0,
                )
              : a['name'].toString().compareTo(b['name'].toString()),
        );
    final movements = entries
        .where(
          (e) =>
              e['customer_id'] == widget.customerId &&
              (category == null || ledgerCategory(e) == category) &&
              (filter == 0 ||
                  filter == 1 && e['type'] == 'debt' ||
                  filter == 2 && e['type'] == 'payment' ||
                  filter == 3 &&
                      (e['type'] == 'discount' || e['type'] == 'reversal')),
        )
        .toList()
        .reversed
        .toList();
    final accountBalances = Map.fromEntries(
      (balances[widget.customerId] ?? const <String, int>{}).entries.where(
        (b) => b.value != 0,
      ),
    );
    final balance = customerState(accountBalances);
    final accountEntries = entries
        .where((e) => e['customer_id'] == widget.customerId)
        .toList();
    final statusColor = AppColors.customerStatusColor(balance);
    final labels = detail
        ? ['الكل', 'ديون', 'دفعات', 'تسويات']
        : ['الكل', 'عليهم رصيد', 'مسددون', 'لهم رصيد'];
    final count = detail ? movements.length : customers.length;
    return CustomScrollView(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (detail)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      color: statusColor,
                      borderRadius: BorderRadius.circular(
                        AppDecorations.radiusMedium,
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(7),
                              decoration: BoxDecoration(
                                color: AppColors.white.withValues(alpha: .15),
                                borderRadius: BorderRadius.circular(
                                  AppDecorations.radiusControl,
                                ),
                              ),
                              child: Icon(
                                balance == 0 ? AppIcons.check : AppIcons.wallet,
                                size: 17,
                                color: AppColors.white,
                              ),
                            ),
                            const SizedBox(width: 9),
                            Expanded(
                              child: Text(
                                balance > 0
                                    ? 'العميل مديون • المتبقي عليه'
                                    : balance < 0
                                    ? 'للعميل رصيد مقدم'
                                    : accountEntries.isEmpty
                                    ? 'لا توجد عمليات'
                                    : 'الحساب مسدد',
                                style: const TextStyle(
                                  fontSize: AppTypeSize.label,
                                  fontWeight: FontWeight.w500,
                                  color: AppColors.white,
                                ),
                              ),
                            ),
                            TextButton.icon(
                              onPressed: widget.busy ? null : widget.onPdf,
                              style: TextButton.styleFrom(
                                foregroundColor: AppColors.white,
                                backgroundColor: AppColors.white.withValues(
                                  alpha: .15,
                                ),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 9,
                                  vertical: 6,
                                ),
                                minimumSize: const Size(0, 36),
                              ),
                              icon: const Icon(
                                AppIcons.receipt,
                                size: 16,
                                color: AppColors.white,
                              ),
                              label: const Text(
                                'عرض التقرير',
                                style: TextStyle(
                                  fontSize: AppTypeSize.caption,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        if (accountBalances.isEmpty)
                          Text(
                            LocalLedgerStore.display(0, notebookCurrency),
                            style: const TextStyle(
                              fontSize: AppTypeSize.amount,
                              height: 1.2,
                              fontWeight: FontWeight.w700,
                              color: AppColors.white,
                            ),
                          )
                        else
                          for (final b in accountBalances.entries)
                            Text(
                              [
                                // Name the side when the currencies disagree.
                                if (accountBalances.values.any((v) => v > 0) &&
                                    accountBalances.values.any((v) => v < 0))
                                  b.value > 0 ? 'عليه' : 'له',
                                LocalLedgerStore.display(b.value.abs(), b.key),
                              ].join(' '),
                              style: TextStyle(
                                fontSize: b.key == accountBalances.keys.first
                                    ? AppTypeSize.amount
                                    : AppTypeSize.section,
                                height: 1.25,
                                fontWeight: FontWeight.w700,
                                color: AppColors.white,
                              ),
                            ),
                        const SizedBox(height: 6),
                        Text(
                          '${accountEntries.length} عملية مسجلة',
                          style: const TextStyle(
                            fontSize: AppTypeSize.caption,
                            color: AppColors.textWhiteSecondary,
                          ),
                        ),
                      ],
                    ),
                  )
                else ...[
                  HomeSectionTitle(
                    'سجل العملاء',
                    inset: false,
                    action: widget.onAddCustomer == null
                        ? null
                        : FilledButton.tonalIcon(
                            onPressed: widget.busy
                                ? null
                                : widget.onAddCustomer,
                            icon: const Icon(
                              Icons.person_add_alt_1_rounded,
                              size: 17,
                            ),
                            label: const Text('عميل جديد'),
                            style: FilledButton.styleFrom(
                              minimumSize: const Size(0, 36),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                              ),
                              visualDensity: VisualDensity.compact,
                              textStyle: AppTypography.caption().copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: search,
                    onChanged: (v) => setState(() => query = v),
                    decoration: InputDecoration(
                      hintText: 'ابحث بالاسم أو رقم الجوال',
                      prefixIcon: const Icon(
                        Icons.search_rounded,
                        size: 20,
                        color: AppColors.textSecondary,
                      ),
                      suffixIcon: query.isEmpty
                          ? null
                          : IconButton(
                              tooltip: 'مسح البحث',
                              icon: const Icon(Icons.close_rounded, size: 18),
                              onPressed: () => setState(() {
                                search.clear();
                                query = '';
                              }),
                            ),
                      filled: true,
                      fillColor: AppColors.white,
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(vertical: 11),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(
                          AppDecorations.radiusControl,
                        ),
                        borderSide: const BorderSide(
                          color: AppColors.borderLight,
                        ),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(
                          AppDecorations.radiusControl,
                        ),
                        borderSide: const BorderSide(
                          color: AppColors.borderLight,
                        ),
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                if (detail) ...[
                  LocalCategoryFilter(
                    entries: accountEntries,
                    value: category,
                    onChanged: (v) => setState(() {
                      category = v;
                      expandedMovement = null;
                    }),
                  ),
                  const SizedBox(height: 10),
                ],
                SegmentedPills<int>(
                  options: [
                    for (var i = 0; i < labels.length; i++) (i, labels[i]),
                  ],
                  selected: filter,
                  selectedColor: detail
                      ? [
                          AppColors.primary,
                          AppColors.debt,
                          AppColors.payment,
                          AppColors.discount,
                        ][filter]
                      : AppColors.primary,
                  onSelected: (i) => setState(() => filter = i),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        detail
                            ? 'سجل الحركات · $count'
                            : query.trim().isEmpty
                            ? '$count عميل'
                            : '$count نتيجة',
                        style: AppTypography.caption(),
                      ),
                    ),
                    if (!detail)
                      TextButton.icon(
                        onPressed: () =>
                            setState(() => largestFirst = !largestFirst),
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          textStyle: AppTypography.caption().copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        icon: const Icon(Icons.swap_vert_rounded, size: 16),
                        label: Text(
                          largestFirst ? 'الأعلى مديونية' : 'حسب الاسم',
                        ),
                      ),
                  ],
                ),
                if (d['transfer_state'] != 'local')
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: Text(
                      'نسخة للقراءة • تابع حالة نقل الدفتر من الحساب',
                    ),
                  ),
              ],
            ),
          ),
        ),
        if (count == 0)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(AppSpace.section),
              child: Column(
                children: [
                  Container(
                    width: 72,
                    height: 72,
                    decoration: const BoxDecoration(
                      color: AppColors.primaryContainer,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      !detail && (d['customers'] as List).isEmpty
                          ? Icons.people_outline_rounded
                          : Icons.search_off_rounded,
                      size: 34,
                      color: AppColors.primary,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    !detail && (d['customers'] as List).isEmpty
                        ? 'لا يوجد عملاء بعد'
                        : 'لا توجد نتائج في هذه القائمة',
                    style: AppTypography.titleSmall(
                      color: AppColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    !detail && (d['customers'] as List).isEmpty
                        ? 'أضف أول عميل لتبدأ تسجيل الديون والدفعات.'
                        : 'جرّب تغيير البحث أو الفلتر',
                    style: AppTypography.caption(),
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
          ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 110),
          sliver: SliverList(
            delegate: SliverChildBuilderDelegate((context, index) {
              final item = detail ? movements[index] : customers[index];
              if (!detail) {
                final id = item['id'] as String;
                final perCurrency = balances[id] ?? const <String, int>{};
                int rank(String c) => c == notebookCurrency
                    ? -1
                    : LocalLedgerStore.supportedCurrencies.indexOf(c);
                final codes = perCurrency.keys.toList()
                  ..sort((a, b) => rank(a).compareTo(rank(b)));
                final canWrite = d['transfer_state'] == 'local';
                return Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: CustomerBalanceRow(
                    name: item['name'].toString(),
                    phone: item['phone']?.toString(),
                    balances: {
                      for (final code in codes)
                        code: Money.fromMinorUnits(
                          perCurrency[code]!,
                        ).toDouble(),
                    },
                    onTap: () => widget.onOpen(id),
                    onDebt: widget.onEntry == null || !canWrite
                        ? null
                        : () => widget.onEntry!(id, 'debt'),
                    onPayment: widget.onEntry == null || !canWrite
                        ? null
                        : () => widget.onEntry!(id, 'payment'),
                  ),
                );
              }
              final amount = item['minor'] as int;
              final undone = detail && reversed.contains(item['id']);
              final expanded = expandedMovement == item['id'];
              final color = detail
                  ? (undone
                        ? LocalPalette.secondaryText
                        : AppColors.transactionColor(item['type'].toString()))
                  : AppColors.balanceColor(amount);
              final name = detail
                  ? LocalLedgerStore.labels[item['type']] ?? 'عملية'
                  : item['name'] as String;
              final description = detail
                  ? item['description'].toString().trim()
                  : '${counts[item['id']] ?? 0} حركة مسجلة';
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Material(
                  color: AppColors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(
                      AppDecorations.radiusControl,
                    ),
                    side: const BorderSide(color: AppColors.borderSubtle),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () => setState(
                      () => expandedMovement = expanded ? null : item['id'],
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 9,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Container(
                                width: 32,
                                height: 32,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: color.withValues(alpha: .08),
                                  borderRadius: BorderRadius.circular(
                                    AppDecorations.radiusControl,
                                  ),
                                ),
                                child: detail
                                    ? Icon(
                                        AppIcons.transaction(
                                          item['type'].toString(),
                                        ),
                                        color: color,
                                        size: 17,
                                      )
                                    : Text(
                                        name.isEmpty
                                            ? '؟'
                                            : name.characters.first,
                                        style: const TextStyle(
                                          color: AppColors.primary,
                                          fontWeight: FontWeight.w700,
                                          fontSize: AppTypeSize.title,
                                        ),
                                      ),
                              ),
                              const SizedBox(width: 9),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: AppTypeSize.body,
                                        fontWeight: FontWeight.w500,
                                        color: AppColors.textPrimary,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      detail
                                          ? LocalLedgerStore.localDate(
                                              item['occurred_at'],
                                            )
                                          : description,
                                      style: const TextStyle(
                                        fontSize: AppTypeSize.caption,
                                        color: LocalPalette.secondaryText,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              Flexible(
                                fit: FlexFit.tight,
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.end,
                                  children: [
                                    Text(
                                      LocalLedgerStore.display(
                                        amount.abs(),
                                        LocalLedgerStore.entryCurrency(d, item),
                                      ),
                                      textAlign: TextAlign.end,
                                      style: TextStyle(
                                        fontSize: AppTypeSize.action,
                                        fontWeight: FontWeight.w700,
                                        color: color,
                                      ),
                                    ),
                                    if (undone || expanded)
                                      Text(
                                        detail
                                            ? undone
                                                  ? 'معكوسة'
                                                  : item['direction'] == 'debit'
                                                  ? 'عليه'
                                                  : 'تخفيض الرصيد'
                                            : amount > 0
                                            ? 'عليه رصيد'
                                            : amount < 0
                                            ? 'له رصيد'
                                            : '✓ مسدد',
                                        style: TextStyle(
                                          fontSize: AppTypeSize.caption,
                                          color: color,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 12),
                              Icon(
                                expanded
                                    ? AppIcons.chevronUp
                                    : AppIcons.chevronDown,
                                size: 16,
                                color: AppColors.textMuted,
                              ),
                            ],
                          ),
                          if (expanded &&
                              detail &&
                              description.isNotEmpty &&
                              description != name)
                            Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: Text(
                                description,
                                style: const TextStyle(
                                  color: LocalPalette.secondaryText,
                                ),
                              ),
                            ),
                          if (expanded && detail && item['category'] != null)
                            Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Text(
                                'التصنيف: ${item['category']}',
                                style: const TextStyle(
                                  fontSize: AppTypeSize.detail,
                                  color: LocalPalette.secondaryText,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            }, childCount: count),
          ),
        ),
      ],
    );
  }
}
