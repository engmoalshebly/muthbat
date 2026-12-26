import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/theme/app_colors.dart';
import '../../app/theme/app_decorations.dart';
import '../../app/theme/app_icons.dart';
import '../../app/theme/app_typography.dart';
import '../../core/finance/currency_info.dart';
import '../../core/formatting/date_display.dart';
import '../../shared/widgets/top_notice.dart';
import '../customer/data/customer_outbox.dart';
import '../customer/data/customer_repository.dart';
import 'payment_notice_repository.dart';
import 'payment_notice_sheet.dart';

/// On the customer's statement: the button that reports a payment, and the
/// notices that are still open or were refused lately.
class MyPaymentNotices extends StatefulWidget {
  const MyPaymentNotices({
    super.key,
    required this.businessCustomerId,
    required this.businessName,
    required this.currencyCode,
    required this.balance,
    required this.actions,
    this.round = 0,
    this.repository,
  });

  final String businessCustomerId, businessName, currencyCode;
  final double balance;
  final CustomerRepository actions;
  final PaymentNoticeRepository? repository;

  /// Raised by the page each time it is refreshed.
  final int round;

  @override
  State<MyPaymentNotices> createState() => _MyPaymentNoticesState();
}

class _MyPaymentNoticesState extends State<MyPaymentNotices> {
  late final _repository = widget.repository ?? PaymentNoticeRepository();
  List<PaymentNotice> _notices = const [];

  @override
  void initState() {
    super.initState();
    CustomerOutbox.changes.addListener(_load);
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant MyPaymentNotices oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.round != widget.round ||
        oldWidget.balance != widget.balance) {
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    CustomerOutbox.changes.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    for (final refresh in [false, true]) {
      try {
        final notices = await _repository.mine(
          widget.businessCustomerId,
          refresh: refresh,
        );
        if (!mounted) return;
        setState(() => _notices = notices);
      } catch (_) {
        // The statement itself stays usable without its notices.
      }
    }
  }

  /// A confirmed notice is a payment in the statement below; an old refusal
  /// has been read.
  Iterable<PaymentNotice> get _shown => _notices
      .where(
        (n) =>
            n.outboxId != null ||
            n.isPending ||
            (n.status == 'rejected' &&
                DateTime.now().difference(n.createdAt).inDays < 14),
      )
      .take(5);

  Future<void> _open() async {
    final saved = await PaymentNoticeSheet.open(
      context,
      businessCustomerId: widget.businessCustomerId,
      businessName: widget.businessName,
      currencyCode: widget.currencyCode,
      balance: widget.balance,
      repository: _repository,
    );
    if (saved != true) return;
    unawaited(widget.actions.flushOutbox());
    if (!mounted) return;
    TopNotice.of(context).showSnackBar(
      const SnackBar(
        content: Text('حُفظ البلاغ. يصل إلى المتجر عند توفر الإنترنت.'),
      ),
    );
  }

  Future<void> _retry(PaymentNotice notice) async {
    await widget.actions.retryAction(notice.outboxId!);
    await widget.actions.flushOutbox();
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      FilledButton.icon(
        onPressed: _open,
        style: FilledButton.styleFrom(
          backgroundColor: AppColors.paymentGreen,
          minimumSize: const Size.fromHeight(46),
        ),
        icon: const Icon(AppIcons.payment, size: 19),
        label: const Text('أبلغ عن سداد'),
      ),
      for (final notice in _shown)
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: _NoticeCard(
            notice: notice,
            onRetry: notice.sendError == null ? null : () => _retry(notice),
            onDiscard: notice.sendError == null
                ? null
                : () => widget.actions.discardAction(notice.outboxId!),
          ),
        ),
    ],
  );
}

class _NoticeCard extends StatelessWidget {
  const _NoticeCard({required this.notice, this.onRetry, this.onDiscard});

  final PaymentNotice notice;
  final VoidCallback? onRetry, onDiscard;

  @override
  Widget build(BuildContext context) {
    final refused =
        notice.status == 'rejected' || notice.status == PaymentNotice.unsent;
    final color = refused ? AppColors.error : AppColors.warningStrong;
    final about =
        notice.sendError ??
        (notice.status == 'rejected' ? 'السبب: ${notice.rejectReason}' : null);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .06),
        borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
        border: Border.all(color: color.withValues(alpha: .2)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'بلاغ سداد ${formatMoneyAmount(notice.amount, notice.currencyCode)}',
            style: AppTypography.titleSmall(color: AppColors.textPrimary),
          ),
          const SizedBox(height: 2),
          Text(
            '${notice.statusLabel} • ${formatDayHeading(notice.createdAt)}',
            style: AppTypography.caption(color: color),
          ),
          if (about != null) ...[
            const SizedBox(height: 4),
            Text(
              about,
              style: AppTypography.caption(color: AppColors.textSecondary),
            ),
          ],
          if (onRetry != null)
            Row(
              children: [
                TextButton(onPressed: onRetry, child: const Text('إعادة')),
                TextButton(onPressed: onDiscard, child: const Text('إخفاء')),
              ],
            ),
        ],
      ),
    );
  }
}
