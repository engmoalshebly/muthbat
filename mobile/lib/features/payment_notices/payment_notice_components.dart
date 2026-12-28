import 'package:flutter/material.dart';

import '../../app/theme/app_colors.dart';
import '../../app/theme/app_decorations.dart';
import '../../app/theme/app_icons.dart';
import '../../app/theme/app_typography.dart';
import '../../core/finance/currency_info.dart';
import '../../core/formatting/date_display.dart';
import 'payment_notice_repository.dart';

/// How a notice's state looks everywhere it is shown.
(Color, IconData) noticeLook(PaymentNotice notice) => switch (notice.status) {
  'confirmed' => (AppColors.success, Icons.check_circle_rounded),
  'rejected' || PaymentNotice.unsent => (AppColors.error, Icons.cancel_rounded),
  PaymentNotice.queued => (AppColors.textMuted, Icons.cloud_upload_outlined),
  _ => (AppColors.warningStrong, Icons.schedule_rounded),
};

IconData noticeMethodIcon(PaymentNotice notice) =>
    switch (notice.paymentMethod) {
      'bank_transfer' => Icons.account_balance_outlined,
      'cheque' => AppIcons.receipt,
      _ => AppIcons.cash,
    };

/// The white, thinly bordered surface the notice pages are made of.
class NoticeCard extends StatelessWidget {
  const NoticeCard({super.key, required this.child, this.padding});

  final Widget child;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    clipBehavior: Clip.antiAlias,
    padding: padding,
    decoration: BoxDecoration(
      color: AppColors.white,
      borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
      border: Border.all(color: AppColors.borderLight),
    ),
    child: child,
  );
}

class NoticeStatusPill extends StatelessWidget {
  const NoticeStatusPill({super.key, required this.label, required this.look});

  final String label;
  final (Color, IconData) look;

  @override
  Widget build(BuildContext context) {
    final (color, icon) = look;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .10),
        borderRadius: BorderRadius.circular(AppDecorations.radiusPill),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: color),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTypography.caption(
                color: color,
              ).copyWith(fontWeight: FontWeight.w500),
            ),
          ),
        ],
      ),
    );
  }
}

/// One notice in a list: how it was paid, who or what, the amount, its state.
class NoticeRow extends StatelessWidget {
  const NoticeRow({
    super.key,
    required this.notice,
    required this.title,
    this.showStatus = true,
    this.footer,
    this.onTap,
    this.last = true,
  });

  final PaymentNotice notice;
  final String title;
  final bool showStatus;

  /// Under the row's own lines, e.g. why it was refused.
  final Widget? footer;
  final VoidCallback? onTap;

  /// No line under the last row of a card.
  final bool last;

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    child: Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        border: last
            ? null
            : const Border(bottom: BorderSide(color: AppColors.borderLight)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: AppColors.paymentGreen.withValues(alpha: .10),
              borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
            ),
            child: Icon(
              noticeMethodIcon(notice),
              size: 18,
              color: AppColors.paymentGreen,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LayoutBuilder(
                  builder: (context, box) => Row(
                    children: [
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTypography.bodyMedium(
                            color: AppColors.textPrimary,
                          ).copyWith(fontWeight: FontWeight.w500),
                        ),
                      ),
                      const SizedBox(width: 8),
                      // A very large amount shrinks before it pushes the name out.
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: box.maxWidth * .6,
                        ),
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            formatMoneyAmount(
                              notice.amount,
                              notice.currencyCode,
                            ),
                            style: AppTypography.bodyMedium(
                              color: AppColors.paymentGreen,
                            ).copyWith(fontWeight: FontWeight.w700),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            '${notice.methodLabel} • ${formatDayHeading(notice.createdAt)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTypography.caption(
                              color: AppColors.textMuted,
                            ),
                          ),
                        ),
                        if (notice.hasReceipt) ...[
                          const SizedBox(width: 6),
                          const Icon(
                            Icons.attach_file_rounded,
                            size: 14,
                            color: AppColors.textMuted,
                            semanticLabel: 'مرفق بصورة',
                          ),
                        ],
                      ],
                    ),
                    if (showStatus)
                      NoticeStatusPill(
                        label: notice.statusLabel,
                        look: noticeLook(notice),
                      ),
                  ],
                ),
                ?footer,
              ],
            ),
          ),
        ],
      ),
    ),
  );
}
