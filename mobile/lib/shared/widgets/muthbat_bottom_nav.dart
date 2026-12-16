import 'package:muthbat/app/theme/app_scale.dart';
import 'package:flutter/material.dart';
import '../../app/theme/app_colors.dart';
import '../../app/theme/app_decorations.dart';
import '../../app/theme/app_typography.dart';

class MuthbatNavItem {
  final IconData icon;
  final String label;

  const MuthbatNavItem({required this.icon, required this.label});
}

/// Consistent, compact navigation for the main application shells.
class MuthbatBottomNav extends StatelessWidget {
  final int currentIndex;
  final ValueChanged<int> onTap;
  final List<MuthbatNavItem> items;

  const MuthbatBottomNav({
    super.key,
    required this.currentIndex,
    required this.onTap,
    required this.items,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.navBackground,
      child: SafeArea(
        top: false,
        child: Container(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
          decoration: BoxDecoration(
            color: AppColors.navBackground,
            border: const Border(
              top: BorderSide(color: AppColors.borderSubtle),
            ),
            boxShadow: [
              BoxShadow(
                color: AppColors.primary.withValues(alpha: 0.08),
                blurRadius: 18,
                offset: const Offset(0, -5),
              ),
            ],
          ),
          child: Directionality(
            textDirection: TextDirection.rtl,
            child: LayoutBuilder(
              builder: (context, constraints) {
                final labelSize = MediaQuery.textScalerOf(
                  context,
                ).scale(AppTypeSize.caption);
                final columns =
                    constraints.maxWidth / items.length < labelSize * 4.4
                    ? 2
                    : items.length;
                return Wrap(
                  runSpacing: 4,
                  children: List.generate(items.length, (index) {
                    final item = items[index];
                    final selected = index == currentIndex;

                    return SizedBox(
                      width: constraints.maxWidth / columns,
                      child: Semantics(
                        button: true,
                        selected: selected,
                        label: item.label,
                        child: InkWell(
                          onTap: () => onTap(index),
                          borderRadius: AppDecorations.roundedMedium,
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 180),
                            curve: Curves.easeOut,
                            constraints: const BoxConstraints(minHeight: 50),
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            margin: const EdgeInsets.symmetric(horizontal: 3),
                            decoration: BoxDecoration(
                              color: selected
                                  ? AppColors.primaryContainer
                                  : AppColors.transparent,
                              borderRadius: AppDecorations.roundedMedium,
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(
                                  item.icon,
                                  size: 21,
                                  color: selected
                                      ? AppColors.primary
                                      : AppColors.navInactive,
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  item.label,
                                  semanticsLabel: '',
                                  textAlign: TextAlign.center,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style:
                                      AppTypography.bodySmall(
                                        color: selected
                                            ? AppColors.primary
                                            : AppColors.navInactive,
                                      ).copyWith(
                                        fontSize: AppTypeSize.caption,
                                        fontWeight: selected
                                            ? FontWeight.w700
                                            : FontWeight.w400,
                                      ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  }),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
