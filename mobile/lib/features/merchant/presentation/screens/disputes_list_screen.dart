import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../app/router/app_routes.dart';
import '../../../../app/theme/app_colors.dart';
import '../../../../app/theme/app_typography.dart';
import '../../../../core/finance/currency_info.dart';
import '../../../../core/sync/sync_engine.dart';
import '../../../../shared/widgets/account_components.dart';
import '../../../../shared/widgets/home_components.dart';
import '../../../../shared/widgets/thread_components.dart';
import '../../data/models/dispute_model.dart';
import '../controllers/merchant_controller.dart';

/// Colour and icon for a dispute status, shared by the list and the detail.
(Color, IconData) merchantDisputeStyle(String status) => switch (status) {
  'awaiting_merchant' || 'open' => (AppColors.error, Icons.priority_high_rounded),
  'awaiting_customer' => (AppColors.warning, Icons.hourglass_top_rounded),
  'accepted' => (AppColors.success, Icons.check_circle_outline_rounded),
  'partially_accepted' => (AppColors.success, Icons.price_check_rounded),
  'rejected' => (AppColors.textMuted, Icons.cancel_outlined),
  _ => (AppColors.textMuted, Icons.info_outline_rounded),
};

class DisputesListScreen extends ConsumerStatefulWidget {
  const DisputesListScreen({super.key});

  @override
  ConsumerState<DisputesListScreen> createState() => _DisputesListScreenState();
}

class _DisputesListScreenState extends ConsumerState<DisputesListScreen> {
  StreamSubscription<SyncProgress>? _syncSubscription;
  bool _showResolved = false, _refreshing = false;

  Future<void> _refresh() async {
    if (_refreshing) return;
    setState(() => _refreshing = true);
    try {
      await ref.read(merchantControllerProvider.notifier).loadDisputes();
      await SyncEngine.instance.triggerSync(retryNow: true);
      if (mounted) {
        await ref.read(merchantControllerProvider.notifier).loadDisputes();
      }
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  @override
  void initState() {
    super.initState();
    _syncSubscription = SyncEngine.instance.progressStream.listen((progress) {
      if (mounted &&
          (progress.dataChanged ||
              progress.state == SyncState.synced ||
              progress.state == SyncState.error ||
              progress.state == SyncState.idle)) {
        ref.read(merchantControllerProvider.notifier).loadDisputes();
      }
    });
    Future.microtask(_refresh);
  }

  @override
  void dispose() {
    _syncSubscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(merchantControllerProvider);
    final open = state.disputes.where((d) => d.isOpen).toList();
    final resolved = state.disputes.where((d) => d.isResolved).toList();
    final waiting = open.where((d) => d.status == 'awaiting_merchant').length;
    final shown = _showResolved ? resolved : open;

    return Scaffold(
      backgroundColor: AppColors.backgroundLight,
      appBar: AppBar(
        elevation: 0,
        scrolledUnderElevation: 0,
        backgroundColor: AppColors.backgroundLight,
        centerTitle: false,
        titleSpacing: 4,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'الاعتراضات والنزاعات',
              style: AppTypography.titleMedium(color: AppColors.textPrimary),
            ),
            Text(
              waiting == 0
                  ? 'لا اعتراضات تنتظر ردك'
                  : '$waiting بانتظار ردك',
              style: AppTypography.caption(
                color: waiting == 0 ? AppColors.textMuted : AppColors.error,
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'تحديث',
            style: pageActionStyle,
            onPressed: _refreshing ? null : _refresh,
            icon: _refreshing
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh_rounded),
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _refresh,
        color: AppColors.primary,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          children: [
            SegmentedPills<bool>(
              options: [
                (false, 'قيد المعالجة (${open.length})'),
                (true, 'المكتملة (${resolved.length})'),
              ],
              selected: _showResolved,
              onSelected: (value) => setState(() => _showResolved = value),
            ),
            const SizedBox(height: 12),
            if (shown.isEmpty)
              ThreadEmptyState(
                icon: _showResolved
                    ? Icons.inbox_outlined
                    : Icons.verified_user_outlined,
                color: _showResolved ? AppColors.textMuted : AppColors.success,
                title: _showResolved
                    ? 'لا توجد اعتراضات مكتملة'
                    : 'لا توجد اعتراضات مفتوحة',
                message: _showResolved
                    ? 'تظهر هنا الاعتراضات بعد اتخاذ قرار بشأنها.'
                    : 'لم يعترض أي عميل على عملياتك حاليًا.',
              )
            else
              for (final item in shown) _row(item, state.currency),
          ],
        ),
      ),
    );
  }

  Widget _row(DisputeModel item, String currency) {
    final (color, icon) = merchantDisputeStyle(item.status);
    final created = item.createdAt == null
        ? null
        : DateTime.tryParse(item.createdAt!);
    return ThreadListCard(
      icon: Icons.person_outline_rounded,
      accent: color,
      highlight: item.status == 'awaiting_merchant',
      title: item.customerDisplayName ?? 'عميل',
      subtitle: item.description.isEmpty
          ? item.reasonLocalized
          : '${item.reasonLocalized} • ${item.description}',
      amount: item.entryAmount == null
          ? null
          : formatMoneyAmount(item.entryAmount!, item.currencyCode ?? currency),
      time: created == null ? null : threadTimeLabel(created),
      status: StatusPill(item.statusLocalized, color: color, icon: icon),
      onTap: () => Navigator.pushNamed(
        context,
        AppRoutes.disputeDetail,
        arguments: item,
      ),
    );
  }
}
