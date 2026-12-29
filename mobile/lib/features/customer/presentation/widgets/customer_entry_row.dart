import 'package:flutter/material.dart';

import '../../../../app/theme/app_colors.dart';
import '../../../../app/theme/app_decorations.dart';
import '../../../../app/theme/app_icons.dart';
import '../../../../app/theme/app_scale.dart';
import '../../../../core/finance/currency_info.dart';
import '../../../../core/formatting/date_display.dart';
import '../../data/models/customer_summary_model.dart';

const customerEntryTypes = {
  'debt': 'دين',
  'payment': 'دفعة',
  'discount': 'خصم',
  'reversal': 'قيد تصحيحي',
  'opening_balance': 'رصيد افتتاحي',
};

/// One entry of a customer's account, as the home page and the store's
/// statement both list it.
class CustomerEntryRow extends StatelessWidget {
  const CustomerEntryRow({
    super.key,
    required this.row,
    required this.subtitle,
    required this.onTap,
    this.balanceAfter,
    this.focused = false,
    this.last = false,
  });

  final Map<String, dynamic> row;

  /// Under the title: the kind and time, or the store and how long ago.
  final String subtitle;
  final VoidCallback onTap;

  /// The account's balance right after this entry, when it is known.
  final double? balanceAfter;

  /// The entry the page was opened for.
  final bool focused;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final entry = CustomerPendingEntry.fromMap(row);
    final debit = entry.direction == 'debit';
    final color = entry.entryType == 'discount'
        ? AppColors.transactionColor('discount')
        : debit
        ? AppColors.debtRed
        : AppColors.paymentGreen;
    final reversed = row['is_reversed'] == true || row['is_reversed'] == 1;
    final disputed = row['dispute_status'] == 'open';
    final title = entry.description.trim().isEmpty
        ? (customerEntryTypes[entry.entryType] ?? 'حركة')
        : entry.description.trim();
    final due = debit && !reversed ? formatDueDate(row['due_date']) : null;
    final symbol = CurrencyCatalog.forCode(entry.currencyCode).symbol;
    String money(num value) => formatAmountNumber(value, entry.currencyCode);
    return Material(
      color: focused ? AppColors.primaryContainer : Colors.transparent,
      child: InkWell(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          decoration: BoxDecoration(
            border: focused
                ? Border.all(color: AppColors.primary, width: 1.5)
                : last
                ? null
                : const Border(
                    bottom: BorderSide(color: AppColors.borderLight),
                  ),
          ),
          child: Row(
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: .10),
                  borderRadius: BorderRadius.circular(
                    AppDecorations.radiusControl,
                  ),
                ),
                child: Icon(
                  AppIcons.transaction(entry.entryType),
                  size: 18,
                  color: color,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: AppTypeSize.label,
                        fontWeight: FontWeight.w500,
                        color: AppColors.textPrimary,
                        decoration: reversed
                            ? TextDecoration.lineThrough
                            : null,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: AppTypeSize.caption,
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ),
                        if (disputed || reversed) ...[
                          const SizedBox(width: 6),
                          _tag(
                            disputed ? 'معترض عليه' : 'معكوس',
                            disputed
                                ? AppColors.warningStrong
                                : AppColors.textMuted,
                          ),
                        ],
                      ],
                    ),
                    if (due != null) ...[
                      const SizedBox(height: 2),
                      Row(
                        children: [
                          const Icon(
                            Icons.event_outlined,
                            size: 12,
                            color: AppColors.warningStrong,
                          ),
                          const SizedBox(width: 3),
                          Text(
                            'يستحق $due',
                            style: const TextStyle(
                              fontSize: AppTypeSize.caption,
                              color: AppColors.warningStrong,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    '\u2066${debit ? '+' : '-'}${money(entry.amount)}\u2069 $symbol',
                    style: TextStyle(
                      fontSize: AppTypeSize.label,
                      fontWeight: FontWeight.w700,
                      color: color,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  if (balanceAfter != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      'الرصيد \u2066${money(balanceAfter!)}\u2069',
                      style: const TextStyle(
                        fontSize: AppTypeSize.caption,
                        color: AppColors.textMuted,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _tag(String label, Color color) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
    decoration: BoxDecoration(
      color: color.withValues(alpha: .12),
      borderRadius: BorderRadius.circular(AppDecorations.radiusPill),
    ),
    child: Text(
      label,
      style: TextStyle(
        fontSize: AppTypeSize.caption - 1,
        fontWeight: FontWeight.w500,
        color: color,
      ),
    ),
  );
}
