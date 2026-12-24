import 'package:flutter/material.dart';
import 'package:muthbat/core/finance/currency_info.dart';
import 'package:intl/intl.dart';

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_decorations.dart';
import '../../../app/theme/app_typography.dart';
import '../../../shared/widgets/thread_components.dart';
import '../data/shop_request_repository.dart';

Color shopStatusColor(String status) => switch (status) {
  ShopRequestStatus.pending => AppColors.warning,
  ShopRequestStatus.queued => AppColors.textMuted,
  ShopRequestStatus.unsent => AppColors.error,
  ShopRequestStatus.accepted => AppColors.primary,
  ShopRequestStatus.completed => AppColors.success,
  ShopRequestStatus.declined => AppColors.error,
  _ => AppColors.textMuted,
};

IconData shopStatusIcon(String status) => switch (status) {
  ShopRequestStatus.pending => Icons.hourglass_top_rounded,
  ShopRequestStatus.queued => Icons.schedule_rounded,
  ShopRequestStatus.unsent => Icons.error_outline_rounded,
  ShopRequestStatus.accepted => Icons.thumb_up_alt_outlined,
  ShopRequestStatus.completed => Icons.task_alt_rounded,
  ShopRequestStatus.declined => Icons.block_rounded,
  _ => Icons.close_rounded,
};

class ShopStatusChip extends StatelessWidget {
  const ShopStatusChip(this.status, {super.key});
  final String status;

  @override
  Widget build(BuildContext context) => StatusPill(
    ShopRequestStatus.label(status),
    color: shopStatusColor(status),
    icon: shopStatusIcon(status),
  );
}

String shopTimeLabel(DateTime time) => threadTimeLabel(time);

/// Card showing an entry referenced by a message.
class ShopEntryCard extends StatelessWidget {
  const ShopEntryCard({super.key, required this.entry, this.onClear});
  final ShopLinkedEntry entry;
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) {
    final color = AppColors.transactionColor(entry.entryType);
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Color.alphaBlend(color.withValues(alpha: .07), AppColors.white),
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
                  '${entry.typeLabel} • ${formatMoneyAmount(entry.amount, entry.currencyCode)}',
                  style: AppTypography.bodySmall(
                    color: color,
                  ).copyWith(fontWeight: FontWeight.w500),
                ),
                if (entry.description.isNotEmpty)
                  Text(
                    entry.description,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.caption(
                      color: AppColors.textSecondary,
                    ),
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
