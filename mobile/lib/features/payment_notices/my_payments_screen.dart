import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/router/app_routes.dart';
import '../../app/theme/app_colors.dart';
import '../../app/theme/app_icons.dart';
import '../../app/theme/app_typography.dart';
import '../../core/finance/currency_info.dart';
import '../../shared/widgets/empty_state.dart';
import '../customer/data/customer_outbox.dart';
import '../customer/data/customer_repository.dart';
import '../customer/data/models/customer_summary_model.dart';
import '../customer/presentation/controllers/customer_controller.dart';
import 'my_payment_notices.dart';
import 'payment_notice_components.dart';
import 'payment_notice_repository.dart';

/// Not settled yet: still on this device, or waiting for the store.
bool _open(PaymentNotice notice) => notice.outboxId != null || notice.isPending;

final paymentNoticeRepositoryProvider = Provider(
  (_) => PaymentNoticeRepository(),
);

/// How many of this account's notices are not settled yet; the number on the
/// home page's button. Read again after each sync and each outbox change.
final openPaymentNoticesProvider = FutureProvider.autoDispose<int>((ref) async {
  ref.watch(customerControllerProvider.select((s) => s.updatedAt));
  void again() => ref.invalidateSelf();
  CustomerOutbox.changes.addListener(again);
  ref.onDispose(() => CustomerOutbox.changes.removeListener(again));
  try {
    final notices = await ref.watch(paymentNoticeRepositoryProvider).mineAll();
    return notices.where(_open).length;
  } catch (_) {
    return 0;
  }
});

/// «سداداتي»: every payment the customer reported, to any store, and what
/// became of it.
class MyPaymentsScreen extends ConsumerStatefulWidget {
  const MyPaymentsScreen({
    super.key,
    required this.summaries,
    required this.actions,
  });

  /// The linked accounts: their names, and what can be paid.
  final List<CustomerBusinessSummary> summaries;
  final CustomerRepository actions;

  static Future<void> open(
    BuildContext context, {
    required List<CustomerBusinessSummary> summaries,
    required CustomerRepository actions,
  }) => Navigator.of(context).push(
    AppRoutes.accountPage(
      builder: (_) => MyPaymentsScreen(summaries: summaries, actions: actions),
    ),
  );

  @override
  ConsumerState<MyPaymentsScreen> createState() => _MyPaymentsScreenState();
}

class _MyPaymentsScreenState extends ConsumerState<MyPaymentsScreen> {
  late final _repository = ref.read(paymentNoticeRepositoryProvider);
  List<PaymentNotice>? _notices;

  @override
  void initState() {
    super.initState();
    CustomerOutbox.changes.addListener(_load);
    unawaited(_load());
  }

  @override
  void dispose() {
    CustomerOutbox.changes.removeListener(_load);
    super.dispose();
  }

  /// What is saved first, then what the server says now.
  Future<void> _load() async {
    for (final refresh in [false, true]) {
      try {
        final notices = await _repository.mineAll(refresh: refresh);
        if (!mounted) return;
        setState(() => _notices = notices);
      } catch (_) {
        if (mounted) setState(() => _notices ??= const []);
      }
    }
  }

  String _shop(PaymentNotice notice) =>
      widget.summaries
          .where((s) => s.businessCustomerId == notice.businessCustomerId)
          .firstOrNull
          ?.businessName ??
      'متجر';

  Future<void> _report() async {
    final accounts = widget.summaries;
    final account = accounts.length == 1
        ? accounts.first
        : await showModalBottomSheet<CustomerBusinessSummary>(
            context: context,
            showDragHandle: true,
            builder: (context) => SafeArea(
              child: ListView(
                shrinkWrap: true,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                    child: Text(
                      'لأي متجر سددت؟',
                      style: AppTypography.titleMedium(
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                  for (final a in accounts)
                    ListTile(
                      leading: const Icon(AppIcons.store),
                      title: Text(a.businessName),
                      subtitle: Text(_balanceText(a)),
                      onTap: () => Navigator.pop(context, a),
                    ),
                ],
              ),
            ),
          );
    if (account == null || !mounted) return;
    await MyPaymentNotices.report(
      context,
      businessCustomerId: account.businessCustomerId,
      businessName: account.businessName,
      currencyCode: account.currencyCode,
      balance: account.currentBalance,
      actions: widget.actions,
      repository: _repository,
    );
    unawaited(_load());
  }

  static String _balanceText(CustomerBusinessSummary a) {
    final amount = formatMoneyAmount(a.currentBalance.abs(), a.currencyCode);
    return a.currentBalance > 0
        ? 'عليك $amount'
        : a.currentBalance < 0
        ? 'لك $amount'
        : 'الحساب خالص • ${a.currencyCode}';
  }

  Widget _section(String title, List<PaymentNotice> notices) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsetsDirectional.only(start: 4, bottom: 8),
        child: Text(
          title,
          style: AppTypography.bodySmall(
            color: AppColors.textSecondary,
          ).copyWith(fontWeight: FontWeight.w500),
        ),
      ),
      NoticeCard(
        child: Column(
          children: [
            for (final notice in notices)
              NoticeRow(
                notice: notice,
                title: _shop(notice),
                last: notice == notices.last,
                footer: myNoticeFooter(notice, widget.actions),
              ),
          ],
        ),
      ),
      const SizedBox(height: 16),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final notices = _notices;
    final open = notices?.where(_open).toList() ?? const [];
    final settled = notices?.where((n) => !_open(n)).toList() ?? const [];
    return Scaffold(
      backgroundColor: AppColors.surfaceLight,
      appBar: AppBar(title: const Text('سداداتي')),
      body: notices == null
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: notices.isEmpty
                  ? ListView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.only(top: 80),
                      children: const [
                        EmptyState(
                          icon: AppIcons.payment,
                          title: 'لا توجد بلاغات سداد بعد',
                          subtitle:
                              'عندما تسدد لمتجر أبلغه من هنا، ويظهر السداد في حسابك بعد أن يؤكده المتجر.',
                        ),
                      ],
                    )
                  : ListView(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.all(16),
                      children: [
                        if (open.isNotEmpty) _section('قيد المتابعة', open),
                        if (settled.isNotEmpty) _section('السابقة', settled),
                      ],
                    ),
            ),
      bottomNavigationBar: widget.summaries.isEmpty
          ? null
          : SafeArea(
              minimum: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: FilledButton.icon(
                onPressed: _report,
                icon: const Icon(AppIcons.payment, size: 18),
                label: const Text('أبلغ عن سداد'),
              ),
            ),
    );
  }
}
