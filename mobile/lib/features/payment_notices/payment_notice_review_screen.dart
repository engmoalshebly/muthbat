import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/router/app_routes.dart';
import '../../app/theme/app_colors.dart';
import '../../app/theme/app_decorations.dart';
import '../../app/theme/app_typography.dart';
import '../../core/finance/currency_info.dart';
import '../../core/formatting/date_display.dart';
import '../../core/services/cloud_error_text.dart';
import '../../shared/widgets/empty_state.dart';
import '../../shared/widgets/form_sheet_components.dart';
import '../../shared/widgets/home_components.dart';
import '../../shared/widgets/top_notice.dart';
import '../merchant/data/models/business_customer_model.dart';
import '../merchant/data/settlement_prefill.dart';
import '../merchant/presentation/controllers/merchant_controller.dart';
import '../merchant/presentation/widgets/create_ledger_entry_sheet.dart';
import '../merchant/presentation/widgets/entry_attachment_section.dart';
import 'payment_notice_components.dart';
import 'payment_notice_repository.dart';

/// The payment page a store member confirms [notice] with.
SettlementPrefill? prefillForNotice(PaymentNotice notice) {
  final amount = SettlementPrefill.amountTextFor(
    notice.amount,
    notice.currencyCode,
  );
  if (amount == null) return null;
  return SettlementPrefill(
    amountText: amount,
    currencyCode: notice.currencyCode,
    description: 'سداد ببلاغ من العميل',
    paymentMethod: notice.paymentMethod,
    referenceNumber: notice.referenceNumber,
    noticeId: notice.id,
  );
}

/// One customer's payment notice: everything they sent, and the two answers.
class PaymentNoticeReviewScreen extends ConsumerStatefulWidget {
  const PaymentNoticeReviewScreen({
    super.key,
    required this.noticeId,
    this.initial,
    this.repository,
  });

  final String noticeId;

  /// Shown until, or instead of, the server's answer.
  final PaymentNotice? initial;
  final PaymentNoticeRepository? repository;

  static Future<void> open(
    BuildContext context, {
    required String noticeId,
    PaymentNotice? initial,
    PaymentNoticeRepository? repository,
  }) => Navigator.of(context).push(
    AppRoutes.accountPage(
      builder: (_) => PaymentNoticeReviewScreen(
        noticeId: noticeId,
        initial: initial,
        repository: repository,
      ),
    ),
  );

  @override
  ConsumerState<PaymentNoticeReviewScreen> createState() =>
      _PaymentNoticeReviewScreenState();
}

class _PaymentNoticeReviewScreenState
    extends ConsumerState<PaymentNoticeReviewScreen> {
  late final _repository = widget.repository ?? PaymentNoticeRepository();
  late PaymentNotice? _notice = widget.initial;
  BusinessCustomerModel? _customer;
  Future<String?>? _receipt;
  LocalPayment? _payment;
  bool _loading = true, _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    var notice = _notice;
    String? error;
    try {
      notice = await _repository.byId(widget.noticeId);
      if (notice == null) error = 'هذا البلاغ لم يعد متاحًا لك.';
    } catch (e) {
      if (notice == null) {
        error = cloudErrorText(e, fallback: 'تعذر فتح البلاغ. أعد المحاولة.');
      }
    }
    BusinessCustomerModel? customer;
    LocalPayment? payment;
    if (notice != null) {
      payment = await _repository.localPayment(notice.id);
      final id = await _repository.localCustomerId(notice.businessCustomerId);
      if (id != null) {
        customer = await ref.read(merchantRepositoryProvider).getCustomer(id);
      }
    }
    if (!mounted) return;
    setState(() {
      _notice = notice;
      _customer = customer;
      _payment = payment;
      _error = error;
      _loading = false;
      _receipt = notice?.receiptFileId == null
          ? null
          : _repository.receiptUrl(notice!);
    });
  }

  Future<void> _confirm() async {
    final notice = _notice!, customer = _customer;
    if (customer == null) {
      _say('بيانات هذا العميل لم تصل إلى جهازك بعد. زامن ثم أعد المحاولة.');
      return;
    }
    // The payment is recorded in the open store, while a notification may be
    // about another one whose customers are still on this device.
    if (ref.read(merchantControllerProvider).businessId.isEmpty) {
      await ref.read(merchantControllerProvider.notifier).loadDashboard();
      if (!mounted) return;
    }
    if (customer.businessId !=
        ref.read(merchantControllerProvider).businessId) {
      _say('هذا البلاغ يخص متجرًا آخر غير المفتوح الآن، فلم يُسجل السداد.');
      return;
    }
    final saved = await CreateLedgerEntrySheet.open(
      context,
      customer: customer,
      prefill: prefillForNotice(notice),
    );
    if (saved == true && mounted) Navigator.pop(context);
  }

  Future<void> _reject() async {
    final reason = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.transparent,
      builder: (_) => const _RejectSheet(),
    );
    if (reason == null || !mounted) return;
    setState(() => _busy = true);
    try {
      await _repository.reject(widget.noticeId, reason);
      if (!mounted) return;
      _say('أُبلغ العميل بأن السداد لم يُقبل.');
      Navigator.pop(context);
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      _say(
        cloudErrorText(
          e,
          known: PaymentNoticeRepository.known,
          fallback: 'لم يُرسل الرفض. أعد المحاولة.',
        ),
      );
      unawaited(_load());
    }
  }

  void _say(String text) =>
      TopNotice.of(context).showSnackBar(SnackBar(content: Text(text)));

  @override
  Widget build(BuildContext context) {
    final notice = _notice;
    final open = notice != null && notice.isPending && _payment == null;
    final confirmed =
        notice?.status == 'confirmed' || _payment == LocalPayment.saved;
    return Scaffold(
      backgroundColor: AppColors.backgroundLight,
      appBar: AppBar(title: const Text('بلاغ سداد')),
      bottomNavigationBar: !open
          ? null
          : DecoratedBox(
              decoration: const BoxDecoration(
                color: AppColors.white,
                border: Border(top: BorderSide(color: AppColors.borderLight)),
              ),
              child: SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                  child: Row(
                    children: [
                      Expanded(
                        flex: 3,
                        child: _answer(
                          label: 'تأكيد وتسجيل',
                          icon: Icons.check_rounded,
                          foreground: AppColors.white,
                          background: AppColors.paymentGreen,
                          onPressed: _loading ? null : _confirm,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        flex: 2,
                        child: _answer(
                          label: 'لم يصلني',
                          foreground: AppColors.error,
                          background: AppColors.error.withValues(alpha: .08),
                          onPressed: _loading ? null : _reject,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
      body: notice == null
          ? _loading
                ? const Center(child: CircularProgressIndicator())
                : EmptyState(
                    icon: Icons.receipt_long_outlined,
                    title: _error ?? 'تعذر فتح البلاغ.',
                    action: TextButton(
                      onPressed: _load,
                      child: const Text('إعادة المحاولة'),
                    ),
                  )
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                children: [
                  NoticeCard(
                    child: Column(
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 18, 16, 16),
                          child: Column(
                            children: [
                              NoticeStatusPill(
                                label: open
                                    ? 'بانتظار مراجعتك'
                                    : confirmed
                                    ? 'سُجل السداد'
                                    : _payment == LocalPayment.refused
                                    ? 'تعذر التسجيل'
                                    : 'لم يُقبل',
                                look: open
                                    ? noticeLook(notice)
                                    : confirmed
                                    ? (
                                        AppColors.success,
                                        Icons.check_circle_rounded,
                                      )
                                    : (AppColors.error, Icons.cancel_rounded),
                              ),
                              const SizedBox(height: 10),
                              FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  formatMoneyAmount(
                                    notice.amount,
                                    notice.currencyCode,
                                  ),
                                  style: AppTypography.financialAmount(
                                    color: AppColors.textPrimary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const Divider(height: 1, color: AppColors.borderLight),
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 6,
                          ),
                          child: Column(
                            children: [
                              _detail(
                                'العميل',
                                _customer?.localDisplayName ?? 'عميل',
                              ),
                              _detail('طريقة الدفع', notice.methodLabel),
                              if (notice.referenceNumber != null)
                                _detail(
                                  notice.paymentMethod == 'cheque'
                                      ? 'رقم الشيك'
                                      : 'رقم الحوالة',
                                  '\u2066${notice.referenceNumber}\u2069',
                                ),
                              _detail(
                                'وقت البلاغ',
                                '${formatDayHeading(notice.createdAt)}، ${formatTimeOfDay(notice.createdAt)}',
                              ),
                              if (notice.note != null)
                                _detail('ملاحظة', notice.note!),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (open)
                    const FormNote(
                      text:
                          'لن يتغير رصيد العميل حتى تؤكد وتحفظ السداد. تأكد من وصول المبلغ إليك أولًا.',
                    )
                  else if (!confirmed && _payment == LocalPayment.refused)
                    const FormNote(
                      text:
                          'لم يقبل الخادم تسجيل هذا السداد. افتح الحركة المرفوضة في حساب العميل لمعرفة السبب، ثم أعد المحاولة أو احذفها.',
                      icon: Icons.error_outline_rounded,
                      color: AppColors.error,
                    )
                  else
                    FormNote(
                      text: confirmed
                          ? 'سُجل هذا السداد في حساب العميل.'
                          : 'لم يُقبل هذا البلاغ. السبب: ${notice.rejectReason}',
                      icon: confirmed
                          ? Icons.check_circle_outline_rounded
                          : Icons.block_rounded,
                      color: confirmed ? AppColors.success : AppColors.error,
                    ),
                  const SizedBox(height: 18),
                  const HomeSectionTitle('صورة الإيصال', inset: false),
                  const SizedBox(height: 8),
                  _receiptView(notice),
                ],
              ),
            ),
    );
  }

  Widget _answer({
    required String label,
    required Color foreground,
    required Color background,
    required VoidCallback? onPressed,
    IconData? icon,
  }) => FilledButton(
    onPressed: _busy ? null : onPressed,
    style: FilledButton.styleFrom(
      foregroundColor: foreground,
      backgroundColor: background,
      minimumSize: const Size.fromHeight(44),
      padding: const EdgeInsets.symmetric(horizontal: 10),
      textStyle: AppTypography.bodyMedium().copyWith(
        fontWeight: FontWeight.w700,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
      ),
    ),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (icon != null) ...[Icon(icon, size: 18), const SizedBox(width: 6)],
        Flexible(child: Text(label, maxLines: 1)),
      ],
    ),
  );

  Widget _detail(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 7),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: AppTypography.bodySmall(color: AppColors.textMuted)),
        const SizedBox(width: 16),
        Expanded(
          child: Text(
            value,
            textAlign: TextAlign.end,
            style: AppTypography.bodySmall(
              color: AppColors.textPrimary,
            ).copyWith(fontWeight: FontWeight.w500),
          ),
        ),
      ],
    ),
  );

  Widget _receiptView(PaymentNotice notice) {
    if (_receipt == null) {
      return NoticeCard(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
        child: Column(
          children: [
            Icon(
              notice.hasReceipt
                  ? Icons.hourglass_top_rounded
                  : Icons.image_not_supported_outlined,
              size: 24,
              color: AppColors.textMuted,
            ),
            const SizedBox(height: 6),
            Text(
              notice.hasReceipt
                  ? 'أرفق العميل صورة لم تصل بعد. اسحب للأسفل للتحديث.'
                  : 'لم يرفق العميل صورة',
              textAlign: TextAlign.center,
              style: AppTypography.caption(color: AppColors.textMuted),
            ),
          ],
        ),
      );
    }
    return FutureBuilder<String?>(
      future: _receipt,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Center(child: CircularProgressIndicator());
        }
        final url = snapshot.data;
        return url == null
            ? const FormNote(
                text: 'تعذر عرض الصورة الآن. اسحب للأسفل للتحديث.',
                icon: Icons.cloud_off_rounded,
              )
            : AttachmentPreview(path: url);
      },
    );
  }
}

class _RejectSheet extends StatefulWidget {
  const _RejectSheet();
  @override
  State<_RejectSheet> createState() => _RejectSheetState();
}

class _RejectSheetState extends State<_RejectSheet> {
  final _reason = TextEditingController(text: 'لم يصلني المبلغ');
  String? _error;

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FormSheet(
    title: 'لم يصلني المبلغ',
    subtitle: 'يقرأ العميل هذا السبب',
    icon: Icons.block_rounded,
    accent: AppColors.error,
    actions: [
      sheetPrimaryButton(
        label: 'إرسال الرد',
        color: AppColors.error,
        onPressed: () {
          final text = _reason.text.trim();
          if (text.length < 2) {
            setState(() => _error = 'اكتب السبب للعميل.');
            return;
          }
          Navigator.pop(context, text);
        },
      ),
      sheetSecondaryButton(
        label: 'رجوع',
        onPressed: () => Navigator.pop(context),
      ),
    ],
    children: [
      TextField(
        controller: _reason,
        minLines: 2,
        maxLines: 4,
        maxLength: 500,
        decoration: formFieldDecoration(
          label: 'السبب',
        ).copyWith(errorText: _error),
      ),
    ],
  );
}
