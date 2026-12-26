import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app/theme/app_colors.dart';
import '../../app/theme/app_decorations.dart';
import '../../app/theme/app_scale.dart';
import '../../app/theme/app_typography.dart';

class MuthbatNavItem {
  const MuthbatNavItem({
    required this.icon,
    required this.selectedIcon,
    required this.label,
  });

  final IconData icon;
  final IconData selectedIcon;
  final String label;
}

/// The round button in the middle of the bar. It opens a page over the whole
/// screen rather than a tab, and shows only its [emblem]; the [label] is for
/// screen readers.
class MuthbatNavAction {
  const MuthbatNavAction({
    required this.label,
    required this.emblem,
    required this.onTap,
    this.badge = 0,
  });

  final String label;
  final Widget emblem;
  final VoidCallback onTap;

  /// Things waiting behind the button.
  final int badge;
}

/// The navigation of the main application shells: a white capsule floating
/// above the content. The page needs `extendBody: true`, and its lists end
/// with [clearanceOf].
class MuthbatBottomNav extends StatelessWidget {
  const MuthbatBottomNav({
    super.key,
    required this.currentIndex,
    required this.onTap,
    required this.items,
    this.action,
  });

  final int currentIndex;
  final ValueChanged<int> onTap;
  final List<MuthbatNavItem> items;
  final MuthbatNavAction? action;

  static const _height = 68.0;

  /// Where content fades out above the capsule.
  static const _fade = 18.0;
  static const _maxWidth = 480.0;

  static double _bottomGap(BuildContext context) =>
      math.max(MediaQuery.viewPaddingOf(context).bottom + 6, 14);

  /// The room a list leaves at its end to scroll clear of the bar.
  static double clearanceOf(BuildContext context) =>
      _fade + _height + _bottomGap(context);

  @override
  Widget build(BuildContext context) {
    final action = this.action;
    final middle = items.length ~/ 2;
    final cells = items.length + (action == null ? 0 : 1);
    final selected = action != null && currentIndex >= middle
        ? currentIndex + 1
        : currentIndex;
    return SizedBox(
      height: clearanceOf(context),
      child: Stack(
        children: [
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    stops: const [0, .6],
                    colors: [
                      AppColors.backgroundLight.withValues(alpha: 0),
                      AppColors.backgroundLight,
                    ],
                  ),
                ),
              ),
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(16, _fade, 16, _bottomGap(context)),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: _maxWidth),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: AppDecorations.roundedLarge,
                    boxShadow: [
                      BoxShadow(
                        color: AppColors.primaryDark.withValues(alpha: .15),
                        blurRadius: 26,
                        offset: const Offset(0, 9),
                      ),
                      BoxShadow(
                        color: AppColors.primaryDark.withValues(alpha: .07),
                        blurRadius: 3,
                        offset: const Offset(0, 1),
                      ),
                    ],
                  ),
                  child: Material(
                    color: AppColors.navBackground,
                    borderRadius: AppDecorations.roundedLarge,
                    clipBehavior: Clip.antiAlias,
                    child: Directionality(
                      textDirection: TextDirection.rtl,
                      child: Stack(
                        children: [
                          _SelectionMark(cell: selected, cells: cells),
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              for (var i = 0; i < items.length; i++) ...[
                                if (i == middle && action != null)
                                  Expanded(child: _ActionButton(action)),
                                Expanded(
                                  child: _NavButton(
                                    item: items[i],
                                    selected: i == currentIndex,
                                    onTap: () => onTap(i),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// A short line on the capsule's edge that slides to the open page.
class _SelectionMark extends StatelessWidget {
  const _SelectionMark({required this.cell, required this.cells});

  final int cell, cells;

  @override
  Widget build(BuildContext context) => AnimatedAlign(
    duration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 260),
    curve: Curves.easeOutCubic,
    alignment: AlignmentDirectional(2 * cell / (cells - 1) - 1, -1),
    child: FractionallySizedBox(
      widthFactor: 1 / cells,
      child: Align(
        alignment: Alignment.topCenter,
        heightFactor: 1,
        child: Container(
          width: 26,
          height: 4,
          decoration: const BoxDecoration(
            color: AppColors.primary,
            borderRadius: BorderRadius.vertical(bottom: Radius.circular(4)),
          ),
        ),
      ),
    ),
  );
}

class _ActionButton extends StatelessWidget {
  const _ActionButton(this.action);

  static const _size = 48.0;

  final MuthbatNavAction action;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: action.badge > 0 ? '${action.label}، رد جديد' : action.label,
    excludeSemantics: true,
    onTap: action.onTap,
    child: InkResponse(
      onTap: action.onTap,
      radius: 36,
      child: Center(
        child: SizedBox.square(
          dimension: _size,
          child: Stack(
            fit: StackFit.expand,
            clipBehavior: Clip.none,
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      color: AppColors.primary.withValues(alpha: .32),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: FittedBox(child: action.emblem),
              ),
              if (action.badge > 0)
                Positioned(
                  top: -1,
                  left: -1,
                  child: Container(
                    width: 14,
                    height: 14,
                    decoration: BoxDecoration(
                      color: AppColors.error,
                      shape: BoxShape.circle,
                      border: Border.all(color: AppColors.white, width: 2),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _NavButton extends StatelessWidget {
  const _NavButton({
    required this.item,
    required this.selected,
    required this.onTap,
  });

  final MuthbatNavItem item;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = selected ? AppColors.primary : AppColors.navInactive;
    return Semantics(
      button: true,
      selected: selected,
      label: item.label,
      excludeSemantics: true,
      onTap: onTap,
      child: InkWell(
        onTap: onTap,
        // Labels stay on one line, as in the platform's own bars; screen
        // readers get the full name in any case.
        child: MediaQuery.withClampedTextScaling(
          maxScaleFactor: 1.3,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                selected ? item.selectedIcon : item.icon,
                size: 24,
                color: color,
              ),
              const SizedBox(height: 3),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    item.label,
                    maxLines: 1,
                    style: AppTypography.bodySmall(color: color).copyWith(
                      fontSize: AppTypeSize.caption,
                      height: 1.35,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
