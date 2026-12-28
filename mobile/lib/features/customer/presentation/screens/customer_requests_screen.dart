import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/router/app_routes.dart';
import '../../../../app/theme/app_colors.dart';
import '../../../../app/theme/app_decorations.dart';
import '../../../../app/theme/app_typography.dart';
import '../../../../shared/widgets/empty_state.dart';
import '../../../../shared/widgets/top_notice.dart';
import '../../../profiles/presentation/profile_sharing_card.dart';
import '../../data/models/customer_summary_model.dart';
import '../controllers/customer_controller.dart';

/// What waits for the customer's own answer: stores asking to be linked, and
/// the one question about showing their profile.
class WaitingRequests {
  const WaitingRequests({required this.links, required this.asksSharing});

  factory WaitingRequests.of(WidgetRef ref) {
    final links = ref.watch(
      customerControllerProvider.select((s) => s.linkRequests),
    );
    final linked = ref.watch(
      customerControllerProvider.select((s) => s.summaries.isNotEmpty),
    );
    final sharing = ref.watch(profileSharingProvider);
    return WaitingRequests(
      links: links,
      // Asked only of someone a store already knows, and only once read.
      asksSharing: linked && sharing != null && !sharing.answered,
    );
  }

  final List<CustomerLinkRequestModel> links;
  final bool asksSharing;

  int get count => links.length + (asksSharing ? 1 : 0);

  String get title => switch (count) {
    1 => 'طلب واحد بانتظار ردك',
    2 => 'طلبان بانتظار ردك',
    <= 10 => '$count طلبات بانتظار ردك',
    _ => '$count طلبًا بانتظار ردك',
  };

  String get summary => [
    if (links.isNotEmpty)
      switch (links.length) {
        1 => 'ربط من ${links.first.businessName}',
        2 => 'ربط من متجرين',
        <= 10 => 'ربط من ${links.length} متاجر',
        _ => 'ربط من ${links.length} متجرًا',
      },
    if (asksSharing) 'سؤال عن ظهور بياناتك',
  ].join(' • ');
}

/// One quiet line on the home page for everything that waits; takes no room
/// when nothing does.
class CustomerRequestsStrip extends ConsumerWidget {
  const CustomerRequestsStrip({super.key, this.padding});

  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final waiting = WaitingRequests.of(ref);
    if (waiting.count == 0) return const SizedBox.shrink();
    final radius = BorderRadius.circular(AppDecorations.radiusMedium);
    return Padding(
      padding: padding ?? const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Material(
        color: AppColors.white,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: const BorderSide(color: AppColors.borderLight),
        ),
        child: InkWell(
          borderRadius: radius,
          onTap: () => CustomerRequestsScreen.open(context),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: AppColors.primary.withValues(alpha: .08),
                    borderRadius: BorderRadius.circular(
                      AppDecorations.radiusControl,
                    ),
                  ),
                  child: const Icon(
                    Icons.inbox_outlined,
                    size: 20,
                    color: AppColors.primary,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        waiting.title,
                        style: AppTypography.titleSmall(
                          color: AppColors.textPrimary,
                        ),
                      ),
                      Text(
                        waiting.summary,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTypography.caption(
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  constraints: const BoxConstraints(minWidth: 22),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.debtRed,
                    borderRadius: BorderRadius.circular(
                      AppDecorations.radiusPill,
                    ),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    '${waiting.count}',
                    style: AppTypography.caption(
                      color: AppColors.white,
                    ).copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
                const SizedBox(width: 4),
                const Icon(
                  Icons.chevron_left_rounded,
                  color: AppColors.textMuted,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The page the strip opens: each waiting request with its answer buttons.
class CustomerRequestsScreen extends ConsumerStatefulWidget {
  const CustomerRequestsScreen({super.key});

  static Future<void> open(BuildContext context) => Navigator.of(
    context,
  ).push(AppRoutes.accountPage(builder: (_) => const CustomerRequestsScreen()));

  @override
  ConsumerState<CustomerRequestsScreen> createState() =>
      _CustomerRequestsScreenState();
}

class _CustomerRequestsScreenState
    extends ConsumerState<CustomerRequestsScreen> {
  final _busy = <String>{};

  Future<void> _answer(CustomerLinkRequestModel request, bool accept) async {
    if (!_busy.add(request.id)) return;
    setState(() {});
    final controller = ref.read(customerControllerProvider.notifier);
    final saved = await controller.respondToLinkRequest(request.id, accept);
    if (!mounted) return;
    setState(() => _busy.remove(request.id));
    final error = ref.read(customerControllerProvider).errorMessage;
    TopNotice.of(context).showSnackBar(
      SnackBar(
        content: Text(
          saved
              ? 'حُفظ ردك على طلب الربط. راجع حالة الإرسال؛ الحفظ المحلي لا يعني اكتمال الربط.'
              : (error ?? 'تعذر تنفيذ العملية — حاول مرة أخرى'),
        ),
        backgroundColor: saved ? AppColors.success : AppColors.error,
        behavior: SnackBarBehavior.floating,
      ),
    );
    if (saved || error != null) controller.clearError();
  }

  Widget _heading(String text) => Padding(
    padding: const EdgeInsetsDirectional.only(start: 4, bottom: 8),
    child: Text(
      text,
      style: AppTypography.bodySmall(
        color: AppColors.textSecondary,
      ).copyWith(fontWeight: FontWeight.w500),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final waiting = WaitingRequests.of(ref);
    return Scaffold(
      backgroundColor: AppColors.surfaceLight,
      appBar: AppBar(title: const Text('الطلبات')),
      body: waiting.count == 0
          ? const EmptyState(
              icon: Icons.inbox_outlined,
              title: 'لا توجد طلبات بانتظار ردك',
              subtitle: 'تظهر هنا طلبات الربط التي ترسلها المتاجر.',
            )
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (waiting.links.isNotEmpty) ...[
                  _heading('طلبات الربط'),
                  for (final request in waiting.links)
                    LinkRequestCard(
                      key: ValueKey(request.id),
                      request: request,
                      busy: _busy.contains(request.id),
                      onAnswer: (accept) => _answer(request, accept),
                    ),
                  const SizedBox(height: 6),
                ],
                if (waiting.asksSharing) ...[
                  _heading('أسئلة'),
                  const ProfileSharingCard(),
                ],
              ],
            ),
    );
  }
}
