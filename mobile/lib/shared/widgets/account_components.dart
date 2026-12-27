import 'package:flutter/material.dart';
import '../../app/theme/app_colors.dart';
import '../../app/theme/app_typography.dart';
import '../../app/theme/app_decorations.dart';
import 'home_components.dart';
import 'offline_note.dart';

/// Whose settings these are: the same green card as the balance on the home
/// page, with the picture, the name and a few figures.
class AccountIdentity extends StatelessWidget {
  const AccountIdentity({
    super.key,
    required this.heading,
    required this.icon,
    required this.title,
    this.badge,
    this.subtitle,
    this.phone,
    this.avatar,
    this.stats = const [],
    this.onEdit,
    this.editTooltip,
  });

  /// The kind of account, e.g. "حساب التاجر", beside [icon].
  final String heading;
  final IconData icon;

  /// The store's, person's or notebook's name.
  final String title;

  /// A pill at the far edge, e.g. the member's role.
  final String? badge;
  final String? subtitle, phone;
  final Widget? avatar;

  /// Small figures along the bottom: (label, value).
  final List<(String, String)> stats;

  /// Shows an edit button that opens the page behind this card.
  final VoidCallback? onEdit;
  final String? editTooltip;

  /// Auth stores E.164 numbers without the leading plus.
  static String _phoneText(String phone) =>
      RegExp(r'^\d{8,15}$').hasMatch(phone) ? '+$phone' : phone;

  @override
  Widget build(BuildContext context) {
    final number = phone?.trim() ?? '';
    final line = subtitle?.trim() ?? '';
    return HeroCard(
      title: heading,
      icon: icon,
      badge: badge,
      fill: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 14),
          Row(
            children: [
              if (avatar != null) ...[avatar!, const SizedBox(width: 12)],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.titleLarge(color: AppColors.white),
                    ),
                    if (line.isNotEmpty)
                      Text(
                        line,
                        style: AppTypography.bodySmall(
                          color: AppColors.textWhiteSecondary,
                        ),
                      ),
                    if (number.isNotEmpty)
                      Text(
                        _phoneText(number),
                        textDirection: TextDirection.ltr,
                        style: AppTypography.bodySmall(
                          color: AppColors.textWhiteSecondary,
                        ),
                      ),
                  ],
                ),
              ),
              if (onEdit != null) ...[
                const SizedBox(width: 8),
                IconButton(
                  onPressed: onEdit,
                  tooltip: editTooltip ?? 'تعديل',
                  style: IconButton.styleFrom(
                    fixedSize: const Size(40, 40),
                    minimumSize: const Size(40, 40),
                    padding: EdgeInsets.zero,
                    iconSize: 19,
                    foregroundColor: AppColors.white,
                    backgroundColor: AppColors.white.withValues(alpha: .14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(
                        AppDecorations.radiusControl,
                      ),
                    ),
                  ),
                  icon: const Icon(Icons.edit_outlined),
                ),
              ],
            ],
          ),
          const SizedBox(height: 4),
          HeroStats(
            stats,
            stacked: MediaQuery.textScalerOf(context).scale(14) > 19,
          ),
        ],
      ),
    );
  }
}

/// One entry of a settings page or a sheet.
///
/// Inside an [AccountOptionGroup] it is a row of the group's card; anywhere
/// else it draws a card of its own.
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
    this.note,
    this.switched,
  }) : _info = false;

  static const needsInternet = 'يحتاج إنترنت';
  static const sendingNeedsInternet = 'الإرسال يحتاج إنترنت';
  static const opensSaved = 'القراءة دون إنترنت، والتسجيل يحتاج إنترنت';

  /// A fact to read, such as a balance: no chevron and nothing to open.
  const AccountOption.info({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
  }) : onTap = null,
       destructive = false,
       leading = null,
       badge = null,
       note = null,
       switched = null,
       _info = true;

  final String title, subtitle;
  final IconData icon;
  final VoidCallback? onTap;
  final bool destructive;

  /// Shown before the chevron, e.g. a lock with the plan that opens it.
  final Widget? badge;

  /// A quiet last line, e.g. [needsInternet].
  final String? note;

  /// Draws a switch in place of the chevron; [onTap] turns it over.
  final bool? switched;

  /// Replaces the icon box, e.g. with the person's own photo.
  final Widget? leading;
  final bool _info;

  static const double _iconBox = 38;
  static const double _inset = 14;
  static const double _gap = 12;

  @override
  Widget build(BuildContext context) {
    final color = destructive ? AppColors.error : AppColors.primary;
    const chevron = Icon(
      Icons.chevron_right_rounded,
      size: 20,
      color: AppColors.textMuted,
    );
    final row = ListTile(
      enabled: onTap != null || _info,
      onTap: onTap,
      minTileHeight: 62,
      minLeadingWidth: _iconBox,
      horizontalTitleGap: _gap,
      contentPadding: const EdgeInsets.symmetric(
        horizontal: _inset,
        vertical: 4,
      ),
      leading: SizedBox.square(
        dimension: _iconBox,
        child: Center(
          child:
              leading ??
              Container(
                width: _iconBox,
                height: _iconBox,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: .09),
                  borderRadius: BorderRadius.circular(
                    AppDecorations.radiusControl,
                  ),
                ),
                child: Icon(icon, color: color, size: 20),
              ),
        ),
      ),
      title: Text(
        title,
        style: AppTypography.titleSmall(
          color: destructive ? color : AppColors.textPrimary,
        ),
      ),
      subtitle: note == null
          ? Text(
              subtitle,
              style: AppTypography.caption(color: AppColors.textMuted),
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  subtitle,
                  style: AppTypography.caption(color: AppColors.textMuted),
                ),
                const SizedBox(height: 2),
                OfflineNote(note!, padding: EdgeInsets.zero),
              ],
            ),
      trailing: _info
          ? null
          : switched != null
          ? Switch(
              value: switched!,
              onChanged: onTap == null ? null : (_) => onTap!(),
            )
          : badge == null
          ? chevron
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [badge!, const SizedBox(width: 4), chevron],
            ),
    );
    final content = onTap == null && !_info
        ? Opacity(opacity: .5, child: row)
        : row;
    if (_InOptionGroup.of(context)) return content;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: _OptionCard(child: content),
    );
  }
}

class _OptionCard extends StatelessWidget {
  const _OptionCard({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Material(
    color: AppColors.surfaceLight,
    clipBehavior: Clip.antiAlias,
    shape: RoundedRectangleBorder(
      borderRadius: AppDecorations.roundedMedium,
      side: const BorderSide(color: AppColors.borderLight),
    ),
    child: child,
  );
}

/// Tells an [AccountOption] that its group already draws the card.
class _InOptionGroup extends InheritedWidget {
  const _InOptionGroup({required super.child});

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_InOptionGroup>() != null;

  @override
  bool updateShouldNotify(_InOptionGroup oldWidget) => false;
}

/// A section of a settings page: one card whose [AccountOption]s are rows
/// separated by hairlines, under a small [title] and above an optional [note].
/// Draws nothing when the person has none of its options.
class AccountOptionGroup extends StatelessWidget {
  const AccountOptionGroup({
    super.key,
    this.title,
    this.note,
    required this.children,
  });
  final String? title, note;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    if (children.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title != null)
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(6, 0, 6, 8),
              child: Semantics(
                header: true,
                child: Text(
                  title!,
                  style: AppTypography.bodySmall(
                    color: AppColors.textSecondary,
                  ).copyWith(fontWeight: FontWeight.w700),
                ),
              ),
            ),
          _OptionCard(
            child: _InOptionGroup(
              child: Column(
                children: [
                  for (final (index, option) in children.indexed) ...[
                    if (index > 0)
                      const Divider(
                        height: 1,
                        thickness: 1,
                        color: AppColors.borderLight,
                        // Starts under the titles, clear of the icons.
                        indent:
                            AccountOption._inset +
                            AccountOption._iconBox +
                            AccountOption._gap,
                      ),
                    option,
                  ],
                ],
              ),
            ),
          ),
          if (note != null)
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(6, 8, 6, 0),
              child: Text(note!, style: AppTypography.caption()),
            ),
        ],
      ),
    );
  }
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
