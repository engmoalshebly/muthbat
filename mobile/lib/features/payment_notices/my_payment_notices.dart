import 'dart:async';

import 'package:flutter/material.dart';

import '../../app/theme/app_colors.dart';
import '../../app/theme/app_typography.dart';
import '../../shared/widgets/home_components.dart';
import '../../shared/widgets/top_notice.dart';
import '../customer/data/customer_outbox.dart';
import '../customer/data/customer_repository.dart';
import 'payment_notice_components.dart';
import 'payment_notice_repository.dart';
import 'payment_notice_sheet.dart';

/// On the customer's statement: the notices that are still open or were
/// refused lately. Takes no room when there are none.
class MyPaymentNotices extends StatefulWidget {
  const MyPaymentNotices({
    super.key,
    required this.businessCustomerId,
    required this.balance,
    required this.actions,
    this.round = 0,
    this.repository,
  });

  final String businessCustomerId;
  final double balance;
  final CustomerRepository actions;
  final PaymentNoticeRepository? repository;

  /// Raised by the page each time it is refreshed.
  final int round;

  /// Opens the form and sends what the customer saves.
  static Future<void> report(
    BuildContext context, {
    required String businessCustomerId,
    required String businessName,
    required String currencyCode,
    required double balance,
    required CustomerRepository actions,
    PaymentNoticeRepository? repository,
  }) async {
    final saved = await PaymentNoticeSheet.open(
      context,
      businessCustomerId: businessCustomerId,
      businessName: businessName,
      currencyCode: currencyCode,
      balance: balance,
      repository: repository ?? PaymentNoticeRepository(),
    );
    if (saved != true) return;
    unawaited(actions.flushOutbox());
    if (!context.mounted) return;
    TopNotice.of(context).showSnackBar(
      const SnackBar(
        content: Text('حُفظ البلاغ. يصل إلى المتجر عند توفر الإنترنت.'),
      ),
    );
  }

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

  @override
  Widget build(BuildContext context) {
    final shown = _shown.toList();
    if (shown.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 16),
        const HomeSectionTitle('بلاغات السداد', inset: false),
        const SizedBox(height: 8),
        NoticeCard(
          child: Column(
            children: [
              for (final notice in shown)
                NoticeRow(
                  notice: notice,
                  title: 'سداد إلى المتجر',
                  last: notice == shown.last,
                  footer: myNoticeFooter(notice, widget.actions),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Under a notice of the customer's own: why it was refused or not sent, and
/// what can be done about one that was not sent.
Widget? myNoticeFooter(PaymentNotice notice, CustomerRepository actions) {
  final failed = notice.sendError != null;
  final about = failed
      ? notice.sendError!
      : notice.status == 'rejected'
      ? 'السبب: ${notice.rejectReason}'
      : null;
  if (about == null) return null;
  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const SizedBox(height: 6),
      Text(about, style: AppTypography.caption(color: AppColors.textSecondary)),
      if (failed) ...[
        const SizedBox(height: 2),
        Row(
          children: [
            CompactAction(
              label: 'إعادة الإرسال',
              icon: Icons.refresh_rounded,
              onTap: () async {
                await actions.retryAction(notice.outboxId!);
                await actions.flushOutbox();
              },
            ),
            const SizedBox(width: 8),
            CompactAction(
              label: 'إخفاء',
              foreground: AppColors.textSecondary,
              background: AppColors.transparent,
              onTap: () => actions.discardAction(notice.outboxId!),
            ),
          ],
        ),
      ],
    ],
  );
}
