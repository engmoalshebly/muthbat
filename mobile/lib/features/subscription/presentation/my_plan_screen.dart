import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../app/router/app_routes.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_decorations.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/services/cloud_error_text.dart';
import '../../support/presentation/account_services_screen.dart';
import '../../../shared/widgets/top_notice.dart';
import '../data/subscription_repository.dart';
import 'payment_sheets.dart';

/// «خطتي»: the owner's plan, what each of their stores uses against it, and
/// the plans available, with activation codes and wallet payments.
class MyPlanScreen extends StatefulWidget {
  const MyPlanScreen({super.key, this.repository});
  final SubscriptionRepository? repository;

  static Future<void> open(BuildContext context) => Navigator.of(
    context,
  ).push(AppRoutes.accountPage(builder: (_) => const MyPlanScreen()));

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

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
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
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = cloudErrorText(e, fallback: 'تعذر تحميل خطتك الآن.');
        _loading = false;
      });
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
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (_loading)
            const Padding(
              padding: EdgeInsets.all(32),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_error != null)
            Column(
              children: [
                const SizedBox(height: 24),
                Text(_error!, textAlign: TextAlign.center),
                const SizedBox(height: 8),
                OutlinedButton(
                  onPressed: () {
                    setState(() => _loading = true);
                    _load();
                  },
                  child: const Text('إعادة المحاولة'),
                ),
              ],
            )
          else
            ..._content(_status!),
        ],
      ),
    ),
  );

  Future<void> _redeem() async {
    final result = await RedeemCodeSheet.open(context, _repository);
    if (result == null || !mounted) return;
    await _load();
    if (!mounted) return;
    TopNotice.of(context).showSnackBar(
      SnackBar(
        content: Text('تم التفعيل. أُضيف ${result.days ?? ''} يومًا إلى اشتراكك.'),
        backgroundColor: AppColors.success,
      ),
    );
  }

  Future<void> _pay(SubscriptionStatus s) async {
    final paid = s.plans.where((p) => !p.isFree).toList();
    if (paid.isEmpty || _methods.isEmpty) return;
    final sent = await PayByWalletSheet.open(
      context,
      repository: _repository,
      plans: paid,
      methods: _methods,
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
    _PlanHeader(status: s),
    const SizedBox(height: 12),
    if (!s.isFounder) ...[
      Row(
        children: [
          Expanded(
            child: FilledButton.icon(
              onPressed: _methods.isEmpty ? null : () => _pay(s),
              icon: const Icon(Icons.account_balance_wallet_outlined),
              label: const Text('ادفع عبر محفظة'),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: OutlinedButton.icon(
              onPressed: _redeem,
              icon: const Icon(Icons.confirmation_number_outlined),
              label: const Text('لدي كود تفعيل'),
            ),
          ),
        ],
      ),
      if (_methods.isEmpty) ...[
        const SizedBox(height: 6),
        Text(
          'الدفع عبر المحافظ سيتوفر قريبًا. يمكنك الآن التفعيل بكود من أحد الوكلاء.',
          style: AppTypography.caption(color: AppColors.textSecondary),
        ),
      ],
      const SizedBox(height: 12),
    ],
    for (final p in _payments) ...[
      _PaymentTile(request: p, plans: s.plans, onCancel: p.isPending ? () => _cancel(p) : null),
      const SizedBox(height: 8),
    ],
    const SizedBox(height: 6),
    for (final usage in s.usage) ...[
      _UsageCard(usage: usage, limits: s.limits, showStoreName: s.usage.length > 1),
      const SizedBox(height: 10),
    ],
    const SizedBox(height: 12),
    Text(
      s.enforced ? 'الخطط المتاحة' : 'الخطط القادمة',
      style: AppTypography.titleMedium(color: AppColors.textPrimary),
    ),
    const SizedBox(height: 4),
    Text(
      'تسجيل الديون والدفعات وعرض حساباتك وتصديرها متاح في كل الخطط دائمًا، والعملاء لا يدفعون شيئًا.',
      style: AppTypography.bodySmall(color: AppColors.textSecondary),
    ),
    const SizedBox(height: 10),
    for (final plan in s.plans) ...[
      _PlanOptionCard(plan: plan, current: plan.code == s.planCode),
      const SizedBox(height: 8),
    ],
    const SizedBox(height: 8),
    OutlinedButton.icon(
      onPressed: () => AccountServicesScreen.open(context, kind: 'support'),
      icon: const Icon(Icons.support_agent_rounded),
      label: const Text('استفسار عن الخطط'),
    ),
  ];
}

class _PlanHeader extends StatelessWidget {
  const _PlanHeader({required this.status});
  final SubscriptionStatus status;

  @override
  Widget build(BuildContext context) {
    final date = DateFormat('yyyy/MM/dd', 'ar');
    final String note;
    if (status.isFounder) {
      note = 'شكرًا لأنك من أوائل مستخدمي مُثبَت. كل الميزات متاحة لك بلا حدود.';
    } else if (status.inGrace && status.graceEndsAt != null) {
      note = 'انتهى اشتراكك، وتبقى ميزاته متاحة حتى ${date.format(status.graceEndsAt!)}.';
    } else if (status.periodEnd != null) {
      note = 'يتجدد أو ينتهي في ${date.format(status.periodEnd!)}.';
    } else {
      note = status.planCode == 'free' ? 'الخطة المجانية بلا تاريخ انتهاء.' : 'بلا تاريخ انتهاء.';
    }
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.primary,
        borderRadius: AppDecorations.roundedMedium,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'خطتك الحالية',
            style: AppTypography.caption(color: AppColors.white70),
          ),
          const SizedBox(height: 4),
          Text(
            status.planNameAr,
            style: AppTypography.titleLarge(color: AppColors.white),
          ),
          const SizedBox(height: 6),
          Text(note, style: AppTypography.bodySmall(color: AppColors.white)),
          if (!status.enforced) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: BoxDecoration(
                color: AppColors.white24,
                borderRadius: BorderRadius.circular(AppDecorations.radiusSmall),
              ),
              child: Text(
                'لا توجد حدود مفعّلة حاليًا على أي حساب.',
                style: AppTypography.caption(color: AppColors.white),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _UsageCard extends StatelessWidget {
  const _UsageCard({
    required this.usage,
    required this.limits,
    required this.showStoreName,
  });
  final BusinessUsage usage;
  final PlanLimits limits;
  final bool showStoreName;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: AppColors.white,
      borderRadius: AppDecorations.roundedMedium,
      border: Border.all(color: AppColors.borderLight),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          showStoreName ? 'الاستخدام — ${usage.businessName}' : 'الاستخدام',
          style: AppTypography.titleSmall(color: AppColors.textPrimary),
        ),
        const SizedBox(height: 10),
        UsageMeter(label: 'العملاء', used: usage.customers, limit: limits.customers),
        UsageMeter(
          label: 'كشوف الحساب هذا الشهر',
          used: usage.statementsThisMonth,
          limit: limits.statementsPerMonth,
        ),
        UsageMeter(label: 'العملات', used: usage.currencies, limit: limits.currencies),
        UsageMeter(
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
  });
  final String label;
  final int used;
  final int? limit;

  @override
  Widget build(BuildContext context) {
    final ratio = limit == null || limit == 0 ? null : (used / limit!).clamp(0.0, 1.0);
    final color = ratio == null
        ? AppColors.primary
        : ratio >= 1
        ? AppColors.error
        : ratio >= .8
        ? AppColors.warning
        : AppColors.primary;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: AppTypography.bodySmall(color: AppColors.textSecondary),
                ),
              ),
              Text(
                limit == null ? '$used • بلا حد' : '$used من $limit',
                style: AppTypography.bodySmall(color: AppColors.textPrimary),
              ),
            ],
          ),
          if (ratio != null) ...[
            const SizedBox(height: 4),
            ClipRRect(
              borderRadius: BorderRadius.circular(AppDecorations.radiusLine),
              child: LinearProgressIndicator(
                value: ratio,
                minHeight: 5,
                color: color,
                backgroundColor: AppColors.surfaceContainerStrong,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _PlanOptionCard extends StatelessWidget {
  const _PlanOptionCard({required this.plan, required this.current});
  final PlanOption plan;
  final bool current;

  String _count(int? n, String unit) => n == null ? '$unit بلا حد' : '$n $unit';

  String _usd(double v) => v == v.roundToDouble() ? '${v.toInt()}\$' : '${v.toStringAsFixed(2)}\$';

  @override
  Widget build(BuildContext context) {
    final l = plan.limits;
    final features = <String>[
      _count(l.customers, 'عميل'),
      l.statementsPerMonth == null
          ? 'كشوف حساب بلا حد'
          : '${l.statementsPerMonth} كشوف شهريًا',
      l.currencies == null ? 'كل العملات' : '${l.currencies} عملات',
      if ((l.businesses ?? 1) > 1) 'حتى ${l.businesses} متاجر',
      if (l.automation) 'تذكير تلقائي',
      if (l.advancedAccounting) 'المحاسبة المتقدمة',
      if (!l.statementWatermark) 'كشوف بدون علامة مائية',
    ];
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: current ? AppColors.primaryContainer : AppColors.white,
        borderRadius: AppDecorations.roundedMedium,
        border: Border.all(
          color: current ? AppColors.primary : AppColors.borderLight,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  current ? '${plan.nameAr} • خطتك' : plan.nameAr,
                  style: AppTypography.titleSmall(color: AppColors.textPrimary),
                ),
              ),
              Text(
                plan.isFree
                    ? 'مجانًا'
                    : '${_usd(plan.usdMonth!)} شهريًا'
                          '${plan.usdYear == null ? '' : ' • ${_usd(plan.usdYear!)} سنويًا'}',
                style: AppTypography.bodySmall(color: AppColors.primary),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            features.join(' • '),
            style: AppTypography.caption(color: AppColors.textSecondary),
          ),
        ],
      ),
    );
  }
}

class _PaymentTile extends StatelessWidget {
  const _PaymentTile({required this.request, required this.plans, this.onCancel});
  final PaymentRequest request;
  final List<PlanOption> plans;
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    final date = DateFormat('yyyy/MM/dd', 'ar');
    final planName = plans
            .where((p) => p.code == request.planCode)
            .map((p) => p.nameAr)
            .firstOrNull ??
        request.planCode;
    final color = switch (request.status) {
      'approved' => AppColors.success,
      'rejected' => AppColors.error,
      'pending' => AppColors.warning,
      _ => AppColors.textMuted,
    };
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AppColors.white,
        borderRadius: AppDecorations.roundedMedium,
        border: Border.all(color: AppColors.borderLight),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'دفعة $planName • ${periodLabel(request.billingPeriod)}',
                  style: AppTypography.titleSmall(color: AppColors.textPrimary),
                ),
              ),
              Text(request.statusLabel, style: AppTypography.caption(color: color)),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '${request.amount.toStringAsFixed(request.amount == request.amount.roundToDouble() ? 0 : 2)} '
            '${request.currencyCode} • عملية ${request.transferReference} • ${date.format(request.createdAt)}',
            style: AppTypography.caption(color: AppColors.textSecondary),
          ),
          if (request.grantedUntil != null)
            Text(
              'مفعّل حتى ${date.format(request.grantedUntil!)}',
              style: AppTypography.caption(color: AppColors.success),
            ),
          if ((request.reviewNote ?? '').isNotEmpty)
            Text(
              'ملاحظة الفريق: ${request.reviewNote}',
              style: AppTypography.caption(color: AppColors.textSecondary),
            ),
          if (onCancel != null)
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: TextButton(onPressed: onCancel, child: const Text('إلغاء الطلب')),
            ),
        ],
      ),
    );
  }
}
