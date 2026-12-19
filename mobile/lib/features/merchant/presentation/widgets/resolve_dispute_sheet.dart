import 'package:muthbat/app/theme/app_decorations.dart';
import 'package:muthbat/core/finance/currency_info.dart';
import 'package:muthbat/app/theme/app_scale.dart';
import 'package:muthbat/shared/widgets/top_notice.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../app/theme/app_colors.dart';
import '../../../../app/theme/app_typography.dart';
import '../../../../core/finance/money.dart';
import '../../../../shared/widgets/form_sheet_components.dart';
import '../../data/models/dispute_model.dart';
import '../controllers/merchant_controller.dart';
import 'package:muthbat/core/finance/amount_input_formatter.dart';

/// نافذة معالجة وحل الاعتراض (Resolve Dispute Sheet)
class ResolveDisputeSheet extends ConsumerStatefulWidget {
  final DisputeModel dispute;

  const ResolveDisputeSheet({super.key, required this.dispute});

  @override
  ConsumerState<ResolveDisputeSheet> createState() =>
      _ResolveDisputeSheetState();
}

class _ResolveDisputeSheetState extends ConsumerState<ResolveDisputeSheet> {
  final _formKey = GlobalKey<FormState>();
  String? _selectedResolution;
  final _noteController = TextEditingController();
  final _correctedAmountController = TextEditingController();
  bool _isSubmitting = false;
  bool _isReviewing = false;

  String get _currency =>
      widget.dispute.currencyCode ??
      ref.read(merchantControllerProvider).currency;

  Money? get _correctedMoney {
    final text = _correctedAmountController.text
        .replaceAllMapped(RegExp('[٠-٩۰-۹]'), (match) {
          final code = match[0]!.codeUnitAt(0);
          return String.fromCharCode(
            48 + code - (code >= 0x06f0 ? 0x06f0 : 0x0660),
          );
        })
        .replaceAll('٫', '.')
        .replaceAll('٬', '');
    return Money.tryParse(text);
  }

  String _amount(num value) => formatMoneyAmount(value, _currency);

  String get _decisionLabel => switch (_selectedResolution) {
    'partially_accepted' => 'قبول الاعتراض وتصحيح المبلغ',
    'accepted' => 'قبول الاعتراض وإلغاء العملية',
    _ => 'رفض الاعتراض والإبقاء على العملية',
  };

  String _outcome(double? corrected) => switch (_selectedResolution) {
    'partially_accepted' =>
      corrected == null
          ? 'أدخل المبلغ الصحيح لعرض نتيجة التصحيح.'
          : 'المبلغ بعد التصحيح: ${_amount(corrected)}',
    'accepted' => 'سيُلغى أثر هذه العملية بالكامل على الرصيد.',
    _ =>
      'ستبقى العملية بمبلغ ${_amount(widget.dispute.entryAmount!)} دون تغيير.',
  };

  @override
  void dispose() {
    _noteController.dispose();
    _correctedAmountController.dispose();
    super.dispose();
  }

  void _handleResolve() async {
    if (_isSubmitting || _isReviewing || _selectedResolution == null) return;
    if (!_formKey.currentState!.validate()) return;
    final resolution = _selectedResolution!;
    final correctedAmount = resolution == 'partially_accepted'
        ? _correctedMoney!.toDouble()
        : null;
    final note = _noteController.text.trim();
    setState(() => _isReviewing = true);
    FocusScope.of(context).unfocus();
    final color = _decisionColor;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: AppColors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppDecorations.radiusLarge),
        ),
        title: Row(
          children: [
            Icon(Icons.fact_check_outlined, color: color),
            const SizedBox(width: 8),
            const Expanded(child: Text('مراجعة قرار الاعتراض')),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: .07),
                  borderRadius: BorderRadius.circular(
                    AppDecorations.radiusControl,
                  ),
                  border: Border.all(color: color.withValues(alpha: .35)),
                ),
                child: Text(
                  _decisionLabel,
                  style: TextStyle(fontWeight: FontWeight.w600, color: color),
                ),
              ),
              const SizedBox(height: 12),
              _reviewRow(
                'مبلغ العملية الأصلي',
                _amount(widget.dispute.entryAmount!),
              ),
              _reviewRow('النتيجة', _outcome(correctedAmount)),
              _reviewRow('سبب القرار', note),
              const SizedBox(height: 8),
              const FormNote(
                icon: Icons.lock_outline_rounded,
                text:
                    'سيُرسل القرار للمزامنة. يتغير الرصيد بعد تأكيد الخادم، '
                    'ويظل سجل العملية الأصلية محفوظًا.',
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('العودة للتعديل'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: color),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('تأكيد وحفظ القرار'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    setState(() {
      _isReviewing = false;
      _isSubmitting = confirmed == true;
    });
    if (confirmed != true) {
      return;
    }

    final success = await ref
        .read(merchantControllerProvider.notifier)
        .resolveDispute(
          disputeId: widget.dispute.id,
          resolution: resolution,
          note: note,
          correctedAmount: correctedAmount,
        );

    if (mounted) {
      setState(() => _isSubmitting = false);
      if (success) {
        Navigator.pop(context, true);
        TopNotice.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'حُفظ القرار على الجهاز وسيُرسل تلقائيًا. تظهر النتيجة المالية النهائية بعد اعتماد الخادم.',
            ),
            backgroundColor: AppColors.success,
            behavior: SnackBarBehavior.floating,
          ),
        );
      } else {
        TopNotice.of(context).showSnackBar(
          SnackBar(
            content: Text(
              ref.read(merchantControllerProvider).lastError ??
                  'تعذر حفظ القرار. حاول مجددًا.',
            ),
            backgroundColor: AppColors.error,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  Color get _decisionColor => switch (_selectedResolution) {
    'accepted' => AppColors.success,
    'partially_accepted' => AppColors.accentGoldDark,
    _ => AppColors.debtRed,
  };

  Widget _reviewRow(String label, String value) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: AppTypography.caption(color: AppColors.textMuted)),
        const SizedBox(height: 2),
        Text(
          value,
          style: const TextStyle(
            fontSize: AppTypeSize.detail,
            color: AppColors.textPrimary,
          ),
        ),
      ],
    ),
  );

  String get _noteHint => switch (_selectedResolution) {
    'accepted' => 'مثال: راجعنا الفاتورة وتبين أنها ليست لك',
    'partially_accepted' => 'مثال: راجعنا الفاتورة والمبلغ الصحيح 80',
    'rejected' => 'مثال: العملية صحيحة ولدينا فاتورة موقعة',
    _ => 'اكتب للعميل سبب قرارك',
  };

  @override
  Widget build(BuildContext context) {
    final dispute = widget.dispute;
    final origAmount = dispute.entryAmount ?? 0.0;
    final amountAvailable = origAmount.isFinite && origAmount > 0;
    final busy = _isSubmitting;
    void choose(String value) {
      if (!busy) setState(() => _selectedResolution = value);
    }

    return Form(
      key: _formKey,
      child: FormSheet(
        icon: Icons.gavel_rounded,
        title: 'معالجة الاعتراض',
        subtitle: amountAvailable
            ? 'مبلغ العملية الأصلي: ${_amount(origAmount)}'
            : 'تعذر قراءة مبلغ العملية. حدّث بيانات الاعتراض قبل اتخاذ القرار.',
        actions: [
          sheetPrimaryButton(
            key: const Key('dispute-review'),
            label: 'مراجعة القرار',
            icon: Icons.fact_check_outlined,
            busy: busy,
            color: _selectedResolution == null
                ? AppColors.primary
                : _decisionColor,
            onPressed: _selectedResolution == null || !amountAvailable
                ? null
                : _handleResolve,
          ),
          sheetSecondaryButton(
            label: 'إلغاء',
            onPressed: busy ? null : () => Navigator.maybePop(context),
          ),
        ],
        children: [
          SubjectSummaryCard(
            label: dispute.customerDisplayName == null
                ? 'طلب العميل'
                : 'طلب ${dispute.customerDisplayName}',
            title: dispute.reasonLocalized,
            amount: amountAvailable ? _amount(origAmount) : null,
            lines: [dispute.description],
          ),
          const SizedBox(height: 14),
          const SheetSectionLabel('قرارك'),
          ChoiceCard(
            title: 'قبول الاعتراض وإلغاء العملية',
            subtitle: 'إلغاء أثر العملية بالكامل مع الاحتفاظ بسجلها.',
            icon: Icons.check_circle_outline_rounded,
            color: AppColors.success,
            selected: _selectedResolution == 'accepted',
            onTap: busy ? null : () => choose('accepted'),
          ),
          const SizedBox(height: 8),
          ChoiceCard(
            title: 'قبول الاعتراض وتصحيح المبلغ',
            subtitle: 'إدخال المبلغ الصحيح للعملية بدل المبلغ المسجل.',
            icon: Icons.published_with_changes_rounded,
            color: AppColors.accentGoldDark,
            selected: _selectedResolution == 'partially_accepted',
            onTap: busy ? null : () => choose('partially_accepted'),
          ),
          const SizedBox(height: 8),
          ChoiceCard(
            title: 'رفض الاعتراض والإبقاء على العملية',
            subtitle: 'الإبقاء على القيد كما هو مسجل دون تعديل.',
            icon: Icons.cancel_outlined,
            color: AppColors.debtRed,
            selected: _selectedResolution == 'rejected',
            onTap: busy ? null : () => choose('rejected'),
          ),
          if (_selectedResolution == 'partially_accepted') ...[
            const SizedBox(height: 16),
            const SheetSectionLabel('المبلغ الصحيح'),
            TextFormField(
              key: const Key('dispute-corrected-amount'),
              controller: _correctedAmountController,
              readOnly: busy,
              onChanged: (_) => setState(() {}),
              inputFormatters: const [AmountInputFormatter()],
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: AppTypeSize.amount,
                fontWeight: FontWeight.w700,
                color: AppColors.accentGoldDark,
              ),
              decoration: formFieldDecoration(
                hint: 'أدخل المبلغ المتفق عليه',
                suffixText: CurrencyCatalog.forCode(_currency).symbol,
                helper: amountAvailable
                    ? 'أقل من ${_amount(origAmount)}'
                    : null,
              ),
              validator: (val) {
                if (val == null || val.trim().isEmpty) {
                  return 'يرجى إدخال المبلغ المصحح';
                }
                final parsed = _correctedMoney?.toDouble();
                if (parsed == null || parsed <= 0) {
                  return 'المبلغ يجب أن يكون أكبر من 0';
                }
                if (origAmount > 0 && parsed >= origAmount) {
                  return 'المبلغ المصحح يجب أن يكون أقل من ${_amount(origAmount)}';
                }
                return null;
              },
            ),
          ],
          if (_selectedResolution != null && amountAvailable) ...[
            const SizedBox(height: 12),
            FormNote(
              icon: Icons.account_balance_wallet_outlined,
              color: _decisionColor,
              text: _outcome(_correctedMoney?.toDouble()),
            ),
          ],
          const SizedBox(height: 16),
          const SheetSectionLabel('رسالتك للعميل'),
          TextFormField(
            key: const Key('dispute-decision-note'),
            controller: _noteController,
            readOnly: busy,
            maxLength: 4000,
            minLines: 2,
            maxLines: 4,
            decoration: formFieldDecoration(
              hint: _noteHint,
              helper: 'تظهر للعميل مع القرار',
            ),
            validator: (val) {
              if (val == null || val.trim().isEmpty) {
                return 'يرجى كتابة ملاحظة توضيحية للقرار';
              }
              if (val.trim().length < 3) return 'الملاحظة قصيرة جداً';
              if (val.trim().length > 4000) return 'الحد الأقصى 4000 حرف';
              return null;
            },
          ),
        ],
      ),
    );
  }
}
