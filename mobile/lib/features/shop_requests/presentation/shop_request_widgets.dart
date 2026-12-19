import 'package:flutter/material.dart';
import 'package:muthbat/core/finance/currency_info.dart';
import 'package:intl/intl.dart';

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_decorations.dart';
import '../../../app/theme/app_typography.dart';
import '../data/shop_request_repository.dart';

Color shopStatusColor(String status) => switch (status) {
  ShopRequestStatus.pending => AppColors.warning,
  ShopRequestStatus.accepted => AppColors.primary,
  ShopRequestStatus.completed => AppColors.success,
  ShopRequestStatus.declined => AppColors.error,
  _ => AppColors.textMuted,
};

class ShopStatusChip extends StatelessWidget {
  const ShopStatusChip(this.status, {super.key});
  final String status;

  @override
  Widget build(BuildContext context) {
    final color = shopStatusColor(status);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .1),
        borderRadius: BorderRadius.circular(AppDecorations.radiusSmall),
      ),
      child: Text(
        ShopRequestStatus.label(status),
        style: AppTypography.caption(color: color).copyWith(
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }
}

String shopTimeLabel(DateTime time) {
  final now = DateTime.now();
  if (now.year == time.year && now.month == time.month && now.day == time.day) {
    return DateFormat('hh:mm a', 'ar').format(time);
  }
  return DateFormat('yyyy/MM/dd', 'ar').format(time);
}

/// Card showing an entry referenced by a message.
class ShopEntryCard extends StatelessWidget {
  const ShopEntryCard({super.key, required this.entry, this.onClear});
  final ShopLinkedEntry entry;
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) {
    final color = AppColors.transactionColor(entry.entryType);
    final amount = NumberFormat('#,##0.##').format(entry.amount);
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .07),
        borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
        border: Border.all(color: color.withValues(alpha: .25)),
      ),
      child: Row(
        children: [
          Icon(Icons.receipt_long_outlined, size: 18, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${entry.typeLabel} • \u2066$amount\u2069 ${CurrencyCatalog.forCode(entry.currencyCode).symbol}',
                  style: AppTypography.bodySmall(color: color).copyWith(
                    fontWeight: FontWeight.w500,
                  ),
                ),
                if (entry.description.isNotEmpty)
                  Text(
                    entry.description,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.caption(color: AppColors.textSecondary),
                  ),
                if (entry.occurredAt != null)
                  Text(
                    DateFormat('yyyy/MM/dd', 'ar').format(entry.occurredAt!),
                    style: AppTypography.caption(color: AppColors.textMuted),
                  ),
              ],
            ),
          ),
          if (onClear != null)
            IconButton(
              tooltip: 'إزالة القيد المرفق',
              onPressed: onClear,
              icon: const Icon(Icons.close_rounded, size: 18),
            ),
        ],
      ),
    );
  }
}
