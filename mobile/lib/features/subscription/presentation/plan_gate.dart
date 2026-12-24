import 'package:flutter/material.dart';

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_decorations.dart';
import '../../../app/theme/app_scale.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/database/app_database.dart';
import '../data/subscription_repository.dart';
import 'my_plan_screen.dart';

/// A feature a store's plan may leave out.
enum PlanFeature {
  automation(
    key: 'automation',
    title: 'التذكير التلقائي',
    available: 'متاح',
    icon: Icons.schedule_send_outlined,
    pitch:
        'يذكّر عملاءك بمواعيد السداد وحده، فتحصّل ديونك في وقتها دون متابعة يدوية.',
    benefits: [
      'تذكير قبل موعد الاستحقاق وفي يومه وبعده',
      'رسائل باسم متجرك تصل لعملائك على الجوال',
      'أنت تحدد أوقات الإرسال ونصّ الرسالة',
    ],
  ),
  advancedAccounting(
    key: 'advanced_accounting',
    title: 'المحاسبة المتقدمة',
    available: 'متاحة',
    icon: Icons.account_balance_outlined,
    pitch: 'دفتر محاسبي كامل لمتجرك، يجهّز أرقامك للمحاسب ولإقفال كل فترة.',
    benefits: [
      'قيود يومية يدوية متوازنة',
      'إقفال الفترات المحاسبية',
      'دليل الحسابات وميزان المراجعة',
    ],
  );

  const PlanFeature({
    required this.key,
    required this.title,
    required this.available,
    required this.icon,
    required this.pitch,
    required this.benefits,
  });

  /// The key in a plan's limits and in `business_plan().features`.
  final String key;
  final String title, pitch;

  /// «متاح» or «متاحة», agreeing with [title].
  final String available;
  final IconData icon;
  final List<String> benefits;
}

/// Loads and remembers what each store's plan includes, so screens can lock
/// a feature without a round trip each time. Anything unknown counts as open:
/// the server has the final word.
class PlanGate {
  PlanGate._();

  static final _cache = <String, (PlanAccess, DateTime)>{};
  static const _ttl = Duration(minutes: 5);

  /// [businessId] is the local store id; the server id is looked up here.
  static Future<PlanAccess> load(
    String businessId, {
    SubscriptionRepository? repository,
    bool refresh = false,
  }) async {
    if (businessId.isEmpty) return PlanAccess.open;
    final cached = _cache[businessId];
    if (!refresh &&
        cached != null &&
        DateTime.now().difference(cached.$2) < _ttl) {
      return cached.$1;
    }
    var serverId = businessId;
    try {
      serverId = AppDatabase.instance.accountId != null
          ? (await AppDatabase.instance.getServerId(businessId) ?? businessId)
          : businessId;
      final access = await (repository ?? SubscriptionRepository())
          .businessPlan(serverId);
      _cache[businessId] = (access, DateTime.now());
      return access;
    } catch (_) {
      return cached?.$1 ??
          await SubscriptionRepository.savedBusinessPlan(serverId) ??
          PlanAccess.open;
    }
  }

  /// The last known access, without loading.
  static PlanAccess peek(String businessId) =>
      _cache[businessId]?.$1 ?? PlanAccess.open;

  /// Call after the plan changes (a code, a payment).
  static void invalidate() => _cache.clear();
}

/// The small gold pill on a locked feature: a lock and the plan that opens it.
class PlanLockBadge extends StatelessWidget {
  const PlanLockBadge({super.key, required this.planCode});
  final String? planCode;

  @override
  Widget build(BuildContext context) {
    final name = planDisplayName(planCode);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: AppColors.illustrationGoldBorder,
        borderRadius: BorderRadius.circular(99),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.lock_rounded,
            size: 12,
            color: AppColors.illustrationGoldInk,
          ),
          if (name.isNotEmpty) ...[
            const SizedBox(width: 4),
            Text(
              name,
              style: AppTypography.caption(
                color: AppColors.illustrationGoldInk,
              ).copyWith(fontWeight: FontWeight.w600),
            ),
          ],
        ],
      ),
    );
  }
}

/// Explains a locked feature and leads the owner to «خطتي». Other team
/// members are told to ask the owner.
class UpgradePromptSheet extends StatelessWidget {
  const UpgradePromptSheet({
    super.key,
    required this.feature,
    required this.access,
    required this.canUpgrade,
  });

  final PlanFeature feature;
  final PlanAccess access;
  final bool canUpgrade;

  static Future<void> open(
    BuildContext context, {
    required PlanFeature feature,
    required PlanAccess access,
    required bool canUpgrade,
  }) => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    backgroundColor: AppColors.white,
    builder: (_) => UpgradePromptSheet(
      feature: feature,
      access: access,
      canUpgrade: canUpgrade,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final required = planDisplayName(access.requiredPlanFor(feature.key));
    final current = access.planNameAr.isEmpty
        ? planDisplayName(access.planCode)
        : access.planNameAr;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpace.xl,
          0,
          AppSpace.xl,
          AppSpace.xl,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Container(
                    width: 64,
                    height: 64,
                    decoration: BoxDecoration(
                      color: AppColors.primaryContainer,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Icon(
                      feature.icon,
                      size: 30,
                      color: AppColors.primary,
                    ),
                  ),
                  PositionedDirectional(
                    end: -6,
                    bottom: -6,
                    child: Container(
                      padding: const EdgeInsets.all(5),
                      decoration: BoxDecoration(
                        color: AppColors.illustrationGold,
                        shape: BoxShape.circle,
                        border: Border.all(color: AppColors.white, width: 2),
                      ),
                      child: const Icon(
                        Icons.lock_rounded,
                        size: 14,
                        color: AppColors.white,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: AppSpace.lg),
            Text(
              required.isEmpty
                  ? '${feature.title} غير ${feature.available} في خطتك'
                  : '${feature.title} ${feature.available} من خطة $required',
              textAlign: TextAlign.center,
              style: AppTypography.titleLarge(),
            ),
            const SizedBox(height: AppSpace.sm),
            Text(
              feature.pitch,
              textAlign: TextAlign.center,
              style: AppTypography.bodyMedium(color: AppColors.textSecondary),
            ),
            const SizedBox(height: AppSpace.lg),
            Container(
              padding: const EdgeInsets.all(AppSpace.lg),
              decoration: BoxDecoration(
                color: AppColors.surfaceContainerSoft,
                borderRadius: AppDecorations.roundedMedium,
              ),
              child: Column(
                children: [
                  for (final b in feature.benefits)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.check_circle_rounded,
                            size: 18,
                            color: AppColors.success,
                          ),
                          const SizedBox(width: AppSpace.sm),
                          Expanded(
                            child: Text(
                              b,
                              style: AppTypography.bodySmall(
                                color: AppColors.textPrimary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            if (current.isNotEmpty) ...[
              const SizedBox(height: AppSpace.md),
              Text(
                'خطة المتجر الحالية: $current',
                textAlign: TextAlign.center,
                style: AppTypography.caption(color: AppColors.textMuted),
              ),
            ],
            const SizedBox(height: AppSpace.lg),
            if (canUpgrade)
              FilledButton.icon(
                onPressed: () {
                  Navigator.of(context).pop();
                  MyPlanScreen.open(
                    context,
                    highlightPlan: access.requiredPlanFor(feature.key),
                  );
                },
                icon: const Icon(Icons.workspace_premium_outlined),
                label: Text(
                  required.isEmpty ? 'عرض الخطط' : 'الترقية إلى $required',
                ),
              )
            else
              Container(
                padding: const EdgeInsets.all(AppSpace.md),
                decoration: BoxDecoration(
                  color: AppColors.primaryContainer,
                  borderRadius: AppDecorations.roundedMedium,
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.info_outline_rounded,
                      color: AppColors.primary,
                      size: 20,
                    ),
                    const SizedBox(width: AppSpace.sm),
                    Expanded(
                      child: Text(
                        'الترقية يقوم بها مالك المتجر من «خطتي» في الإعدادات.',
                        style: AppTypography.bodySmall(
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: AppSpace.xs),
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('ليس الآن'),
            ),
          ],
        ),
      ),
    );
  }
}

/// Opens [onOpen] when the store's plan includes [feature], or the upgrade
/// prompt when it does not.
Future<void> openGated(
  BuildContext context, {
  required String businessId,
  required PlanFeature feature,
  required bool canUpgrade,
  required VoidCallback onOpen,
}) async {
  final access = await PlanGate.load(businessId);
  if (!context.mounted) return;
  if (access.allows(feature.key)) {
    onOpen();
  } else {
    await UpgradePromptSheet.open(
      context,
      feature: feature,
      access: access,
      canUpgrade: canUpgrade,
    );
  }
}

/// A notice at the top of a screen whose feature the store's plan leaves out.
class PlanLockedBanner extends StatelessWidget {
  const PlanLockedBanner({
    super.key,
    required this.feature,
    required this.access,
    required this.canUpgrade,
    required this.message,
  });

  final PlanFeature feature;
  final PlanAccess access;
  final bool canUpgrade;
  final String message;

  @override
  Widget build(BuildContext context) {
    final required = planDisplayName(access.requiredPlanFor(feature.key));
    return Container(
      padding: const EdgeInsets.all(AppSpace.md),
      decoration: BoxDecoration(
        color: AppColors.illustrationGoldBorder.withValues(alpha: .55),
        borderRadius: AppDecorations.roundedMedium,
        border: Border.all(color: AppColors.illustrationGoldBorder),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(7),
            decoration: const BoxDecoration(
              color: AppColors.illustrationGold,
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.lock_rounded,
              size: 16,
              color: AppColors.white,
            ),
          ),
          const SizedBox(width: AppSpace.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  required.isEmpty
                      ? '${feature.title} غير ${feature.available} في خطتك'
                      : '${feature.title} ${feature.available} من خطة $required',
                  style: AppTypography.titleSmall(color: AppColors.goldInk),
                ),
                const SizedBox(height: 2),
                Text(
                  message,
                  style: AppTypography.caption(color: AppColors.goldInk),
                ),
                const SizedBox(height: AppSpace.sm),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: FilledButton.tonalIcon(
                    style: FilledButton.styleFrom(
                      backgroundColor: AppColors.white,
                      foregroundColor: AppColors.illustrationGoldInk,
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: () => UpgradePromptSheet.open(
                      context,
                      feature: feature,
                      access: access,
                      canUpgrade: canUpgrade,
                    ),
                    icon: const Icon(
                      Icons.workspace_premium_outlined,
                      size: 18,
                    ),
                    label: Text(canUpgrade ? 'الترقية' : 'التفاصيل'),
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
