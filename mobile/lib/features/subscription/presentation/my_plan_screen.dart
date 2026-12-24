import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../app/router/app_routes.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_decorations.dart';
import '../../../app/theme/app_scale.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/services/cloud_error_text.dart';
import '../../../core/security/cloud_session.dart';
import '../../../shared/widgets/offline_note.dart';
import '../../../shared/widgets/home_components.dart';
import '../../../shared/widgets/top_notice.dart';
import '../../support/presentation/account_services_screen.dart';
import '../data/subscription_repository.dart';
import 'choose_plan_sheet.dart';
import 'payment_sheets.dart';
import 'plan_gate.dart';

/// «خطتي»: the owner's plan, what each of their stores uses against it, and
/// the plans available, with activation codes and wallet payments.
class MyPlanScreen extends StatefulWidget {
  const MyPlanScreen({super.key, this.repository, this.highlightPlan});
  final SubscriptionRepository? repository;

  /// A plan to point out and scroll to, e.g. the one that opens a feature.
  final String? highlightPlan;

  static Future<void> open(BuildContext context, {String? highlightPlan}) =>
      Navigator.of(context).push(
        AppRoutes.accountPage(
          builder: (_) => MyPlanScreen(highlightPlan: highlightPlan),
        ),
      );

  @override
  State<MyPlanScreen> createState() => _MyPlanScreenState();
}

class _MyPlanScreenState extends State<MyPlanScreen> {
  late final _repository = widget.repository ?? SubscriptionRepository();
  SubscriptionStatus? _status;
  List<PaymentMethod> _methods = const [];
  List<PaymentRequest> _payments = const [];
  String? _error;
  bool _loading = true;
  bool _offline = false, _signIn = false;
  final _highlightKey = GlobalKey();
  bool _scrolledToHighlight = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (_status == null) {
      final saved = await SubscriptionRepository.saved();
      if (!mounted) return;
      if (saved != null) {
        setState(() {
          _status = saved;
          _loading = false;
        });
      }
    }
    try {
      await openCloudSession(injected: widget.repository != null);
      final status = await _repository.load();
      // Wallets and past payments are extras: the plan still shows without them.
      final methods = await _repository.paymentMethods().catchError(
        (_) => const <PaymentMethod>[],
      );
      final payments = await _repository.payments().catchError(
        (_) => const <PaymentRequest>[],
      );
      if (!mounted) return;
      setState(() {
        _status = status;
        _methods = methods;
        _payments = payments;
        _error = null;
        _offline = false;
        _loading = false;
      });
      _scrollToHighlight();
    } catch (e) {
      if (!mounted) return;
      final signIn = await needsSignIn(e);
      if (!mounted) return;
      final waiting = isWaitingForConnection(e);
      setState(() {
        _offline = waiting;
        _signIn = signIn;
        _error = waiting
            ? null
            : cloudErrorText(e, fallback: 'تعذر تحميل خطتك الآن.');
        _loading = false;
      });
      _scrollToHighlight();
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: AppColors.backgroundLight,
    appBar: AppBar(
      backgroundColor: AppColors.backgroundLight,
      title: const Text('خطتي'),
    ),
    body: RefreshIndicator(
      onRefresh: _load,
      child: _loading
          ? ListView(
              children: const [
                SizedBox(height: 160),
                Center(child: CircularProgressIndicator()),
              ],
            )
          : _error != null
          ? ListView(
              padding: const EdgeInsets.all(AppSpace.xxl),
              children: [
                const SizedBox(height: 80),
                const Icon(
                  Icons.cloud_off_rounded,
                  size: 44,
                  color: AppColors.textMuted,
                ),
                const SizedBox(height: AppSpace.md),
                Text(
                  _error!,
                  textAlign: TextAlign.center,
                  style: AppTypography.bodyMedium(),
                ),
                const SizedBox(height: AppSpace.lg),
                Center(
                  child: OutlinedButton.icon(
                    onPressed: () {
                      setState(() => _loading = true);
                      _load();
                    },
                    icon: const Icon(Icons.refresh_rounded),
                    label: const Text('إعادة المحاولة'),
                  ),
                ),
              ],
            )
          : _status == null
          ? OfflinePlaceholder(onRefresh: _load, signIn: _signIn)
          : ListView(
              padding: const EdgeInsets.fromLTRB(
                AppSpace.lg,
                AppSpace.xs,
                AppSpace.lg,
                AppSpace.section,
              ),
              children: [
                if (_offline)
                  OfflineNote(
                    _signIn
                        ? OfflineNote.signIn
                        : '${OfflineNote.savedCopy} التفعيل والدفع يحتاجان إنترنت.',
                  ),
                ..._content(_status!),
              ],
            ),
    ),
  );

  void _scrollToHighlight() {
    if (_scrolledToHighlight || widget.highlightPlan == null) return;
    _scrolledToHighlight = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = _highlightKey.currentContext;
      if (target != null) {
        Scrollable.ensureVisible(
          target,
          alignment: 0.15,
          duration: const Duration(milliseconds: 450),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  /// Tapping a plan card: pick a length and a way to pay, then go on to the
  /// code or wallet sheet.
  Future<void> _choose(SubscriptionStatus s, PlanOption plan) async {
    final messenger = TopNotice.of(context);
    if (s.isFounder) {
      messenger.showSnackBar(
        const SnackBar(
          content: Text(
            'خطتك الحالية تشمل كل الميزات بلا حدود، فلا حاجة للترقية الآن.',
          ),
        ),
      );
      return;
    }
    if (plan.isFree) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            s.planCode == 'free'
                ? 'أنت على الخطة المجانية.'
                : 'تعود للخطة المجانية تلقائيًا عند انتهاء اشتراكك، دون أي إجراء.',
          ),
        ),
      );
      return;
    }
    if (!await requireInternet(context) || !mounted) return;
    final choice = await ChoosePlanSheet.open(
      context,
      plan: plan,
      renewing: plan.code == s.planCode,
      walletsAvailable: _methods.isNotEmpty,
    );
    if (choice == null || !mounted) return;
    switch (choice.route) {
      case PayRoute.code:
        await _redeem();
      case PayRoute.wallet:
        await _pay(s, plan: choice.plan, period: choice.period);
    }
  }

  Future<void> _redeem() async {
    if (!await requireInternet(context) || !mounted) return;
    final result = await RedeemCodeSheet.open(context, _repository);
    if (result == null || !mounted) return;
    PlanGate.invalidate();
    await _load();
    if (!mounted) return;
    TopNotice.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'تم التفعيل. أُضيف ${result.days ?? ''} يومًا إلى اشتراكك.',
        ),
        backgroundColor: AppColors.success,
      ),
    );
  }

  Future<void> _pay(
    SubscriptionStatus s, {
    PlanOption? plan,
    String? period,
  }) async {
    final paid = s.plans.where((p) => !p.isFree).toList();
    if (paid.isEmpty || _methods.isEmpty) return;
    if (!await requireInternet(context) || !mounted) return;
    final sent = await PayByWalletSheet.open(
      context,
      repository: _repository,
      plans: paid,
      methods: _methods,
      initialPlan: plan?.code,
      initialPeriod: period,
    );
    if (sent != true || !mounted) return;
    await _load();
    if (!mounted) return;
    TopNotice.of(context).showSnackBar(
      const SnackBar(
        content: Text('أُرسل طلبك. سيُفعَّل الاشتراك بعد التحقق من التحويل.'),
        backgroundColor: AppColors.success,
      ),
    );
  }

  Future<void> _cancel(PaymentRequest request) async {
    if (!await requireInternet(context)) return;
    try {
      await _repository.cancelPayment(request.id);
      await _load();
    } catch (e) {
      if (!mounted) return;
      TopNotice.of(context).showSnackBar(
        SnackBar(content: Text(SubscriptionRepository.errorText(e))),
      );
    }
  }

  List<Widget> _content(SubscriptionStatus s) => [
    _PlanHero(status: s),
    if (!s.isFounder) ...[
      const SizedBox(height: AppSpace.lg),
      Row(
        children: [
          Expanded(
            child: _ActionTile(
              icon: Icons.confirmation_number_outlined,
              title: 'تفعيل بكود',
              subtitle: 'من أحد وكلاء مُثبَت',
              onTap: _redeem,
            ),
          ),
          const SizedBox(width: AppSpace.md),
          Expanded(
            child: _ActionTile(
              icon: Icons.account_balance_wallet_outlined,
              title: 'الدفع بمحفظة',
              subtitle: _methods.isNotEmpty
                  ? 'تحويل ثم تأكيد'
                  : _offline
                  ? 'يحتاج إنترنت'
                  : 'يتوفر قريبًا',
              onTap: _methods.isEmpty ? null : () => _pay(s),
            ),
          ),
        ],
      ),
    ],
    if (_payments.isNotEmpty) ...[
      const SizedBox(height: AppSpace.xxl),
      const HomeSectionTitle('طلبات الدفع', inset: false),
      const SizedBox(height: AppSpace.md),
      for (final p in _payments) ...[
        _PaymentTile(
          request: p,
          plans: s.plans,
          onCancel: p.isPending ? () => _cancel(p) : null,
        ),
        const SizedBox(height: AppSpace.sm),
      ],
    ],
    for (final usage in s.usage) ...[
      const SizedBox(height: AppSpace.xxl),
      HomeSectionTitle(
        s.usage.length > 1 ? 'الاستخدام — ${usage.businessName}' : 'الاستخدام',
        inset: false,
      ),
      const SizedBox(height: AppSpace.md),
      _UsageCard(usage: usage, limits: s.limits),
    ],
    const SizedBox(height: AppSpace.xxl),
    HomeSectionTitle(
      s.enforced ? 'الخطط المتاحة' : 'الخطط القادمة',
      inset: false,
    ),
    const SizedBox(height: AppSpace.md),
    for (final plan in s.plans) ...[
      _PlanOptionCard(
        key: plan.code == widget.highlightPlan ? _highlightKey : null,
        plan: plan,
        current: plan.code == s.planCode,
        highlighted:
            plan.code == widget.highlightPlan && plan.code != s.planCode,
        // Founders keep everything, and the free plan needs no action.
        actionLabel: s.isFounder || plan.isFree
            ? null
            : plan.code == s.planCode
            ? 'تجديد الاشتراك'
            : 'اختر خطة ${plan.nameAr}',
        onTap: () => _choose(s, plan),
      ),
      const SizedBox(height: AppSpace.md),
    ],
    const SizedBox(height: AppSpace.xs),
    const _PromiseCard(),
    const SizedBox(height: AppSpace.lg),
    Center(
      child: TextButton.icon(
        onPressed: () => AccountServicesScreen.open(context, kind: 'support'),
        icon: const Icon(Icons.support_agent_rounded, size: 20),
        label: const Text('لديك سؤال عن الخطط؟ تواصل معنا'),
      ),
    ),
  ];
}

/// The green card on top: plan name, its state and how long it has left.
class _PlanHero extends StatelessWidget {
  const _PlanHero({required this.status});
  final SubscriptionStatus status;

  @override
  Widget build(BuildContext context) {
    final date = DateFormat('d MMMM yyyy', 'ar');
    final end = status.inGrace ? status.graceEndsAt : status.periodEnd;
    final hoursLeft = end?.difference(DateTime.now()).inHours;
    final daysLeft = hoursLeft == null
        ? null
        : hoursLeft <= 0
        ? 0
        : (hoursLeft / 24).ceil();

    final (String badge, IconData badgeIcon) = status.isFounder
        ? ('مؤسس', Icons.auto_awesome_rounded)
        : status.inGrace
        ? ('فترة سماح', Icons.schedule_rounded)
        : status.planCode == 'free'
        ? ('مجانية', Icons.check_circle_outline_rounded)
        : ('نشطة', Icons.check_circle_rounded);

    final String note;
    if (status.isFounder) {
      note =
          'شكرًا لأنك من أوائل مستخدمي مُثبَت. كل الميزات متاحة لك بلا حدود.';
    } else if (status.inGrace && end != null) {
      note = 'انتهى اشتراكك، وتبقى ميزاته متاحة حتى ${date.format(end)}.';
    } else if (end != null) {
      note = 'ينتهي في ${date.format(end)}';
    } else {
      note = 'بلا تاريخ انتهاء.';
    }

    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: AppColors.primary,
        borderRadius: AppDecorations.roundedLarge,
        boxShadow: AppDecorations.elevatedShadow,
      ),
      child: Stack(
        children: [
          // The same soft rings as the home balance cards.
          PositionedDirectional(end: -60, top: -70, child: _ring(190, .07)),
          PositionedDirectional(
            start: -50,
            bottom: -100,
            child: _ring(170, .05),
          ),
          Padding(
            padding: const EdgeInsets.all(AppSpace.xl),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        color: AppColors.white.withValues(alpha: .14),
                        borderRadius: BorderRadius.circular(
                          AppDecorations.radiusControl,
                        ),
                      ),
                      child: const Icon(
                        Icons.workspace_premium_rounded,
                        color: AppColors.accentGoldLight,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: AppSpace.sm),
                    Expanded(
                      child: Text(
                        'خطتك الحالية',
                        style: AppTypography.bodyMedium(
                          color: AppColors.white70,
                        ),
                      ),
                    ),
                    _Pill(
                      icon: badgeIcon,
                      label: badge,
                      background: AppColors.white.withValues(alpha: .16),
                      foreground: AppColors.white,
                    ),
                  ],
                ),
                const SizedBox(height: AppSpace.lg),
                Text(
                  status.planNameAr,
                  style: AppTypography.displayMedium(color: AppColors.white),
                ),
                const SizedBox(height: AppSpace.xs),
                Text(
                  note,
                  style: AppTypography.bodyMedium(color: AppColors.white),
                ),
                if (daysLeft != null && !status.isFounder) ...[
                  const SizedBox(height: AppSpace.lg),
                  Text(
                    daysLeft == 0 ? 'ينتهي اليوم' : 'متبقٍ $daysLeft يومًا',
                    style: AppTypography.caption(color: AppColors.white70),
                  ),
                  const SizedBox(height: 6),
                  ClipRRect(
                    borderRadius: AppDecorations.roundedPill,
                    child: LinearProgressIndicator(
                      // Paid periods run from a month to a year: measure
                      // against a year so a fresh month reads as short.
                      value: (daysLeft / 365).clamp(0.02, 1.0),
                      minHeight: 6,
                      color: AppColors.accentGoldLight,
                      backgroundColor: AppColors.white.withValues(alpha: .18),
                    ),
                  ),
                ],
                if (!status.enforced) ...[
                  const SizedBox(height: AppSpace.lg),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpace.md,
                      vertical: AppSpace.sm,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.primaryDark.withValues(alpha: .55),
                      borderRadius: BorderRadius.circular(
                        AppDecorations.radiusControl,
                      ),
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.lock_open_rounded,
                          size: 16,
                          color: AppColors.white70,
                        ),
                        const SizedBox(width: AppSpace.sm),
                        Expanded(
                          child: Text(
                            'كل الميزات مفتوحة حاليًا، ولا توجد حدود مفعّلة.',
                            style: AppTypography.caption(
                              color: AppColors.white,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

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

class _Pill extends StatelessWidget {
  const _Pill({
    required this.label,
    required this.background,
    required this.foreground,
    this.icon,
  });
  final String label;
  final IconData? icon;
  final Color background, foreground;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
    decoration: BoxDecoration(
      color: background,
      borderRadius: AppDecorations.roundedPill,
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (icon != null) ...[
          Icon(icon, size: 14, color: foreground),
          const SizedBox(width: 4),
        ],
        Text(label, style: AppTypography.caption(color: foreground)),
      ],
    ),
  );
}

/// One of the two ways to subscribe, as a card with an icon.
class _ActionTile extends StatelessWidget {
  const _ActionTile({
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
    return DecoratedBox(
      decoration: BoxDecoration(
        color: enabled ? AppColors.white : AppColors.surfaceContainerSoft,
        borderRadius: AppDecorations.roundedMedium,
        border: Border.all(
          color: enabled ? AppColors.borderLight : AppColors.borderSubtle,
        ),
        boxShadow: enabled ? AppDecorations.cardShadow : null,
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onTap,
          customBorder: RoundedRectangleBorder(
            borderRadius: AppDecorations.roundedMedium,
          ),
          child: Padding(
            padding: const EdgeInsets.all(AppSpace.md),
            child: Row(
              children: [
                Container(
                  width: 42,
                  height: 42,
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
                    size: 22,
                    color: enabled ? AppColors.primary : AppColors.textMuted,
                  ),
                ),
                const SizedBox(width: AppSpace.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTypography.titleSmall(
                          color: enabled
                              ? AppColors.textPrimary
                              : AppColors.textMuted,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTypography.caption(
                          color: AppColors.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _UsageCard extends StatelessWidget {
  const _UsageCard({required this.usage, required this.limits});
  final BusinessUsage usage;
  final PlanLimits limits;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.fromLTRB(
      AppSpace.lg,
      AppSpace.lg,
      AppSpace.lg,
      AppSpace.xs,
    ),
    decoration: BoxDecoration(
      color: AppColors.white,
      borderRadius: AppDecorations.roundedMedium,
      border: Border.all(color: AppColors.borderLight),
      boxShadow: AppDecorations.cardShadow,
    ),
    child: Column(
      children: [
        UsageMeter(
          icon: Icons.people_alt_outlined,
          label: 'العملاء',
          used: usage.customers,
          limit: limits.customers,
        ),
        UsageMeter(
          icon: Icons.description_outlined,
          label: 'كشوف الحساب هذا الشهر',
          used: usage.statementsThisMonth,
          limit: limits.statementsPerMonth,
        ),
        UsageMeter(
          icon: Icons.currency_exchange_rounded,
          label: 'العملات',
          used: usage.currencies,
          limit: limits.currencies,
        ),
        UsageMeter(
          icon: Icons.cloud_outlined,
          label: 'المرفقات (ميغابايت)',
          used: usage.storageMb.ceil(),
          limit: limits.storageMb,
        ),
      ],
    ),
  );
}

/// One "used of limit" row; shows «بلا حد» when the plan has no limit.
class UsageMeter extends StatelessWidget {
  const UsageMeter({
    super.key,
    required this.label,
    required this.used,
    required this.limit,
    this.icon,
  });
  final String label;
  final int used;
  final int? limit;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final ratio = limit == null || limit == 0
        ? null
        : (used / limit!).clamp(0.0, 1.0);
    final color = ratio == null
        ? AppColors.primary
        : ratio >= 1
        ? AppColors.error
        : ratio >= .8
        ? AppColors.warning
        : AppColors.primary;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpace.lg),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (icon != null) ...[
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: AppColors.backgroundLight,
                borderRadius: BorderRadius.circular(AppDecorations.radiusSmall),
              ),
              child: Icon(icon, size: 18, color: AppColors.textSecondary),
            ),
            const SizedBox(width: AppSpace.md),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        label,
                        style: AppTypography.bodyMedium(
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ),
                    Text(
                      limit == null ? '$used • بلا حد' : '$used من $limit',
                      style: AppTypography.bodySmall(
                        color: ratio == null ? AppColors.textMuted : color,
                      ).copyWith(fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
                if (ratio != null) ...[
                  const SizedBox(height: 6),
                  ClipRRect(
                    borderRadius: AppDecorations.roundedPill,
                    child: LinearProgressIndicator(
                      // A sliver of colour so a small use still shows.
                      value: ratio == 0 ? 0 : ratio.clamp(0.02, 1.0),
                      minHeight: 6,
                      color: color,
                      backgroundColor: AppColors.surfaceContainerSoft,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PlanOptionCard extends StatelessWidget {
  const _PlanOptionCard({
    super.key,
    required this.plan,
    required this.current,
    required this.onTap,
    this.highlighted = false,
    this.actionLabel,
  });
  final PlanOption plan;
  final bool current, highlighted;
  final VoidCallback onTap;

  /// The button under the features; none for the free plan or founders.
  final String? actionLabel;

  static String _usd(double v) =>
      v == v.roundToDouble() ? '${v.toInt()}' : v.toStringAsFixed(2);

  IconData get _icon => switch (plan.code) {
    'free' => Icons.eco_outlined,
    'merchant' => Icons.storefront_outlined,
    'pro' => Icons.rocket_launch_outlined,
    'wholesale' => Icons.warehouse_outlined,
    _ => Icons.workspace_premium_outlined,
  };

  @override
  Widget build(BuildContext context) {
    final l = plan.limits;
    final features = <String>[
      l.customers == null ? 'عملاء بلا حد' : '${l.customers} عميل',
      l.statementsPerMonth == null
          ? 'كشوف بلا حد'
          : '${l.statementsPerMonth} كشوف شهريًا',
      l.currencies == null ? 'كل العملات' : '${l.currencies} عملات',
      if ((l.businesses ?? 1) > 1) 'حتى ${l.businesses} متاجر',
      if (l.automation) 'تذكير تلقائي',
      if (l.advancedAccounting) 'المحاسبة المتقدمة',
      if (!l.statementWatermark) 'بدون علامة مائية',
    ];
    final yearSaving = plan.usdMonth != null && plan.usdYear != null
        ? (100 - plan.usdYear! / (plan.usdMonth! * 12) * 100).round()
        : 0;

    final borderColor = highlighted
        ? AppColors.illustrationGold
        : current
        ? AppColors.primary
        : AppColors.borderLight;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: AppColors.white,
        borderRadius: AppDecorations.roundedMedium,
        border: Border.all(
          color: borderColor,
          width: current || highlighted ? 1.6 : 1,
        ),
        boxShadow: current || highlighted ? AppDecorations.cardShadow : null,
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onTap,
          customBorder: RoundedRectangleBorder(
            borderRadius: AppDecorations.roundedMedium,
          ),
          child: Padding(
            padding: const EdgeInsets.all(AppSpace.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (highlighted) ...[
                  const _Pill(
                    label: 'تفتح الميزة التي طلبتها',
                    background: AppColors.illustrationGoldBorder,
                    foreground: AppColors.illustrationGoldInk,
                  ),
                  const SizedBox(height: AppSpace.md),
                ],
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: current
                            ? AppColors.primary
                            : AppColors.primaryContainer,
                        borderRadius: BorderRadius.circular(
                          AppDecorations.radiusControl,
                        ),
                      ),
                      child: Icon(
                        _icon,
                        size: 21,
                        color: current ? AppColors.white : AppColors.primary,
                      ),
                    ),
                    const SizedBox(width: AppSpace.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  plan.nameAr,
                                  style: AppTypography.titleMedium(),
                                ),
                              ),
                              if (current) ...[
                                const SizedBox(width: AppSpace.sm),
                                const _Pill(
                                  label: 'خطتك',
                                  background: AppColors.primaryContainer,
                                  foreground: AppColors.primary,
                                ),
                              ],
                            ],
                          ),
                          if (plan.isFree)
                            Text(
                              'للبداية وللمحلات الصغيرة',
                              style: AppTypography.caption(
                                color: AppColors.textMuted,
                              ),
                            )
                          else if (plan.usdYear != null)
                            Text(
                              '${_usd(plan.usdYear!)}\$ سنويًا'
                              '${yearSaving > 0 ? ' • وفّر $yearSaving٪' : ''}',
                              style: AppTypography.caption(
                                color: AppColors.textMuted,
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: AppSpace.sm),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          '${plan.usdMonth == null ? '0' : _usd(plan.usdMonth!)}\$',
                          style: AppTypography.titleLarge(
                            color: AppColors.primary,
                          ),
                        ),
                        Text(
                          plan.isFree ? 'دائمًا' : 'شهريًا',
                          style: AppTypography.caption(
                            color: AppColors.textMuted,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: AppSpace.md),
                const Divider(height: 1, color: AppColors.borderSubtle),
                const SizedBox(height: AppSpace.md),
                LayoutBuilder(
                  builder: (context, box) => Wrap(
                    runSpacing: AppSpace.sm,
                    children: [
                      for (final f in features)
                        SizedBox(
                          width: box.maxWidth / 2,
                          child: Row(
                            children: [
                              const Icon(
                                Icons.check_circle_rounded,
                                size: 16,
                                color: AppColors.success,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  f,
                                  style: AppTypography.caption(
                                    color: AppColors.textSecondary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
                if (actionLabel != null) ...[
                  const SizedBox(height: AppSpace.lg),
                  SizedBox(
                    width: double.infinity,
                    child: current
                        ? OutlinedButton(
                            onPressed: onTap,
                            child: Text(actionLabel!),
                          )
                        : FilledButton(
                            onPressed: onTap,
                            child: Text(actionLabel!),
                          ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// What every plan keeps, said once under the plans.
class _PromiseCard extends StatelessWidget {
  const _PromiseCard();

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(AppSpace.lg),
    decoration: BoxDecoration(
      color: AppColors.primaryContainer,
      borderRadius: AppDecorations.roundedMedium,
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Icon(Icons.verified_user_outlined, color: AppColors.primary),
        const SizedBox(width: AppSpace.md),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'متاح في كل الخطط دائمًا',
                style: AppTypography.titleSmall(color: AppColors.textPrimary),
              ),
              const SizedBox(height: 4),
              Text(
                'تسجيل الديون والدفعات، وعرض حساباتك وتصديرها، لا يتوقف أبدًا. '
                'وعملاؤك لا يدفعون شيئًا.',
                style: AppTypography.bodySmall(color: AppColors.textSecondary),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

class _PaymentTile extends StatelessWidget {
  const _PaymentTile({
    required this.request,
    required this.plans,
    this.onCancel,
  });
  final PaymentRequest request;
  final List<PlanOption> plans;
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    final date = DateFormat('yyyy/MM/dd', 'ar');
    final planName =
        plans
            .where((p) => p.code == request.planCode)
            .map((p) => p.nameAr)
            .firstOrNull ??
        request.planCode;
    final (Color fg, Color bg, IconData icon) = switch (request.status) {
      'approved' => (
        AppColors.success,
        AppColors.successLight,
        Icons.check_circle_rounded,
      ),
      'rejected' => (
        AppColors.error,
        AppColors.errorLight,
        Icons.cancel_rounded,
      ),
      'pending' => (
        AppColors.warning,
        AppColors.warningLight,
        Icons.hourglass_top_rounded,
      ),
      _ => (
        AppColors.textMuted,
        AppColors.surfaceContainerSoft,
        Icons.remove_circle_outline,
      ),
    };
    final amount = request.amount.toStringAsFixed(
      request.amount == request.amount.roundToDouble() ? 0 : 2,
    );
    return Container(
      padding: const EdgeInsets.all(AppSpace.md),
      decoration: BoxDecoration(
        color: AppColors.white,
        borderRadius: AppDecorations.roundedMedium,
        border: Border.all(color: AppColors.borderLight),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
            ),
            child: Icon(icon, size: 20, color: fg),
          ),
          const SizedBox(width: AppSpace.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '$planName • ${periodLabel(request.billingPeriod)}',
                        style: AppTypography.titleSmall(
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ),
                    _Pill(
                      label: request.statusLabel,
                      background: bg,
                      foreground: fg,
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  '$amount ${request.currencyCode} • عملية ${request.transferReference}'
                  ' • ${date.format(request.createdAt)}',
                  style: AppTypography.caption(color: AppColors.textMuted),
                ),
                if (request.grantedUntil != null)
                  Text(
                    'مفعّل حتى ${date.format(request.grantedUntil!)}',
                    style: AppTypography.caption(color: AppColors.success),
                  ),
                if ((request.reviewNote ?? '').isNotEmpty)
                  Text(
                    'ملاحظة الفريق: ${request.reviewNote}',
                    style: AppTypography.caption(
                      color: AppColors.textSecondary,
                    ),
                  ),
                if (onCancel != null)
                  Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: TextButton(
                      onPressed: onCancel,
                      child: const Text('إلغاء الطلب'),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
