import 'package:flutter/material.dart';

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_decorations.dart';
import '../../../app/theme/app_scale.dart';
import '../../../app/theme/app_typography.dart';
import '../data/subscription_repository.dart';

enum PayRoute { code, wallet }

/// What the owner picked: a plan, how long, and how to pay.
class PlanChoice {
  const PlanChoice(this.plan, this.period, this.route);
  final PlanOption plan;
  final String period;
  final PayRoute route;
}

/// Step one of upgrading from a plan card: pick the length, see the total,
/// then pick a way to pay. Pops with a [PlanChoice].
class ChoosePlanSheet extends StatefulWidget {
  const ChoosePlanSheet({
    super.key,
    required this.plan,
    required this.renewing,
    required this.walletsAvailable,
  });

  final PlanOption plan;

  /// The plan is the owner's current one, so this extends it.
  final bool renewing;
  final bool walletsAvailable;

  static Future<PlanChoice?> open(
    BuildContext context, {
    required PlanOption plan,
    required bool renewing,
    required bool walletsAvailable,
  }) => showModalBottomSheet<PlanChoice>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    backgroundColor: AppColors.white,
    builder: (_) => ChoosePlanSheet(
      plan: plan,
      renewing: renewing,
      walletsAvailable: walletsAvailable,
    ),
  );

  @override
  State<ChoosePlanSheet> createState() => _ChoosePlanSheetState();
}

class _ChoosePlanSheetState extends State<ChoosePlanSheet> {
  late final List<String> _periods = [
    for (final p in const ['month', 'quarter', 'year'])
      if (widget.plan.usdFor(p) != null) p,
  ];
  late String _period = _periods.contains('year') ? 'year' : _periods.first;

  static String _usd(double v) =>
      v == v.roundToDouble() ? '${v.toInt()}\$' : '${v.toStringAsFixed(2)}\$';

  int _months(String period) => switch (period) {
    'quarter' => 3,
    'year' => 12,
    _ => 1,
  };

  /// Percent saved against paying month by month.
  int _saving(String period) {
    final month = widget.plan.usdMonth;
    final price = widget.plan.usdFor(period);
    if (month == null || month == 0 || price == null || period == 'month') {
      return 0;
    }
    return (100 - price / (month * _months(period)) * 100).round();
  }

  @override
  Widget build(BuildContext context) {
    final plan = widget.plan;
    final total = plan.usdFor(_period) ?? 0;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(
          AppSpace.xl,
          0,
          AppSpace.xl,
          AppSpace.xl,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.renewing
                  ? 'تجديد خطة ${plan.nameAr}'
                  : 'الاشتراك في خطة ${plan.nameAr}',
              style: AppTypography.titleLarge(),
            ),
            const SizedBox(height: AppSpace.xs),
            Text(
              widget.renewing
                  ? 'تُضاف المدة الجديدة إلى نهاية اشتراكك الحالي.'
                  : 'تبدأ الخطة فور التفعيل، وتعود للمجانية تلقائيًا عند انتهائها دون أي خصم.',
              style: AppTypography.bodySmall(color: AppColors.textSecondary),
            ),
            const SizedBox(height: AppSpace.lg),
            _StepLabel(number: 1, text: 'اختر المدة'),
            const SizedBox(height: AppSpace.sm),
            for (final p in _periods) ...[
              _PeriodOption(
                label: periodLabel(p),
                price: _usd(plan.usdFor(p)!),
                perMonth: p == 'month'
                    ? null
                    : '${_usd(plan.usdFor(p)! / _months(p))} شهريًا',
                saving: _saving(p),
                selected: p == _period,
                onTap: () => setState(() => _period = p),
              ),
              const SizedBox(height: AppSpace.sm),
            ],
            const SizedBox(height: AppSpace.xs),
            Container(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpace.lg,
                vertical: AppSpace.md,
              ),
              decoration: BoxDecoration(
                color: AppColors.primaryContainer,
                borderRadius: AppDecorations.roundedMedium,
              ),
              child: Row(
                children: [
                  Text(
                    'الإجمالي',
                    style: AppTypography.bodyMedium(
                      color: AppColors.textPrimary,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    '${_usd(total)} • ${periodLabel(_period)}',
                    style: AppTypography.titleMedium(color: AppColors.primary),
                  ),
                ],
              ),
            ),
            const SizedBox(height: AppSpace.xl),
            _StepLabel(number: 2, text: 'اختر طريقة الدفع'),
            const SizedBox(height: AppSpace.sm),
            _RouteOption(
              icon: Icons.confirmation_number_outlined,
              title: 'كود تفعيل',
              subtitle:
                  'اطلب من أحد وكلاء مُثبَت كود «${plan.nameAr} — ${periodLabel(_period)}» ثم أدخله هنا.',
              onTap: () => Navigator.of(
                context,
              ).pop(PlanChoice(plan, _period, PayRoute.code)),
            ),
            const SizedBox(height: AppSpace.sm),
            _RouteOption(
              icon: Icons.account_balance_wallet_outlined,
              title: 'تحويل عبر محفظة',
              subtitle: widget.walletsAvailable
                  ? 'حوّل المبلغ لمحفظتنا ثم أرسل رقم العملية، ويُفعَّل بعد التحقق.'
                  : 'يتوفر قريبًا. استخدم كود التفعيل الآن.',
              onTap: widget.walletsAvailable
                  ? () => Navigator.of(
                      context,
                    ).pop(PlanChoice(plan, _period, PayRoute.wallet))
                  : null,
            ),
            const SizedBox(height: AppSpace.lg),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(
                  Icons.verified_user_outlined,
                  size: 16,
                  color: AppColors.textMuted,
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    'لا تجديد تلقائي ولا خصم من حسابك. ديونك ودفعاتك محفوظة في كل الخطط.',
                    textAlign: TextAlign.center,
                    style: AppTypography.caption(color: AppColors.textMuted),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _StepLabel extends StatelessWidget {
  const _StepLabel({required this.number, required this.text});
  final int number;
  final String text;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Container(
        width: 22,
        height: 22,
        alignment: Alignment.center,
        decoration: const BoxDecoration(
          color: AppColors.primary,
          shape: BoxShape.circle,
        ),
        child: Text(
          '$number',
          style: AppTypography.caption(
            color: AppColors.white,
          ).copyWith(fontWeight: FontWeight.w700),
        ),
      ),
      const SizedBox(width: AppSpace.sm),
      Text(text, style: AppTypography.titleSmall(color: AppColors.textPrimary)),
    ],
  );
}

class _PeriodOption extends StatelessWidget {
  const _PeriodOption({
    required this.label,
    required this.price,
    required this.perMonth,
    required this.saving,
    required this.selected,
    required this.onTap,
  });

  final String label, price;
  final String? perMonth;
  final int saving;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: selected ? AppColors.primaryContainer : AppColors.white,
    shape: RoundedRectangleBorder(
      borderRadius: AppDecorations.roundedMedium,
      side: BorderSide(
        color: selected ? AppColors.primary : AppColors.borderLight,
        width: selected ? 1.6 : 1,
      ),
    ),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpace.md,
          vertical: AppSpace.md,
        ),
        child: Row(
          children: [
            Icon(
              selected
                  ? Icons.radio_button_checked_rounded
                  : Icons.radio_button_off_rounded,
              size: 20,
              color: selected ? AppColors.primary : AppColors.textMuted,
            ),
            const SizedBox(width: AppSpace.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        label,
                        style: AppTypography.titleSmall(
                          color: AppColors.textPrimary,
                        ),
                      ),
                      if (saving > 0) ...[
                        const SizedBox(width: AppSpace.sm),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.illustrationGoldBorder,
                            borderRadius: BorderRadius.circular(99),
                          ),
                          child: Text(
                            'وفّر $saving٪',
                            style: AppTypography.caption(
                              color: AppColors.illustrationGoldInk,
                            ).copyWith(fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                    ],
                  ),
                  if (perMonth != null)
                    Text(
                      perMonth!,
                      style: AppTypography.caption(color: AppColors.textMuted),
                    ),
                ],
              ),
            ),
            Text(
              price,
              style: AppTypography.titleMedium(color: AppColors.primary),
            ),
          ],
        ),
      ),
    ),
  );
}

class _RouteOption extends StatelessWidget {
  const _RouteOption({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final String title, subtitle;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    return Material(
      color: enabled ? AppColors.white : AppColors.surfaceContainerSoft,
      shape: RoundedRectangleBorder(
        borderRadius: AppDecorations.roundedMedium,
        side: const BorderSide(color: AppColors.borderLight),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(AppSpace.md),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: enabled
                      ? AppColors.primaryContainer
                      : AppColors.surfaceContainerStrong,
                  borderRadius: BorderRadius.circular(
                    AppDecorations.radiusControl,
                  ),
                ),
                child: Icon(
                  icon,
                  size: 20,
                  color: enabled ? AppColors.primary : AppColors.textMuted,
                ),
              ),
              const SizedBox(width: AppSpace.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: AppTypography.titleSmall(
                        color: enabled
                            ? AppColors.textPrimary
                            : AppColors.textMuted,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: AppTypography.caption(color: AppColors.textMuted),
                    ),
                  ],
                ),
              ),
              if (enabled)
                const Icon(
                  Icons.chevron_right_rounded,
                  color: AppColors.textMuted,
                ),
            ],
          ),
        ),
      ),
    );
  }
}
