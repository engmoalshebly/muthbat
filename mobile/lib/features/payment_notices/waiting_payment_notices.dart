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
import '../../core/sync/sync_engine.dart';
import '../../shared/widgets/empty_state.dart';
import '../../shared/widgets/home_components.dart';
import 'payment_notice_components.dart';
import 'payment_notice_repository.dart';
import 'payment_notice_review_screen.dart';

/// A customer's new notices, on their page. Takes no room when none waits.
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
      await PaymentNoticesScreen.open(
        context,
        businessId: widget.businessId,
        customerId: widget.customerId,
        repository: widget.repository,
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
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: NoticeCard(
        child: InkWell(
          onTap: _open,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: AppColors.paymentGreen.withValues(alpha: .10),
                    borderRadius: BorderRadius.circular(
                      AppDecorations.radiusControl,
                    ),
                  ),
                  child: const Icon(
                    AppIcons.receipt,
                    size: 17,
                    color: AppColors.paymentGreen,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        switch (count) {
                          1 => 'بلاغ سداد جديد',
                          2 => 'بلاغا سداد جديدان',
                          <= 10 => '$count بلاغات سداد جديدة',
                          _ => '$count بلاغ سداد جديد',
                        },
                        style: AppTypography.bodyMedium(
                          color: AppColors.textPrimary,
                        ).copyWith(fontWeight: FontWeight.w500),
                      ),
                      Text(
                        count == 1
                            ? formatMoneyAmount(
                                _notices.single.amount,
                                _notices.single.currencyCode,
                              )
                            : 'بانتظار مراجعتك',
                        style: AppTypography.caption(
                          color: AppColors.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                CompactAction(
                  label: 'مراجعة',
                  foreground: AppColors.paymentGreen,
                  onTap: _open,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The store's waiting or answered notices, or one customer's by their id on this device.
Future<List<PaymentNotice>> noticesFor(
  PaymentNoticeRepository repository,
  String businessId,
  String? customerId, {
  bool answered = false,
}) async {
  final all = answered
      ? await repository.answered(businessId)
      : await repository.waiting(businessId);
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

  /// Only this customer's notices.
  final String? customerId;
  final PaymentNoticeRepository? repository;

  static Future<void> open(
    BuildContext context, {
    required String businessId,
    String? customerId,
    PaymentNoticeRepository? repository,
  }) => Navigator.of(context).push(
    AppRoutes.accountPage(
      builder: (_) => PaymentNoticesScreen(
        businessId: businessId,
        customerId: customerId,
        repository: repository,
      ),
    ),
  );

  @override
  State<PaymentNoticesScreen> createState() => _PaymentNoticesScreenState();
}

class _PaymentNoticesScreenState extends State<PaymentNoticesScreen> {
  late final _repository = widget.repository ?? PaymentNoticeRepository();

  /// Waiting for the store, or already answered.
  bool _answered = false;
  List<(PaymentNotice, String?)>? _notices;
  int _loads = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final load = ++_loads;
    final rows = <(PaymentNotice, String?)>[];
    for (final notice in await noticesFor(
      _repository,
      widget.businessId,
      widget.customerId,
      answered: _answered,
    )) {
      final id = await _repository.localCustomerId(notice.businessCustomerId);
      final customer = id == null
          ? null
          : await AppDatabase.instance.getCustomerById(id);
      rows.add((notice, customer?['local_display_name'] as String?));
    }
    // The other tab may have been opened meanwhile.
    if (mounted && load == _loads) setState(() => _notices = rows);
  }

  void _show(bool answered) {
    if (answered == _answered) return;
    setState(() {
      _answered = answered;
      _notices = null;
    });
    unawaited(_load());
  }

  Future<void> _review(PaymentNotice notice) async {
    await PaymentNoticeReviewScreen.open(
      context,
      noticeId: notice.id,
      initial: notice,
      repository: widget.repository,
    );
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: AppColors.backgroundLight,
    appBar: AppBar(title: const Text('بلاغات السداد')),
    body: RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: SegmentedPills<bool>(
              options: const [(false, 'بانتظار المراجعة'), (true, 'السابقة')],
              selected: _answered,
              onSelected: _show,
            ),
          ),
          const SizedBox(height: 12),
          ...switch (_notices) {
            null => const [
              Padding(
                padding: EdgeInsets.only(top: 60),
                child: Center(child: CircularProgressIndicator()),
              ),
            ],
            [] => [
              EmptyState(
                icon: AppIcons.receipt,
                title: _answered
                    ? 'لا بلاغات سابقة'
                    : 'لا بلاغات بانتظار المراجعة',
                subtitle: _answered
                    ? null
                    : 'يظهر هنا ما يبلغك به عملاؤك المرتبطون عند السداد.',
              ),
            ],
            final notices => [
              NoticeCard(
                child: Column(
                  children: [
                    for (final row in notices)
                      NoticeRow(
                        notice: row.$1,
                        title: row.$2 ?? 'عميل',
                        showStatus: _answered,
                        last: row == notices.last,
                        onTap: () => _review(row.$1),
                      ),
                  ],
                ),
              ),
            ],
          },
        ],
      ),
    ),
  );
}
