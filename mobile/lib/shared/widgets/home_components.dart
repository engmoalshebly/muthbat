import 'package:flutter/material.dart';

import '../../app/theme/app_colors.dart';
import '../../app/theme/app_decorations.dart';
import '../../app/theme/app_scale.dart';
import '../../app/theme/app_typography.dart';
import '../../core/finance/currency_info.dart';

/// One currency's page in [BalanceHeroCarousel].
class BalanceHeroPage {
  const BalanceHeroPage({
    required this.currencyCode,
    required this.label,
    required this.amount,
    this.stats = const [],
    this.surface = AppColors.summarySurface,
    this.action,
  });

  final String currencyCode;

  /// The card's colour, so a customer's card can show at a glance whether
  /// they owe ([AppColors.balanceOwedSurface]), hold credit, or are settled.
  final Color surface;

  /// What the big number means, e.g. "إجمالي المستحق لك".
  final String label;
  final num amount;

  /// Small figures under the amount: (label, value).
  final List<(String, String)> stats;

  /// A button beside the amount: (label, icon, what it does).
  final (String, IconData, VoidCallback)? action;
}

/// A small pill for a shortcut inside a card: 32px to look at, 40px to touch.
class CompactAction extends StatelessWidget {
  const CompactAction({
    super.key,
    required this.label,
    required this.onTap,
    this.icon,
    this.tooltip,
    this.foreground = AppColors.primary,
    this.background,
  });

  final String label;
  final VoidCallback? onTap;
  final IconData? icon;

  /// The full wording, when [label] is shortened to fit.
  final String? tooltip;
  final Color foreground;

  /// A light tint of [foreground] when not given.
  final Color? background;

  @override
  Widget build(BuildContext context) {
    final button = FilledButton(
      onPressed: onTap,
      style: FilledButton.styleFrom(
        backgroundColor: background ?? foreground.withValues(alpha: .10),
        foregroundColor: foreground,
        elevation: 0,
        // The density takes 8px off both the pill and its touch area.
        visualDensity: const VisualDensity(vertical: -2),
        minimumSize: const Size(0, 40),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        shape: const StadiumBorder(),
        textStyle: AppTypography.caption().copyWith(
          fontWeight: FontWeight.w700,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[Icon(icon, size: 15), const SizedBox(width: 5)],
          Text(label, maxLines: 1),
        ],
      ),
    );
    return tooltip == null ? button : Tooltip(message: tooltip!, child: button);
  }
}

/// The balance card at the top of the merchant and customer homes.
///
/// Each currency is its own card. With more than one, the cards swipe
/// sideways, the next one peeks in at the edge, and dots show the position,
/// so no buttons are needed to pick a currency.
class BalanceHeroCarousel extends StatefulWidget {
  const BalanceHeroCarousel({
    super.key,
    required this.title,
    required this.icon,
    required this.pages,
    this.emptyMessage,
    this.onPageChanged,
    this.inset = true,
  });

  final String title;
  final IconData icon;
  final List<BalanceHeroPage> pages;

  /// Shown in a single card when [pages] is empty.
  final String? emptyMessage;
  final ValueChanged<int>? onPageChanged;

  /// Keep the 16px side margin of the home screens; false inside a list
  /// that already pads its children.
  final bool inset;

  @override
  State<BalanceHeroCarousel> createState() => _BalanceHeroCarouselState();
}

class _BalanceHeroCarouselState extends State<BalanceHeroCarousel> {
  late PageController _controller = _newController();
  int _page = 0;

  PageController _newController() => PageController(
    viewportFraction: widget.pages.length > 1 ? .9 : 1,
    keepPage: false,
  );

  static String _codes(List<BalanceHeroPage> pages) =>
      pages.map((p) => p.currencyCode).join(',');

  @override
  void didUpdateWidget(covariant BalanceHeroCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Another store, or currencies loaded after the first frame: start
    // again from the first card with the right peek.
    if (_codes(oldWidget.pages) != _codes(widget.pages)) {
      final old = _controller;
      _controller = _newController();
      _page = 0;
      WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    // Fixed height so the cards can slide; grows with the user's text size.
    // Large text stacks the stats, one per line.
    final stacked = scaler.scale(14) > 19;
    final statLines = widget.pages.fold<int>(
      1,
      (most, p) => p.stats.length > most ? p.stats.length : most,
    );
    final height = stacked
        ? 64 + scaler.scale(96 + 22.0 * statLines)
        : 52 + scaler.scale(118);
    final edge = widget.inset ? 16.0 : 0.0;
    if (widget.pages.isEmpty) {
      return Padding(
        padding: EdgeInsets.symmetric(horizontal: edge),
        child: SizedBox(
          height: height,
          child: HeroCard(
            title: widget.title,
            icon: widget.icon,
            child: Center(
              child: Text(
                widget.emptyMessage ?? '',
                textAlign: TextAlign.center,
                style: AppTypography.bodyMedium(color: AppColors.white),
              ),
            ),
          ),
        ),
      );
    }
    final multi = widget.pages.length > 1;
    return Column(
      children: [
        SizedBox(
          height: height,
          child: PageView.builder(
            key: ValueKey(_codes(widget.pages)),
            controller: _controller,
            padEnds: !multi,
            itemCount: widget.pages.length,
            onPageChanged: (index) {
              setState(() => _page = index);
              widget.onPageChanged?.call(index);
            },
            itemBuilder: (context, index) => Padding(
              padding: EdgeInsetsDirectional.only(
                start: index == 0 ? edge : 5,
                end: !multi || index == widget.pages.length - 1 ? edge : 5,
              ),
              child: _pageCard(widget.pages[index], stacked),
            ),
          ),
        ),
        if (multi) ...[
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              for (var i = 0; i < widget.pages.length; i++)
                AnimatedContainer(
                  duration: const Duration(milliseconds: 250),
                  margin: const EdgeInsets.symmetric(horizontal: 2.5),
                  width: i == _page ? 18 : 6,
                  height: 6,
                  decoration: BoxDecoration(
                    color: i == _page
                        ? widget
                              .pages[_page.clamp(0, widget.pages.length - 1)]
                              .surface
                        : AppColors.borderLight,
                    borderRadius: BorderRadius.circular(
                      AppDecorations.radiusPill,
                    ),
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _pageCard(BalanceHeroPage page, bool stacked) {
    final info = CurrencyCatalog.forCode(page.currencyCode);
    return HeroCard(
      title: widget.title,
      icon: widget.icon,
      badge: info.name,
      surface: page.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      page.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.bodySmall(
                        color: AppColors.textWhiteSecondary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: AlignmentDirectional.centerStart,
                      child: Text(
                        formatMoneyAmount(page.amount, page.currencyCode),
                        maxLines: 1,
                        style: AppTypography.financialAmount(
                          color: AppColors.white,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (page.action case (final label, final icon, final onTap)) ...[
                const SizedBox(width: 10),
                CompactAction(
                  label: label,
                  icon: icon,
                  onTap: onTap,
                  background: AppColors.white,
                  foreground: page.surface,
                ),
              ],
            ],
          ),
          HeroStats(page.stats, stacked: stacked),
        ],
      ),
    );
  }
}

/// Small figures along the bottom of a [HeroCard]: (label, value).
class HeroStats extends StatelessWidget {
  const HeroStats(this.stats, {super.key, this.stacked = false});

  final List<(String, String)> stats;

  /// One figure per line, for large text.
  final bool stacked;

  @override
  Widget build(BuildContext context) {
    if (stats.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        const SizedBox(height: 10),
        Container(height: 1, color: AppColors.white.withValues(alpha: .14)),
        const SizedBox(height: 8),
        if (stacked)
          for (final (label, value) in stats)
            Text(
              '$label: $value',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTypography.caption(color: AppColors.white),
            )
        else
          // Shrinks as a whole on narrow screens rather than cutting
          // either label.
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: Row(
              children: [
                for (var i = 0; i < stats.length; i++) ...[
                  if (i > 0)
                    Container(
                      width: 1,
                      height: 22,
                      margin: const EdgeInsets.symmetric(horizontal: 12),
                      color: AppColors.white.withValues(alpha: .14),
                    ),
                  Text(
                    stats[i].$1,
                    style: AppTypography.caption(
                      color: AppColors.textWhiteSecondary,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    stats[i].$2,
                    maxLines: 1,
                    style: AppTypography.bodySmall(
                      color: AppColors.white,
                    ).copyWith(fontWeight: FontWeight.w700),
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }
}

/// The green card at the top of the homes and the settings pages: an icon
/// and title, an optional pill at the far edge, and [child] below.
class HeroCard extends StatelessWidget {
  const HeroCard({
    super.key,
    required this.title,
    required this.icon,
    required this.child,
    this.badge,
    this.surface = AppColors.summarySurface,
    this.fill = true,
  });

  final String title;
  final IconData icon;
  final String? badge;
  final Widget child;

  /// Stretch [child] over a height set from outside; false lets the card
  /// be as tall as its content.
  final bool fill;
  final Color surface;

  @override
  Widget build(BuildContext context) => AnimatedContainer(
    duration: const Duration(milliseconds: 300),
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(
      color: surface,
      borderRadius: BorderRadius.circular(AppDecorations.radiusLarge),
    ),
    child: Stack(
      children: [
        // Two soft rings give the flat green a card-like depth.
        PositionedDirectional(end: -60, top: -70, child: _ring(190, .07)),
        PositionedDirectional(end: 40, bottom: -90, child: _ring(160, .05)),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpace.lg,
            AppSpace.md,
            AppSpace.lg,
            AppSpace.md,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(
                      color: AppColors.white.withValues(alpha: .14),
                      borderRadius: BorderRadius.circular(
                        AppDecorations.radiusSmall,
                      ),
                    ),
                    child: Icon(icon, color: AppColors.white, size: 17),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.bodyMedium(
                        color: AppColors.white,
                      ).copyWith(fontWeight: FontWeight.w500),
                    ),
                  ),
                  if (badge != null) ...[
                    const SizedBox(width: 8),
                    // Pinned to the far edge, inside the corner ring.
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 140),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.white.withValues(alpha: .14),
                          borderRadius: BorderRadius.circular(
                            AppDecorations.radiusPill,
                          ),
                        ),
                        child: Text(
                          badge!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTypography.caption(color: AppColors.white),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              if (fill) Expanded(child: child) else child,
            ],
          ),
        ),
      ],
    ),
  );

  Widget _ring(double size, double alpha) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      border: Border.all(
        color: AppColors.white.withValues(alpha: alpha),
        width: 26,
      ),
    ),
  );
}

/// One shortcut in a [ServiceGrid].
class ServiceItem {
  const ServiceItem({
    required this.label,
    required this.icon,
    required this.accent,
    required this.onTap,
    this.badge,
  });

  final String label;
  final IconData icon;
  final Color accent;

  /// Null shows the shortcut dimmed and inactive.
  final VoidCallback? onTap;
  final String? badge;
}

/// The shortcut grid under the balance card, shared by both homes.
class ServiceGrid extends StatelessWidget {
  const ServiceGrid({super.key, required this.items, this.columns = 3});

  final List<ServiceItem> items;
  final int columns;

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.symmetric(horizontal: 16),
    padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
    decoration: BoxDecoration(
      color: AppColors.white,
      borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
      border: Border.all(color: AppColors.borderLight),
    ),
    child: Column(
      children: [
        for (var row = 0; row < items.length; row += columns)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var i = row; i < row + columns; i++)
                Expanded(
                  child: i < items.length
                      ? _ServiceTile(items[i])
                      : const SizedBox.shrink(),
                ),
            ],
          ),
      ],
    ),
  );
}

class _ServiceTile extends StatelessWidget {
  const _ServiceTile(this.item);
  final ServiceItem item;

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: item.onTap,
    borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Stack(
            clipBehavior: Clip.none,
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: item.onTap == null
                      ? AppColors.surfaceContainerSoft
                      : item.accent.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(
                    AppDecorations.radiusControl,
                  ),
                ),
                child: Icon(
                  item.icon,
                  color: item.onTap == null ? AppColors.textMuted : item.accent,
                  size: 22,
                ),
              ),
              if (item.badge != null)
                PositionedDirectional(
                  top: -4,
                  end: -6,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 5),
                    constraints: const BoxConstraints(
                      minWidth: 18,
                      minHeight: 18,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.debtRed,
                      borderRadius: BorderRadius.circular(
                        AppDecorations.radiusPill,
                      ),
                      border: Border.all(color: AppColors.white, width: 1.5),
                    ),
                    alignment: Alignment.center,
                    child: Text(
                      item.badge!,
                      style: AppTypography.caption(
                        color: AppColors.white,
                      ).copyWith(fontWeight: FontWeight.w700, height: 1.1),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            item.label,
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: AppTypography.bodySmall(
              color: AppColors.textPrimary,
            ).copyWith(fontWeight: FontWeight.w500, height: 1.25),
          ),
        ],
      ),
    ),
  );
}

/// A section heading with an optional trailing action, used on both homes.
class HomeSectionTitle extends StatelessWidget {
  const HomeSectionTitle(
    this.title, {
    super.key,
    this.action,
    this.inset = true,
  });

  final String title;
  final Widget? action;

  /// The home screens' side margin; false inside an already padded list.
  final bool inset;

  @override
  Widget build(BuildContext context) => Padding(
    padding: inset
        ? const EdgeInsetsDirectional.fromSTEB(20, 0, 8, 0)
        : const EdgeInsetsDirectional.only(start: 4),
    child: Row(
      children: [
        Container(
          width: 3,
          height: 14,
          decoration: BoxDecoration(
            color: AppColors.primary,
            borderRadius: BorderRadius.circular(AppDecorations.radiusLine),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            title,
            style: AppTypography.titleSmall(color: AppColors.textPrimary),
          ),
        ),
        ?action,
      ],
    ),
  );
}

/// A compact segmented choice (period, currency, format) used by filters.
class SegmentedPills<T> extends StatelessWidget {
  const SegmentedPills({
    super.key,
    required this.options,
    required this.selected,
    required this.onSelected,
    this.selectedColor = AppColors.primary,
    this.enabled = true,
  });

  final List<(T, String)> options;
  final T selected;
  final ValueChanged<T> onSelected;
  final Color selectedColor;
  final bool enabled;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(4),
    decoration: BoxDecoration(
      color: AppColors.backgroundLight,
      borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
      border: Border.all(color: AppColors.borderLight),
    ),
    child: Row(
      children: [
        for (final (value, label) in options)
          Expanded(
            child: Semantics(
              selected: value == selected,
              button: true,
              child: GestureDetector(
                onTap: enabled ? () => onSelected(value) : null,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  decoration: BoxDecoration(
                    color: value == selected
                        ? selectedColor
                        : AppColors.transparent,
                    borderRadius: BorderRadius.circular(
                      AppDecorations.radiusSmall,
                    ),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.bodySmall(
                      color: value == selected
                          ? AppColors.white
                          : AppColors.textSecondary,
                    ).copyWith(fontWeight: FontWeight.w500),
                  ),
                ),
              ),
            ),
          ),
      ],
    ),
  );
}

/// Debit and credit side by side for each sub-period, as columns.
///
/// Tapping a column shows its exact figures above the chart; the most
/// recent period is selected at first.
class MovementColumnsChart extends StatefulWidget {
  const MovementColumnsChart({
    super.key,
    required this.rows,
    required this.format,
    this.labels = ('مدين', 'دائن'),
  });

  /// (full label, short label, debit, credit), oldest first.
  final List<(String, String, int, int)> rows;
  final String Function(int) format;
  final (String, String) labels;

  @override
  State<MovementColumnsChart> createState() => _MovementColumnsChartState();
}

class _MovementColumnsChartState extends State<MovementColumnsChart> {
  int? _selected;

  @override
  Widget build(BuildContext context) {
    final rows = widget.rows;
    final peak = rows.fold<int>(
      0,
      (top, r) => [top, r.$3, r.$4].reduce((a, b) => a > b ? a : b),
    );
    if (rows.isEmpty || peak == 0) {
      return const EmptyStateInline('لا توجد حركة مالية في الفترة المحددة');
    }
    final index = (_selected ?? rows.length - 1).clamp(0, rows.length - 1);
    final current = rows[index];
    final debitTotal = rows.fold<int>(0, (sum, r) => sum + r.$3);
    final creditTotal = rows.fold<int>(0, (sum, r) => sum + r.$4);
    Widget legend(String label, String value, Color color) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Text(label, style: AppTypography.caption()),
        const SizedBox(width: 4),
        Text(
          value,
          style: AppTypography.bodySmall(
            color: AppColors.textPrimary,
          ).copyWith(fontWeight: FontWeight.w700),
        ),
      ],
    );
    final barWidth = rows.length > 8 ? 6.0 : 10.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 16,
          runSpacing: 6,
          children: [
            legend(
              widget.labels.$1,
              widget.format(debitTotal),
              AppColors.debtRed,
            ),
            legend(
              widget.labels.$2,
              widget.format(creditTotal),
              AppColors.paymentGreen,
            ),
          ],
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: AppColors.backgroundLight,
            borderRadius: BorderRadius.circular(AppDecorations.radiusSmall),
          ),
          child: Text(
            '${current.$1}:  ${widget.labels.$1} ${widget.format(current.$3)}'
            '  •  ${widget.labels.$2} ${widget.format(current.$4)}',
            style: AppTypography.caption(color: AppColors.textPrimary),
          ),
        ),
        const SizedBox(height: 10),
        SizedBox(
          height: 150,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              for (var i = 0; i < rows.length; i++)
                Expanded(
                  child: Semantics(
                    button: true,
                    label:
                        '${rows[i].$1}، ${widget.labels.$1} ${widget.format(rows[i].$3)}، '
                        '${widget.labels.$2} ${widget.format(rows[i].$4)}',
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => setState(() => _selected = i),
                      child: Container(
                        margin: const EdgeInsets.symmetric(horizontal: 1.5),
                        padding: const EdgeInsets.only(top: 4),
                        decoration: BoxDecoration(
                          color: i == index
                              ? AppColors.primaryContainer
                              : AppColors.transparent,
                          borderRadius: BorderRadius.circular(
                            AppDecorations.radiusSmall,
                          ),
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            Expanded(
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  for (final (value, color) in [
                                    (rows[i].$3, AppColors.debtRed),
                                    (rows[i].$4, AppColors.paymentGreen),
                                  ])
                                    Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 1,
                                      ),
                                      child: FractionallySizedBox(
                                        heightFactor: value == 0
                                            ? .015
                                            : (value / peak).clamp(.03, 1.0),
                                        child: Container(
                                          width: barWidth,
                                          decoration: BoxDecoration(
                                            color: value == 0
                                                ? AppColors.borderLight
                                                : color,
                                            borderRadius:
                                                const BorderRadius.vertical(
                                                  top: Radius.circular(3),
                                                ),
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 6),
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              child: Text(
                                rows[i].$2,
                                maxLines: 1,
                                style: AppTypography.caption(
                                  color: i == index
                                      ? AppColors.primary
                                      : AppColors.textMuted,
                                ),
                              ),
                            ),
                            const SizedBox(height: 4),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// A one-line empty message inside a card.
class EmptyStateInline extends StatelessWidget {
  const EmptyStateInline(this.message, {super.key});
  final String message;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 18),
    child: Center(
      child: Text(
        message,
        textAlign: TextAlign.center,
        style: AppTypography.bodySmall(),
      ),
    ),
  );
}
