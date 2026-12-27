import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../../app/theme/app_colors.dart';
import '../../app/theme/app_icons.dart';
import '../../core/finance/amount_input_formatter.dart';
import '../../core/finance/currency_info.dart';
import '../../core/finance/money.dart';
import '../../shared/widgets/form_sheet_components.dart';
import '../merchant/data/settlement_prefill.dart';
import '../merchant/presentation/widgets/attachment_picker_widget.dart';
import 'payment_notice_repository.dart';

/// The customer's "I paid" form. Returns true once the notice is saved.
class PaymentNoticeSheet extends StatefulWidget {
  const PaymentNoticeSheet({
    super.key,
    required this.businessCustomerId,
    required this.businessName,
    required this.currencyCode,
    required this.balance,
    required this.repository,
  });

  final String businessCustomerId, businessName, currencyCode;
  final double balance;
  final PaymentNoticeRepository repository;

  static Future<bool?> open(
    BuildContext context, {
    required String businessCustomerId,
    required String businessName,
    required String currencyCode,
    required double balance,
    required PaymentNoticeRepository repository,
  }) => showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppColors.transparent,
    builder: (_) => PaymentNoticeSheet(
      businessCustomerId: businessCustomerId,
      businessName: businessName,
      currencyCode: currencyCode,
      balance: balance,
      repository: repository,
    ),
  );

  @override
  State<PaymentNoticeSheet> createState() => _PaymentNoticeSheetState();
}

class _PaymentNoticeSheetState extends State<PaymentNoticeSheet> {
  late final _amount = TextEditingController(
    text: SettlementPrefill.amountTextFor(widget.balance, widget.currencyCode),
  );
  final _reference = TextEditingController();
  final _note = TextEditingController();
  String _method = 'cash';
  File? _photo;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _amount.dispose();
    _reference.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final info = CurrencyCatalog.forCode(widget.currencyCode);
    final Money money;
    try {
      money = Money.fromCurrencyText(
        _amount.text.trim(),
        decimalScale: info.decimalScale,
      );
    } on FormatException {
      setState(() => _error = 'اكتب مبلغًا صحيحًا بعملة ${info.name}.');
      return;
    }
    if (money.minorUnits <= 0) {
      setState(() => _error = 'اكتب مبلغًا أكبر من صفر.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    String? text(TextEditingController c) =>
        c.text.trim().isEmpty ? null : c.text.trim();
    try {
      await widget.repository.submit(
        businessCustomerId: widget.businessCustomerId,
        amount: money.toDecimalString(),
        currencyCode: widget.currencyCode.toUpperCase(),
        paymentMethod: _method,
        referenceNumber: _method == 'cash' ? null : text(_reference),
        note: text(_note),
        imagePath: _photo?.path,
      );
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = _photo == null
            ? 'تعذر حفظ البلاغ على الجهاز. حاول مرة أخرى.'
            : 'تعذر حفظ البلاغ. اختر الصورة من جديد ثم أرسل.';
      });
    }
  }

  @override
  Widget build(BuildContext context) => FormSheet(
    title: 'أبلغ عن سداد',
    subtitle: 'إلى ${widget.businessName}',
    icon: AppIcons.payment,
    accent: AppColors.paymentGreen,
    actions: [
      sheetPrimaryButton(
        label: 'إرسال البلاغ',
        icon: Icons.send_rounded,
        color: AppColors.paymentGreen,
        busy: _busy,
        onPressed: _send,
      ),
      sheetSecondaryButton(
        label: 'إلغاء',
        onPressed: _busy ? null : () => Navigator.pop(context),
      ),
    ],
    children: [
      const FormNote(
        text: 'لا يتغير رصيدك حتى يؤكد المتجر استلام المبلغ ويسجله.',
      ),
      const SizedBox(height: 12),
      TextField(
        key: const Key('notice-amount'),
        controller: _amount,
        enabled: !_busy,
        textDirection: TextDirection.ltr,
        textAlign: TextAlign.right,
        inputFormatters: const [AmountInputFormatter()],
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        decoration: formFieldDecoration(
          label: 'المبلغ الذي دفعته',
          suffixText: CurrencyCatalog.forCode(widget.currencyCode).symbol,
        ),
      ),
      const SizedBox(height: 12),
      const SheetSectionLabel('كيف دفعت؟'),
      ChoicePills<String>(
        options: const [
          ('cash', 'نقدًا', Icons.payments_outlined),
          ('bank_transfer', 'تحويل', Icons.account_balance_outlined),
          ('cheque', 'شيك', Icons.receipt_long_outlined),
        ],
        selected: _method,
        enabled: !_busy,
        color: AppColors.paymentGreen,
        onSelected: (value) => setState(() => _method = value),
      ),
      if (_method != 'cash') ...[
        const SizedBox(height: 12),
        TextField(
          controller: _reference,
          enabled: !_busy,
          maxLength: 120,
          decoration: formFieldDecoration(
            label: _method == 'cheque' ? 'رقم الشيك' : 'رقم الحوالة',
            hint: 'اختياري',
          ).copyWith(counterText: ''),
        ),
      ],
      const SizedBox(height: 12),
      TextField(
        controller: _note,
        enabled: !_busy,
        minLines: 1,
        maxLines: 3,
        maxLength: 500,
        decoration: formFieldDecoration(
          label: 'ملاحظة للمتجر',
          hint: 'اختياري',
        ).copyWith(counterText: ''),
      ),
      const SizedBox(height: 12),
      AttachmentPickerWidget(
        label: 'إرفاق صورة الإيصال أو التحويل',
        onFileSelected: (file) => setState(() => _photo = file),
      ),
      if (_error != null) ...[
        const SizedBox(height: 12),
        FormNote(
          text: _error!,
          icon: Icons.error_outline_rounded,
          color: AppColors.error,
        ),
      ],
    ],
  );
}
