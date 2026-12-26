import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/router/app_routes.dart';
import '../../app/theme/app_colors.dart';
import '../../app/theme/app_decorations.dart';
import '../../app/theme/app_icons.dart';
import '../../app/theme/app_typography.dart';
import '../../core/database/app_database.dart';
import '../../core/finance/currency_info.dart';
import '../../core/formatting/date_display.dart';
import '../../core/sync/sync_engine.dart';
import '../../shared/widgets/empty_state.dart';
import 'payment_notice_repository.dart';
import 'payment_notice_review_screen.dart';

/// «n بلاغات سداد بانتظار المراجعة». Takes no room when none waits.
class WaitingPaymentNotices extends ConsumerStatefulWidget {
  const WaitingPaymentNotices({
    super.key,
    required this.businessId,
    this.customerId,
    this.onReviewed,
    this.repository,
  });

  final String businessId;

  /// Only this customer's notices.
  final String? customerId;
  final VoidCallback? onReviewed;
  final PaymentNoticeRepository? repository;

  @override
  ConsumerState<WaitingPaymentNotices> createState() =>
      _WaitingPaymentNoticesState();
}

class _WaitingPaymentNoticesState extends ConsumerState<WaitingPaymentNotices> {
  late final _repository = widget.repository ?? PaymentNoticeRepository();
  List<PaymentNotice> _notices = const [];
  StreamSubscription<SyncProgress>? _sync;

  @override
  void initState() {
    super.initState();
    _sync = SyncEngine.instance.progressStream.listen((progress) {
      if (progress.state == SyncState.synced) unawaited(_load());
    });
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant WaitingPaymentNotices oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.businessId != widget.businessId) unawaited(_load());
  }

  @override
  void dispose() {
    _sync?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final businessId = widget.businessId;
    try {
      final notices = await noticesFor(
        _repository,
        businessId,
        widget.customerId,
      );
      if (mounted && businessId == widget.businessId) {
        setState(() => _notices = notices);
      }
    } catch (_) {
      // The page itself does not depend on this.
    }
  }

  Future<void> _open() async {
    if (_notices.length == 1) {
      await PaymentNoticeReviewScreen.open(
        context,
        noticeId: _notices.single.id,
        initial: _notices.single,
        repository: widget.repository,
      );
    } else {
      await Navigator.of(context).push(
        AppRoutes.accountPage(
          builder: (_) => PaymentNoticesScreen(
            businessId: widget.businessId,
            customerId: widget.customerId,
            repository: widget.repository,
          ),
        ),
      );
    }
    if (!mounted) return;
    widget.onReviewed?.call();
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    if (_notices.isEmpty) return const SizedBox.shrink();
    final count = _notices.length;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      child: Material(
        color: AppColors.paymentGreen.withValues(alpha: .08),
        borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
        child: ListTile(
          onTap: _open,
          leading: const Icon(AppIcons.payment, color: AppColors.paymentGreen),
          title: Text(switch (count) {
            1 => 'بلاغ سداد بانتظار مراجعتك',
            2 => 'بلاغا سداد بانتظار مراجعتك',
            <= 10 => '$count بلاغات سداد بانتظار مراجعتك',
            _ => '$count بلاغ سداد بانتظار مراجعتك',
          }, style: AppTypography.titleSmall(color: AppColors.textPrimary)),
          subtitle: count == 1
              ? Text(
                  formatMoneyAmount(
                    _notices.single.amount,
                    _notices.single.currencyCode,
                  ),
                )
              : null,
          trailing: const Icon(Icons.chevron_right_rounded),
        ),
      ),
    );
  }
}

/// The store's waiting notices, or one customer's by their id on this device.
Future<List<PaymentNotice>> noticesFor(
  PaymentNoticeRepository repository,
  String businessId,
  String? customerId,
) async {
  final all = await repository.waiting(businessId);
  if (customerId == null) return all;
  final serverId =
      await AppDatabase.instance.getServerId(customerId) ?? customerId;
  return [
    for (final notice in all)
      if (notice.businessCustomerId == serverId) notice,
  ];
}

class PaymentNoticesScreen extends StatefulWidget {
  const PaymentNoticesScreen({
    super.key,
    required this.businessId,
    this.customerId,
    this.repository,
  });

  final String businessId;
  final String? customerId;
  final PaymentNoticeRepository? repository;

  @override
  State<PaymentNoticesScreen> createState() => _PaymentNoticesScreenState();
}

class _PaymentNoticesScreenState extends State<PaymentNoticesScreen> {
  late final _repository = widget.repository ?? PaymentNoticeRepository();
  List<(PaymentNotice, String?)>? _notices;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final rows = <(PaymentNotice, String?)>[];
    for (final notice in await noticesFor(
      _repository,
      widget.businessId,
      widget.customerId,
    )) {
      final id = await _repository.localCustomerId(notice.businessCustomerId);
      final customer = id == null
          ? null
          : await AppDatabase.instance.getCustomerById(id);
      rows.add((notice, customer?['local_display_name'] as String?));
    }
    if (mounted) setState(() => _notices = rows);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: AppColors.backgroundLight,
    appBar: AppBar(title: const Text('بلاغات السداد')),
    body: switch (_notices) {
      null => const Center(child: CircularProgressIndicator()),
      [] => const EmptyState(
        icon: AppIcons.payment,
        title: 'لا بلاغات سداد بانتظار المراجعة',
      ),
      final notices => RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: [
            for (final (notice, name) in notices)
              Card(
                color: AppColors.white,
                child: ListTile(
                  title: Text(name ?? 'عميل'),
                  subtitle: Text(
                    '${notice.methodLabel} • ${formatDayHeading(notice.createdAt)}',
                  ),
                  trailing: Text(
                    formatMoneyAmount(notice.amount, notice.currencyCode),
                    style: AppTypography.titleSmall(
                      color: AppColors.paymentGreen,
                    ),
                  ),
                  onTap: () async {
                    await PaymentNoticeReviewScreen.open(
                      context,
                      noticeId: notice.id,
                      initial: notice,
                      repository: widget.repository,
                    );
                    await _load();
                  },
                ),
              ),
          ],
        ),
      ),
    },
  );
}
