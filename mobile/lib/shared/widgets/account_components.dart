import 'package:flutter/material.dart';
import '../../app/theme/app_colors.dart';
import '../../app/theme/app_typography.dart';
import '../../app/theme/app_decorations.dart';
import 'summary_card.dart';

class AccountIdentity extends StatelessWidget {
  const AccountIdentity({
    super.key,
    required this.title,
    required this.role,
    this.phone,
    this.avatar,
  });
  final String title, role;
  final String? phone;
  final Widget? avatar;
  @override
  Widget build(BuildContext context) => SummaryCard(
    child: Row(
      children: [
        avatar ??
            const CircleAvatar(
              radius: 22,
              backgroundColor: AppColors.summaryTile,
              child: Icon(Icons.person_outline_rounded, color: AppColors.white),
            ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: AppTypography.titleMedium(color: AppColors.white),
              ),
              Text(
                role,
                style: AppTypography.bodySmall(
                  color: AppColors.textWhiteSecondary,
                ),
              ),
              if (phone?.trim().isNotEmpty == true)
                Text(
                  // Auth stores E.164 numbers without the leading plus.
                  RegExp(r'^\d{8,15}$').hasMatch(phone!.trim())
                      ? '+${phone!.trim()}'
                      : phone!,
                  textDirection: TextDirection.ltr,
                  style: AppTypography.bodySmall(color: AppColors.white),
                ),
            ],
          ),
        ),
      ],
    ),
  );
}

class AccountOption extends StatelessWidget {
  const AccountOption({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.destructive = false,
    this.leading,
    this.badge,
  });
  final String title, subtitle;
  final IconData icon;
  final VoidCallback? onTap;
  final bool destructive;

  /// Shown before the chevron, e.g. a lock with the plan that opens it.
  final Widget? badge;

  /// Replaces the icon box, e.g. with the person's own photo.
  final Widget? leading;
  @override
  Widget build(BuildContext context) {
    final color = destructive ? AppColors.error : AppColors.primary;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: AppColors.surfaceLight,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: AppDecorations.roundedMedium,
          side: const BorderSide(color: AppColors.borderLight),
        ),
        child: ListTile(
          enabled: onTap != null,
          onTap: onTap,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 5,
          ),
          leading:
              leading ??
              Container(
                padding: const EdgeInsets.all(9),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: .09),
                  borderRadius: BorderRadius.circular(
                    AppDecorations.radiusControl,
                  ),
                ),
                child: Icon(icon, color: color, size: 20),
              ),
          title: Text(
            title,
            style: AppTypography.titleSmall(
              color: destructive ? color : AppColors.textPrimary,
            ),
          ),
          subtitle: Text(
            subtitle,
            style: AppTypography.caption(color: AppColors.textMuted),
          ),
          trailing: badge == null
              ? const Icon(
                  Icons.chevron_right_rounded,
                  size: 18,
                  color: AppColors.textMuted,
                )
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    badge!,
                    const SizedBox(width: 4),
                    const Icon(
                      Icons.chevron_right_rounded,
                      size: 18,
                      color: AppColors.textMuted,
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}

/// A titled block of [AccountOption]s in a settings page.
class AccountOptionGroup extends StatelessWidget {
  const AccountOptionGroup({
    super.key,
    required this.title,
    required this.children,
  });
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(4, 0, 4, 8),
        child: Row(
          children: [
            Container(
              width: 4,
              height: 16,
              decoration: BoxDecoration(
                color: AppColors.primary,
                borderRadius: BorderRadius.circular(AppDecorations.radiusTiny),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              title,
              style: AppTypography.titleSmall(
                color: AppColors.textPrimary,
              ).copyWith(fontWeight: FontWeight.w700),
            ),
          ],
        ),
      ),
      ...children,
    ],
  );
}

class ReportMetrics extends StatelessWidget {
  const ReportMetrics(this.items, {super.key});
  final List<(String, String, IconData, Color)> items;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final wide =
          box.maxWidth >= 310 &&
          MediaQuery.textScalerOf(context).scale(14) < 19;
      return Wrap(
        spacing: 10,
        runSpacing: 10,
        children: [
          for (final item in items)
            Container(
              width: wide ? (box.maxWidth - 10) / 2 : box.maxWidth,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AppColors.surfaceLight,
                borderRadius: AppDecorations.roundedMedium,
                border: Border.all(color: AppColors.borderLight),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(item.$3, size: 18, color: item.$4),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(item.$1, style: AppTypography.bodySmall()),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Text(
                    item.$2,
                    style: AppTypography.titleMedium(color: item.$4),
                  ),
                ],
              ),
            ),
        ],
      );
    },
  );
}

// The 48dp tap target stays from the default padded tap target size; only
// the drawn circle is smaller.
/// Header actions (sync, notifications, menu): soft rounded squares that
/// sit lightly on the page instead of outlined circles.
ButtonStyle get accountActionStyle => IconButton.styleFrom(
  minimumSize: const Size(42, 42),
  fixedSize: const Size(42, 42),
  padding: EdgeInsets.zero,
  iconSize: 21,
  foregroundColor: AppColors.primaryDark,
  backgroundColor: AppColors.primaryContainer,
  shape: RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
  ),
);

/// Actions in the bar of an inner page (export, messages, menu): the same
/// soft square as [accountActionStyle], a little smaller.
ButtonStyle get pageActionStyle => IconButton.styleFrom(
  minimumSize: const Size(38, 38),
  fixedSize: const Size(38, 38),
  padding: EdgeInsets.zero,
  iconSize: 19,
  foregroundColor: AppColors.primaryDark,
  backgroundColor: AppColors.primaryContainer,
  disabledBackgroundColor: AppColors.primaryContainer.withValues(alpha: .45),
  disabledForegroundColor: AppColors.textMuted,
  shape: RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
  ),
);

class MovementChart extends StatelessWidget {
  const MovementChart({
    super.key,
    required this.rows,
    required this.format,
    required this.labels,
  });
  final List<(String, int, int)> rows;
  final String Function(int) format;
  final (String, String) labels;

  @override
  Widget build(BuildContext context) {
    final peak = rows.fold<int>(
      0,
      (highest, row) =>
          [highest, row.$2, row.$3].reduce((a, b) => a > b ? a : b),
    );
    if (peak == 0) return const Text('لا توجد حركة مالية في الفترة المحددة');
    Widget period((String, int, int) row) => Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(row.$1, style: AppTypography.titleSmall()),
          for (final line in [
            (labels.$1, row.$2, AppColors.debtRed),
            (labels.$2, row.$3, AppColors.paymentGreen),
          ]) ...[
            const SizedBox(height: 5),
            Wrap(
              spacing: 10,
              children: [
                Text(line.$1, style: AppTypography.bodySmall()),
                Text(
                  format(line.$2),
                  style: AppTypography.bodySmall(
                    color: AppColors.textPrimary,
                  ).copyWith(fontWeight: FontWeight.w500),
                ),
              ],
            ),
            const SizedBox(height: 3),
            ExcludeSemantics(
              child: LinearProgressIndicator(
                value: line.$2 / peak,
                color: line.$3,
                backgroundColor: AppColors.surfaceContainerSoft,
                minHeight: 6,
                borderRadius: AppDecorations.roundedSmall,
              ),
            ),
          ],
        ],
      ),
    );
    final recent = rows.reversed.toList();
    return Column(
      children: [
        for (final row in recent.take(7)) period(row),
        if (recent.length > 7)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text(
              'عرض الفترات السابقة',
              style: AppTypography.titleSmall(),
            ),
            children: recent.skip(7).map(period).toList(),
          ),
      ],
    );
  }
}
