import 'package:muthbat/app/theme/app_decorations.dart';
import 'package:muthbat/app/theme/app_scale.dart';
import 'package:muthbat/shared/widgets/top_notice.dart';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' hide TextDirection;
import '../../../../app/theme/app_colors.dart';
import '../../../../core/finance/currency_info.dart';
import '../../../../core/finance/money.dart';
import '../controllers/merchant_controller.dart';
import '../../data/models/business_customer_model.dart';
import '../../data/models/ledger_entry_item_model.dart';
import '../../data/settlement_prefill.dart';
import 'attachment_picker_widget.dart';
import 'package:muthbat/core/finance/amount_input_formatter.dart';
import 'package:muthbat/app/theme/app_typography.dart';
import 'package:muthbat/shared/widgets/form_sheet_components.dart';
import 'package:muthbat/shared/widgets/home_components.dart';

/// شاشة تسجيل العمليات المالية الاحترافية (تعدد العملات + تصنيف الأغراض وطرق السداد)
class CreateLedgerEntrySheet extends ConsumerStatefulWidget {
  /// One full-page entry flow shared by the dashboard and customer ledger.
  static Future<bool?> open(
    BuildContext context, {
    required BusinessCustomerModel customer,
    String initialType = 'debt',
    SettlementPrefill? prefill,
  }) => Navigator.of(context).push<bool>(
    MaterialPageRoute<bool>(
      builder: (_) => CreateLedgerEntrySheet(
        customer: customer,
        initialType: prefill == null ? initialType : 'payment',
        prefill: prefill,
      ),
    ),
  );
  final BusinessCustomerModel customer;
  final String initialType; // 'debt' or 'payment'

  /// Opens the page as a payment with the amount and details filled in.
  final SettlementPrefill? prefill;

  const CreateLedgerEntrySheet({
    super.key,
    required this.customer,
    this.initialType = 'debt',
    this.prefill,
  });

  @override
  ConsumerState<CreateLedgerEntrySheet> createState() =>
      _CreateLedgerEntrySheetState();
}

class _CreateLedgerEntrySheetState
    extends ConsumerState<CreateLedgerEntrySheet> {
  final _formKey = GlobalKey<FormState>();
  late String _entryType; // 'debt' or 'payment'
  late String _selectedCurrency; // مقفلة على عملة المحل في MVP (قرار D3)
  String _selectedCategory =
      'goods'; // 'goods', 'cash', 'service', 'transfer', 'other'
  String _selectedPaymentMethod =
      'cash'; // 'cash', 'bank_transfer', 'cheque', 'offset'

  final _amountController = TextEditingController();
  final _descController = TextEditingController();
  final _refController = TextEditingController();
  final _bankController = TextEditingController();

  DateTime? _dueDate;
  File? _attachedFile;
  bool _isSubmitting = false;
  final List<_ItemDraftRow> _itemRows = [];
  String? _itemsError;

  /// Why the last attempt to save was refused, such as the credit limit.
  /// Stays above the save button until the amount or currency changes.
  String? _saveError;

  String _refusedAmount = '';

  void _onAmountChanged() {
    // The controller also reports cursor moves, which must not hide the reason.
    if (_saveError == null || _amountController.text == _refusedAmount) return;
    setState(() => _saveError = null);
  }

  CurrencyInfo _currencyInfo(String code) => CurrencyCatalog.forCode(
    code,
    ref.read(merchantControllerProvider).currencies,
  );

  @override
  void initState() {
    super.initState();
    _entryType = widget.initialType;
    _amountController.addListener(_onAmountChanged);
    final dashboardCurrency = ref
        .read(merchantControllerProvider)
        .currencyCode
        .trim()
        .toUpperCase();
    final customerCurrency = widget.customer.currencyBalances.keys
        .map((code) => code.trim().toUpperCase())
        .firstWhere((code) => code.isNotEmpty, orElse: () => 'YER');
    _selectedCurrency = dashboardCurrency.isNotEmpty
        ? dashboardCurrency
        : customerCurrency;
    if (_entryType == 'payment') {
      _selectedCategory = 'cash';
      _selectedPaymentMethod = 'cash';
    }
    final prefill = widget.prefill;
    if (prefill != null) {
      _selectedCurrency = prefill.currencyCode;
      _selectedPaymentMethod = prefill.paymentMethod;
      _amountController.text = prefill.amountText;
      _descController.text = prefill.description;
      _refController.text = prefill.referenceNumber ?? '';
    }
  }

  @override
  void dispose() {
    _amountController.dispose();
    _descController.dispose();
    _refController.dispose();
    _bankController.dispose();
    for (final row in _itemRows) {
      row.dispose();
    }
    super.dispose();
  }

  double? _parseNum(String raw) => Money.parseNumber(raw);

  void _syncAmountFromItems() {
    if (_entryType != 'debt' || _itemRows.isEmpty) return;
    final scale = _currencyInfo(_selectedCurrency).decimalScale;
    final sum = LedgerEntryItemModel.sumQuantityPrices([
      for (final row in _itemRows)
        if ((_parseNum(row.qtyController.text) ?? 0) > 0 &&
            (_parseNum(row.priceController.text) ?? 0) >= 0)
          (
            _parseNum(row.qtyController.text)!,
            _parseNum(row.priceController.text) ?? 0,
          ),
    ], decimalScale: scale);
    _amountController.text = LedgerEntryItemModel.formatTrimmedDecimal(
      sum,
      scale,
    );
  }

  List<LedgerEntryItemModel>? _validateAndBuildItems() {
    if (_entryType != 'debt' || _itemRows.isEmpty) return null;
    if (_itemRows.length > 50) {
      setState(() => _itemsError = 'الحد الأقصى 50 صنفًا في العملية الواحدة.');
      return null;
    }
    final scale = _currencyInfo(_selectedCurrency).decimalScale;
    final built = <LedgerEntryItemModel>[];
    for (var i = 0; i < _itemRows.length; i++) {
      final row = _itemRows[i];
      final name = row.nameController.text.trim();
      final unit = row.unitController.text.trim();
      final qty = _parseNum(row.qtyController.text);
      final price = _parseNum(row.priceController.text);
      if (name.isEmpty || name.length > 120) {
        setState(
          () =>
              _itemsError = 'أدخل اسم الصنف في السطر ${i + 1} (حتى 120 حرفًا).',
        );
        return null;
      }
      if (qty == null || qty <= 0) {
        setState(() => _itemsError = 'أدخل كمية موجبة للصنف «$name».');
        return null;
      }
      if (price == null || price < 0) {
        setState(() => _itemsError = 'أدخل سعر وحدة صالحًا للصنف «$name».');
        return null;
      }
      built.add(
        LedgerEntryItemModel(
          lineNo: i + 1,
          itemName: name,
          unit: unit.isEmpty ? null : unit,
          quantity: qty,
          unitPrice: price,
          lineTotal: LedgerEntryItemModel.computeLineTotal(
            qty,
            price,
            decimalScale: scale,
          ),
        ),
      );
    }
    setState(() => _itemsError = null);
    return built;
  }

  void _handleSubmit() async {
    if (_isSubmitting) return;
    List<LedgerEntryItemModel>? items;
    if (_entryType == 'debt' && _itemRows.isNotEmpty) {
      items = _validateAndBuildItems();
      if (items == null) return;
      _syncAmountFromItems();
    }
    final invalid = _formKey.currentState!.validateGranularly();
    if (invalid.isNotEmpty) {
      // The field may be scrolled away or under the keyboard; without this
      // the button seems to do nothing.
      FocusManager.instance.primaryFocus?.unfocus();
      await Scrollable.ensureVisible(
        invalid.first.context,
        alignment: 0.2,
        duration: const Duration(milliseconds: 200),
      );
      return;
    }

    final money = Money.fromCurrencyText(
      _amountController.text.trim(),
      decimalScale: _currencyInfo(_selectedCurrency).decimalScale,
    );
    setState(() {
      _isSubmitting = true;
      _saveError = null;
    });
    final amount = money.toDouble();
    final desc = _descController.text.trim();
    // A date picked before switching to a payment does not belong to it.
    final dueDateStr = _entryType == 'debt'
        ? _dueDate?.toIso8601String().split('T')[0]
        : null;
    final referenceNumber = _refController.text.trim().isNotEmpty
        ? _refController.text.trim()
        : null;
    final bankName = _bankController.text.trim().isNotEmpty
        ? _bankController.text.trim()
        : null;
    final attachmentPath = _attachedFile?.path;

    final success = await ref
        .read(merchantControllerProvider.notifier)
        .createEntry(
          businessCustomerId: widget.customer.id,
          entryType: _entryType,
          amount: amount,
          currencyCode: _selectedCurrency,
          category: _selectedCategory,
          paymentMethod: _selectedPaymentMethod,
          referenceNumber: referenceNumber,
          bankOrAgentName: bankName,
          attachmentPath: attachmentPath,
          description: desc,
          dueDate: dueDateStr,
          items: items,
          clientRequestId: widget.prefill?.noticeId,
        );

    if (mounted) {
      setState(() {
        _isSubmitting = false;
        if (!success) {
          _refusedAmount = _amountController.text;
          _saveError =
              ref.read(merchantControllerProvider).lastError ??
              'لم تُحفظ العملية. حاول مرة أخرى.';
        }
      });
      if (success) {
        Navigator.pop(context, true);
        final currSymbol = _currencyInfo(_selectedCurrency).symbol;
        final formattedAmount = NumberFormat('#,##0.##', 'ar').format(amount);
        TopNotice.of(context).showSnackBar(
          SnackBar(
            content: Row(
              children: [
                Icon(
                  _entryType == 'debt'
                      ? Icons.arrow_upward_rounded
                      : Icons.check_circle_rounded,
                  color: AppColors.white,
                  size: 20,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _entryType == 'debt'
                        ? 'تم تسجيل دين جديد: $formattedAmount $currSymbol على ${widget.customer.localDisplayName}'
                        : 'تم تسجيل دفعة مستلمة: $formattedAmount $currSymbol من ${widget.customer.localDisplayName}',
                    style: const TextStyle(fontWeight: FontWeight.w500),
                  ),
                ),
              ],
            ),
            backgroundColor: AppColors.primaryDark,
            behavior: SnackBarBehavior.floating,
            margin: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
            ),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDebt = _entryType == 'debt';
    final accent = isDebt ? AppColors.debtRed : AppColors.primary;
    return Scaffold(
      backgroundColor: AppColors.backgroundLight,
      appBar: AppBar(
        centerTitle: false,
        titleSpacing: 0,
        leading: IconButton(
          tooltip: 'رجوع',
          onPressed: _isSubmitting ? null : () => Navigator.maybePop(context),
          icon: const Icon(Icons.arrow_back_rounded, size: 22),
        ),
        title: Text(
          isDebt ? 'تسجيل دين' : 'تسجيل سداد',
          style: AppTypography.titleMedium(),
        ),
        backgroundColor: AppColors.backgroundLight,
        foregroundColor: AppColors.textPrimary,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Container(
          // Lifted above the keyboard, which a Scaffold does not do itself.
          margin: EdgeInsets.only(
            bottom: MediaQuery.viewInsetsOf(context).bottom,
          ),
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
          decoration: const BoxDecoration(
            color: AppColors.white,
            border: Border(top: BorderSide(color: AppColors.borderLight)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_saveError != null)
                Semantics(
                  liveRegion: true,
                  child: Container(
                    width: double.infinity,
                    margin: const EdgeInsets.only(bottom: 10),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppColors.error.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(
                        AppDecorations.radiusMedium,
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Icon(
                          Icons.error_outline_rounded,
                          color: AppColors.error,
                          size: 20,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _saveError!,
                            style: const TextStyle(
                              color: AppColors.error,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              FilledButton.icon(
                onPressed: _isSubmitting ? null : _handleSubmit,
                style: FilledButton.styleFrom(
                  backgroundColor: accent,
                  foregroundColor: AppColors.white,
                  minimumSize: const Size.fromHeight(48),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(
                      AppDecorations.radiusControl,
                    ),
                  ),
                ),
                icon: _isSubmitting
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: AppColors.white,
                        ),
                      )
                    : const Icon(Icons.check_rounded, size: 22),
                label: Text(
                  _isSubmitting
                      ? 'جارٍ الحفظ…'
                      : isDebt
                      ? 'حفظ الدين'
                      : 'حفظ السداد',
                  style: const TextStyle(
                    fontSize: AppTypeSize.action,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildCustomerInfoCard(),
                const SizedBox(height: 12),
                // A customer's payment notice can only become a payment.
                if (widget.prefill?.noticeId == null) ...[
                  _buildTypeSwitcher(),
                  const SizedBox(height: 12),
                ],
                if (widget.prefill != null && !isDebt) ...[
                  const FormNote(
                    text:
                        'راجع المبلغ ثم احفظ. يُخصم السداد من أقدم الديون أولًا.',
                  ),
                  const SizedBox(height: 12),
                ],
                _card(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildAmountInput(),
                      if (isDebt) ...[
                        const SizedBox(height: 12),
                        // In sight: without a date the customer gets no
                        // reminder.
                        _buildDueDatePicker(),
                      ],
                      const SizedBox(height: 14),
                      _fieldLabel(isDebt ? 'نوع الدين' : 'طريقة السداد'),
                      const SizedBox(height: 6),
                      isDebt
                          ? _buildDebtCategorySelector()
                          : _buildPaymentMethodSelector(),
                      const SizedBox(height: 14),
                      TextFormField(
                        controller: _descController,
                        enabled: !_isSubmitting,
                        minLines: 1,
                        maxLines: 3,
                        maxLength: 500,
                        style: const TextStyle(
                          fontSize: AppTypeSize.label,
                          height: 1.4,
                        ),
                        decoration: _compactDecoration(
                          label: isDebt && _itemRows.isNotEmpty
                              ? 'البيان (اختياري مع الأصناف)'
                              : 'البيان',
                          hint: isDebt
                              ? 'مثال: مشتريات الأسبوع'
                              : 'مثال: دفعة نقدية',
                          icon: Icons.notes_rounded,
                        ).copyWith(counterText: ''),
                        validator: (value) {
                          if (isDebt &&
                              _itemRows.isNotEmpty &&
                              (value == null || value.trim().isEmpty)) {
                            return null;
                          }
                          if (value == null || value.trim().length < 2) {
                            return 'اكتب بيانًا من حرفين على الأقل';
                          }
                          return null;
                        },
                      ),
                      if (!isDebt &&
                          _selectedPaymentMethod == 'bank_transfer') ...[
                        const SizedBox(height: 12),
                        _buildBankTransferFields(),
                      ],
                    ],
                  ),
                ),
                if (isDebt) ...[
                  const SizedBox(height: 12),
                  _buildItemsSection(),
                ],
                const SizedBox(height: 12),
                Container(
                  decoration: BoxDecoration(
                    color: AppColors.white,
                    borderRadius: BorderRadius.circular(
                      AppDecorations.radiusMedium,
                    ),
                    border: Border.all(color: AppColors.borderLight),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: ExpansionTile(
                    shape: const Border(),
                    collapsedShape: const Border(),
                    dense: true,
                    visualDensity: VisualDensity.compact,
                    tilePadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 2,
                    ),
                    leading: const Icon(Icons.tune_rounded, size: 19),
                    title: const Text(
                      'تفاصيل إضافية',
                      style: TextStyle(
                        fontSize: AppTypeSize.body,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    subtitle: const Text(
                      'المرفقات · اختياري',
                      style: TextStyle(
                        fontSize: AppTypeSize.caption,
                        color: AppColors.textSecondary,
                      ),
                    ),
                    childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    maintainState: true,
                    children: [
                      AttachmentPickerWidget(
                        onFileSelected: (file) =>
                            setState(() => _attachedFile = file),
                        label: 'إرفاق فاتورة أو سند قبض',
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _card({required Widget child}) => Container(
    padding: const EdgeInsets.all(AppSpace.md),
    decoration: BoxDecoration(
      color: AppColors.white,
      borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
      border: Border.all(color: AppColors.borderLight),
    ),
    child: child,
  );

  Widget _fieldLabel(String text) =>
      Text(text, style: AppTypography.caption(color: AppColors.textSecondary));

  InputDecoration _compactDecoration({
    String? label,
    String? hint,
    IconData? icon,
  }) => InputDecoration(
    isDense: true,
    labelText: label,
    hintText: hint,
    prefixIcon: icon == null ? null : Icon(icon, size: 19),
    prefixIconConstraints: const BoxConstraints(minWidth: 38, minHeight: 36),
    contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
  );

  /// Who the operation is for, with their balance in every currency.
  Widget _buildCustomerInfoCard() {
    final name = widget.customer.localDisplayName.trim();
    return _card(
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AppColors.primaryContainer,
              borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
            ),
            child: Text(
              name.isEmpty ? 'ع' : name.characters.first,
              style: AppTypography.titleMedium(color: AppColors.primaryDark),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  widget.customer.localDisplayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.bodyMedium(
                    color: AppColors.textPrimary,
                  ).copyWith(fontWeight: FontWeight.w500),
                ),
                const SizedBox(height: 3),
                _buildCustomerMultiCurrencyBalanceText(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCustomerMultiCurrencyBalanceText() {
    final balances = widget.customer.currencyBalances.isEmpty
        ? {
            ref.read(merchantControllerProvider).currencyCode:
                widget.customer.currentBalance,
          }
        : widget.customer.currencyBalances;
    final parts = [
      for (final MapEntry(key: code, value: balance) in balances.entries)
        if (balance != 0)
          '${balance > 0 ? 'عليه' : 'له'} ${formatMoneyAmount(balance.abs(), code)}',
    ];
    final single = balances.values.where((b) => b != 0).toList();
    return Text(
      parts.isEmpty ? 'الحساب خالص' : 'الرصيد الحالي: ${parts.join(' • ')}',
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: AppTypography.caption(
        color: parts.isEmpty
            ? AppColors.textMuted
            : single.length == 1
            ? AppColors.balanceColor(single.first)
            : AppColors.textSecondary,
      ),
    );
  }

  /// مفتاح التبديل بين دين ودفعة
  Widget _buildTypeSwitcher() => SegmentedPills<String>(
    options: const [('debt', 'دين على العميل'), ('payment', 'سداد من العميل')],
    selected: _entryType,
    enabled: !_isSubmitting,
    selectedColor: _entryType == 'debt' ? AppColors.debtRed : AppColors.primary,
    onSelected: (value) => setState(() {
      _entryType = value;
      _saveError = null;
      _selectedCategory = _entryType == 'debt' ? 'goods' : 'cash';
    }),
  );

  List<String> get _currencyChoices => <String>{
    _selectedCurrency,
    ...ref.read(merchantControllerProvider).supportedCurrencies,
    ...widget.customer.currencyBalances.keys.map((code) => code.toUpperCase()),
  }.where(CurrencyCatalog.allowedCodes.contains).toList();

  /// The currency sits beside the amount; a tap lists the others.
  Widget _buildCurrencySelector() {
    final choices = _currencyChoices;
    final info = _currencyInfo(_selectedCurrency);
    final chip = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: AppColors.primaryContainer,
        borderRadius: BorderRadius.circular(AppDecorations.radiusPill),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            info.name,
            style: AppTypography.caption(
              color: AppColors.primaryDark,
            ).copyWith(fontWeight: FontWeight.w500),
          ),
          if (choices.length > 1) ...[
            const SizedBox(width: 2),
            const Icon(
              Icons.expand_more_rounded,
              size: 16,
              color: AppColors.primaryDark,
            ),
          ],
        ],
      ),
    );
    if (choices.length < 2) return chip;
    return PopupMenuButton<String>(
      tooltip: 'تغيير العملة',
      enabled: !_isSubmitting,
      initialValue: _selectedCurrency,
      onSelected: (value) => setState(() {
        _selectedCurrency = value;
        _saveError = null;
        _syncAmountFromItems();
      }),
      itemBuilder: (_) => [
        for (final code in choices)
          PopupMenuItem(
            value: code,
            child: Text(
              '${_currencyInfo(code).name} (${_currencyInfo(code).symbol})',
            ),
          ),
      ],
      child: chip,
    );
  }

  Widget _buildItemsSection() {
    final total = _amountController.text.trim();
    Widget header(String text, {int flex = 0, double? width}) {
      final label = Text(text, style: AppTypography.caption());
      return width != null
          ? SizedBox(width: width, child: label)
          : Expanded(flex: flex, child: label);
    }

    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'الأصناف',
                  style: AppTypography.bodyMedium(
                    color: AppColors.textPrimary,
                  ).copyWith(fontWeight: FontWeight.w500),
                ),
              ),
              if (_itemRows.isNotEmpty)
                Text('${_itemRows.length} صنف', style: AppTypography.caption()),
            ],
          ),
          if (_itemRows.isEmpty) ...[
            const SizedBox(height: 4),
            Text(
              'اختياري: أضف الأصناف وسيُحسب المبلغ تلقائيًا.',
              style: AppTypography.caption(),
            ),
          ] else ...[
            const SizedBox(height: 10),
            Row(
              children: [
                header('الصنف', flex: 1),
                const SizedBox(width: 6),
                header('الكمية', width: _qtyWidth),
                const SizedBox(width: 6),
                header('السعر', width: _priceWidth),
                const SizedBox(width: 30),
              ],
            ),
            for (var i = 0; i < _itemRows.length; i++)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: _itemRow(i),
              ),
          ],
          const SizedBox(height: 8),
          Row(
            children: [
              TextButton.icon(
                onPressed: _isSubmitting || _itemRows.length >= 50
                    ? null
                    : _addItemRow,
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 36),
                ),
                icon: const Icon(Icons.add_circle_outline_rounded, size: 18),
                label: Text(_itemRows.isEmpty ? 'إضافة صنف' : 'صنف آخر'),
              ),
              const SizedBox(width: 8),
              if (_itemRows.isNotEmpty && total.isNotEmpty)
                Expanded(
                  child: Text(
                    'المجموع  ${formatMoneyAmount(_parseNum(total) ?? 0, _selectedCurrency)}',
                    textAlign: TextAlign.end,
                    maxLines: 2,
                    style: AppTypography.bodySmall(
                      color: AppColors.textPrimary,
                    ).copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
            ],
          ),
          if (_itemsError != null)
            Text(
              _itemsError!,
              style: AppTypography.caption(color: AppColors.error),
            ),
        ],
      ),
    );
  }

  static const double _qtyWidth = 56;
  static const double _priceWidth = 88;

  void _addItemRow() {
    final row = _ItemDraftRow();
    setState(() {
      _itemRows.add(row);
      _itemsError = null;
      _syncAmountFromItems();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) row.nameFocus.requestFocus();
    });
  }

  /// One line per item: name, quantity, unit price, remove.
  Widget _itemRow(int i) {
    final row = _itemRows[i];
    const style = TextStyle(fontSize: AppTypeSize.label);
    InputDecoration box(String hint) => InputDecoration(
      isDense: true,
      hintText: hint,
      filled: true,
      fillColor: AppColors.backgroundLight,
      contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 9),
    );
    return Row(
      children: [
        Expanded(
          child: TextField(
            controller: row.nameController,
            focusNode: row.nameFocus,
            enabled: !_isSubmitting,
            style: style,
            textInputAction: TextInputAction.next,
            decoration: box('مثال: سكر كيس'),
          ),
        ),
        const SizedBox(width: 6),
        SizedBox(
          width: _qtyWidth,
          child: TextField(
            controller: row.qtyController,
            enabled: !_isSubmitting,
            style: style,
            textAlign: TextAlign.center,
            textDirection: TextDirection.ltr,
            textInputAction: TextInputAction.next,
            inputFormatters: const [AmountInputFormatter()],
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            onChanged: (_) => setState(_syncAmountFromItems),
            decoration: box('1'),
          ),
        ),
        const SizedBox(width: 6),
        SizedBox(
          width: _priceWidth,
          child: TextField(
            controller: row.priceController,
            enabled: !_isSubmitting,
            style: style,
            textAlign: TextAlign.center,
            textDirection: TextDirection.ltr,
            textInputAction: i == _itemRows.length - 1 && _itemRows.length < 50
                ? TextInputAction.next
                : TextInputAction.done,
            inputFormatters: const [AmountInputFormatter()],
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            onChanged: (_) => setState(_syncAmountFromItems),
            // "Next" on the last price starts the next item.
            onSubmitted: (_) {
              if (i == _itemRows.length - 1 &&
                  _itemRows.length < 50 &&
                  row.nameController.text.trim().isNotEmpty) {
                _addItemRow();
              }
            },
            decoration: box('0'),
          ),
        ),
        SizedBox(
          width: 30,
          child: IconButton(
            tooltip: 'حذف الصنف',
            padding: EdgeInsets.zero,
            visualDensity: VisualDensity.compact,
            onPressed: _isSubmitting
                ? null
                : () => setState(() {
                    _itemRows.removeAt(i).dispose();
                    _itemsError = null;
                    _syncAmountFromItems();
                    if (_itemRows.isEmpty) _amountController.clear();
                  }),
            icon: const Icon(
              Icons.close_rounded,
              size: 18,
              color: AppColors.textMuted,
            ),
          ),
        ),
      ],
    );
  }

  String? _validateAmount(String? val) {
    if (val == null || val.trim().isEmpty) return 'يرجى إدخال المبلغ';
    final decimalScale = _currencyInfo(_selectedCurrency).decimalScale;
    Money? parsedMoney;
    try {
      parsedMoney = Money.fromCurrencyText(
        val.trim(),
        decimalScale: decimalScale,
      );
    } on FormatException {
      if (Money.tryParse(val.trim()) != null) {
        return 'تسمح ${_currencyInfo(_selectedCurrency).name} بـ $decimalScale منازل عشرية فقط';
      }
      return 'يرجى إدخال مبلغ صحيح';
    }
    final parsed = parsedMoney.toDouble();
    if (!parsed.isFinite) return 'المبلغ غير صالح';
    if (parsed > 900000000000000) return 'المبلغ أكبر من الحد المسموح';
    final normalized = val.trim().replaceAll(',', '.');
    final fraction = normalized.contains('.') ? normalized.split('.').last : '';
    if (fraction.length > 4) return 'يسمح بأربع منازل عشرية كحد أقصى';
    if (parsed <= 0) return 'يرجى إدخال رقم صحيح أكبر من الصفر';
    return null;
  }

  /// The amount, large, with its currency beside it.
  Widget _buildAmountInput() {
    final lockedByItems = _entryType == 'debt' && _itemRows.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: _fieldLabel('المبلغ')),
            _buildCurrencySelector(),
          ],
        ),
        TextFormField(
          controller: _amountController,
          enabled: !_isSubmitting,
          readOnly: lockedByItems,
          textDirection: TextDirection.ltr,
          textAlign: TextAlign.right,
          inputFormatters: const [AmountInputFormatter()],
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          style: AppTypography.financialAmount(
            color: lockedByItems
                ? AppColors.textSecondary
                : AppColors.textPrimary,
          ),
          decoration: InputDecoration(
            isDense: true,
            hintText: '0',
            hintStyle: AppTypography.financialAmount(
              color: AppColors.textMuted,
            ),
            border: InputBorder.none,
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
            filled: false,
            contentPadding: const EdgeInsets.symmetric(vertical: 6),
            suffixText: _currencyInfo(_selectedCurrency).symbol,
            suffixStyle: AppTypography.titleMedium(color: AppColors.textMuted),
            helperText: lockedByItems ? 'يُحسب من مجموع الأصناف' : null,
          ),
          validator: _validateAmount,
        ),
        const Divider(height: 1),
      ],
    );
  }

  /// تصنيف غرض الدين
  Widget _buildDebtCategorySelector() => SegmentedPills<String>(
    options: const [
      ('goods', 'بضاعة'),
      ('cash', 'نقد'),
      ('service', 'خدمة'),
      ('transfer', 'حوالة'),
    ],
    selected: _selectedCategory,
    enabled: !_isSubmitting,
    onSelected: (value) => setState(() => _selectedCategory = value),
  );

  Widget _buildPaymentMethodSelector() => SegmentedPills<String>(
    options: const [
      ('cash', 'نقدًا'),
      ('bank_transfer', 'تحويل'),
      ('cheque', 'شيك'),
      ('offset', 'مقاصة'),
    ],
    selected: _selectedPaymentMethod,
    enabled: !_isSubmitting,
    onSelected: (value) => setState(() => _selectedPaymentMethod = value),
  );

  /// حقول تفاصيل التحويل البنكي / الصرافة
  Widget _buildBankTransferFields() {
    return Container(
      padding: const EdgeInsets.all(AppSpace.md),
      decoration: BoxDecoration(
        color: AppColors.successSurfaceSoft,
        borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
        border: Border.all(color: AppColors.successBorder),
      ),
      child: Column(
        children: [
          TextFormField(
            controller: _bankController,
            decoration: const InputDecoration(
              labelText: 'جهة الصرافة / البنك',
              hintText: 'مثال: الكريمي، النجم، جيب، جوالي، بنكك...',
              prefixIcon: Icon(Icons.account_balance_rounded, size: 18),
              isDense: true,
            ),
          ),
          const SizedBox(height: 8),
          TextFormField(
            controller: _refController,
            decoration: const InputDecoration(
              labelText: 'رقم الحوالة / الإشعار المرجعي',
              hintText: 'مثال: 94827104',
              prefixIcon: Icon(Icons.tag_rounded, size: 18),
              isDense: true,
            ),
          ),
        ],
      ),
    );
  }

  /// منتقي تاريخ الاستحقاق
  Widget _buildDueDatePicker() {
    final dueDate = _dueDate;
    final radius = BorderRadius.circular(AppDecorations.radiusMedium);
    return Material(
      color: AppColors.backgroundLight,
      shape: RoundedRectangleBorder(
        borderRadius: radius,
        side: const BorderSide(color: AppColors.borderLight),
      ),
      child: Row(
        children: [
          Expanded(
            child: InkWell(
              borderRadius: radius,
              onTap: _isSubmitting ? null : _pickDueDate,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.calendar_month_rounded,
                        size: 20,
                        color: dueDate != null
                            ? AppColors.primary
                            : AppColors.textSecondary,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          dueDate == null
                              ? 'تاريخ الاستحقاق (اختياري)'
                              : 'يستحق في ${DateFormat('yyyy/MM/dd', 'ar').format(dueDate)}',
                          style: TextStyle(
                            fontSize: AppTypeSize.label,
                            fontWeight: dueDate != null
                                ? FontWeight.w500
                                : FontWeight.w400,
                            color: dueDate != null
                                ? AppColors.textPrimary
                                : AppColors.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (dueDate != null)
            IconButton(
              tooltip: 'إزالة تاريخ الاستحقاق',
              onPressed: _isSubmitting
                  ? null
                  : () => setState(() => _dueDate = null),
              icon: const Icon(
                Icons.close_rounded,
                size: 18,
                color: AppColors.textMuted,
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _pickDueDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _dueDate ?? now.add(const Duration(days: 30)),
      firstDate: now,
      lastDate: now.add(const Duration(days: 730)),
    );
    if (picked != null && mounted) setState(() => _dueDate = picked);
  }
}

class _ItemDraftRow {
  final FocusNode nameFocus = FocusNode();
  final TextEditingController nameController = TextEditingController();
  final TextEditingController unitController = TextEditingController();
  final TextEditingController qtyController = TextEditingController(text: '1');
  final TextEditingController priceController = TextEditingController();

  void dispose() {
    nameFocus.dispose();
    nameController.dispose();
    unitController.dispose();
    qtyController.dispose();
    priceController.dispose();
  }
}
