import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:muthbat/app/theme/app_decorations.dart';
import 'package:muthbat/app/theme/app_scale.dart';

import '../../../../app/theme/app_colors.dart';

/// The customer / merchant switch on sign-in and sign-up.
///
/// A quiet segmented bar: a white thumb glides to the chosen side and only
/// the text colour changes. Anywhere on a half selects it, and a sideways
/// swipe switches too.
class AuthRoleTabs extends StatelessWidget {
  const AuthRoleTabs({
    super.key,
    required this.customerSelected,
    required this.onChanged,
  });

  final bool customerSelected;
  final ValueChanged<bool>? onChanged;

  static const _duration = Duration(milliseconds: 220);
  static const _curve = Curves.easeOutCubic;

  void _select(bool customer) {
    if (onChanged == null || customer == customerSelected) return;
    HapticFeedback.selectionClick();
    onChanged!(customer);
  }

  @override
  Widget build(BuildContext context) {
    final rtl = Directionality.of(context) == TextDirection.rtl;
    return LayoutBuilder(
      builder: (context, box) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        // The customer half is the start side: the right one in Arabic.
        onTapUp: (d) => _select((d.localPosition.dx > box.maxWidth / 2) == rtl),
        onHorizontalDragEnd: (d) {
          final v = d.primaryVelocity ?? 0;
          if (v.abs() < 80) return;
          _select((v > 0) == rtl);
        },
        child: Container(
          height: 46,
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            color: AppColors.borderLight.withValues(alpha: .7),
            borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
          ),
          child: Stack(
            children: [
              AnimatedAlign(
                duration: _duration,
                curve: _curve,
                alignment: customerSelected
                    ? AlignmentDirectional.centerStart
                    : AlignmentDirectional.centerEnd,
                child: FractionallySizedBox(
                  widthFactor: .5,
                  heightFactor: 1,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: AppColors.white,
                      borderRadius: BorderRadius.circular(
                        AppDecorations.radiusSmall + 2,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: AppColors.primaryDark.withValues(alpha: .10),
                          blurRadius: 6,
                          offset: const Offset(0, 2),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              Row(children: [_label(customer: true), _label(customer: false)]),
            ],
          ),
        ),
      ),
    );
  }

  Widget _label({required bool customer}) {
    final selected = customerSelected == customer;
    final color = selected ? AppColors.primary : AppColors.textMuted;
    return Expanded(
      child: Semantics(
        button: true,
        selected: selected,
        onTap: onChanged == null ? null : () => _select(customer),
        child: TweenAnimationBuilder<Color?>(
          tween: ColorTween(end: color),
          duration: _duration,
          // One weight for both states, so the text never jumps.
          builder: (_, c, _) => Center(
            child: Text(
              customer ? 'حساب زبون' : 'حساب تاجر',
              style: TextStyle(
                fontSize: AppTypeSize.label,
                color: c,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
