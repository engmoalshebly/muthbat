import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_decorations.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/finance/amount_input_formatter.dart';
import '../../../core/finance/currency_info.dart';
import '../../../core/finance/money.dart';
import '../../../shared/widgets/form_sheet_components.dart';
import '../../../shared/widgets/home_components.dart';
import '../data/store_cash_entry.dart';
import '../data/store_cash_repository.dart';

/// Records one expense or cash income. Pops with its id once it is saved on
/// this device; sending it is the caller's step.
class CashEntrySheet extends StatefulWidget {
  const CashEntrySheet({
    super.key,
    required this.repository,
    required this.owner,
    required this.businessId,
    required this.currencies,
    this.initialKind = CashEntryKind.expense,
  });

  final StoreCashRepository repository;
  final String owner, businessId;

  /// The store's currencies, its own first.
  final List<String> currencies;
  final CashEntryKind initialKind;

  @override
  State<CashEntrySheet> createState() => _CashEntrySheetState();
}

class _CashEntrySheetState extends State<CashEntrySheet> {
  final _amount = TextEditingController();
  final _note = TextEditingController();
  late CashEntryKind _kind = widget.initialKind;
  late String _category = cashCategories[_kind]!.first.$1;
  late String _currency = widget.currencies.first;
  String _method = 'cash';
  DateTime _date = DateUtils.dateOnly(DateTime.now());
  String? _error;
  bool _saving = false;

  @override
  void dispose() {
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final now = DateUtils.dateOnly(DateTime.now());
    final chosen = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(now.year - 2, now.month, now.day),
      lastDate: now,
    );
    if (chosen != null && mounted) setState(() => _date = chosen);
  }

  Future<void> _save() async {
    if (_saving) return;
    final info = CurrencyCatalog.forCode(_currency);
    final Money amount;
    try {
      amount = Money.fromCurrencyText(
        _amount.text.trim(),
        decimalScale: info.decimalScale,
      );
      if (amount.minorUnits <= 0) throw const FormatException();
    } on FormatException {
      setState(() => _error = 'أدخل مبلغًا صحيحًا أكبر من صفر');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final id = await widget.repository.add(
        widget.owner,
        businessId: widget.businessId,
        kind: _kind,
        category: _category,
        amount: amount,
        currency: _currency,
        paymentMethod: _method,
        date: _date,
        note: _note.text,
      );
      if (mounted) Navigator.pop(context, id);
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = 'تعذر الحفظ على الجهاز. أعد المحاولة.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final expense = _kind == CashEntryKind.expense;
    final color = expense ? AppColors.debtRed : AppColors.paymentGreen;
    return FormSheet(
      title: expense ? 'تسجيل مصروف' : 'تسجيل دخل نقدي',
      subtitle: expense
          ? 'ما صرفه المتجر، ومنه شراء البضاعة'
          : 'ما قبضته نقدًا دون تسجيله دينًا على عميل',
      icon: expense ? Icons.trending_down_rounded : Icons.trending_up_rounded,
      accent: color,
      actions: [
        FilledButton(
          onPressed: _saving ? null : _save,
          child: Text(_saving ? 'جارٍ الحفظ…' : 'حفظ'),
        ),
        OutlinedButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('إلغاء'),
        ),
      ],
      children: [
        SegmentedPills<CashEntryKind>(
          options: const [
            (CashEntryKind.expense, 'مصروف'),
            (CashEntryKind.income, 'دخل نقدي'),
          ],
          selected: _kind,
          selectedColor: color,
          onSelected: (kind) => setState(() {
            _kind = kind;
            _category = cashCategories[kind]!.first.$1;
          }),
        ),
        const SizedBox(height: 10),
        FormNote(
          text: expense
              ? 'لا تسجّل هنا ما تأخذه لنفسك أو لبيتك، لأنه ينقص ربح المتجر.'
              : 'سداد العملاء سجّله من «تسجيل سداد»، حتى لا يُحسب مرتين.',
        ),
        const SizedBox(height: 14),
        TextField(
          key: const Key('cash-entry-amount'),
          controller: _amount,
          autofocus: true,
          textDirection: TextDirection.ltr,
          textAlign: TextAlign.right,
          inputFormatters: const [AmountInputFormatter()],
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          onChanged: (_) {
            if (_error != null) setState(() => _error = null);
          },
          style: AppTypography.financialAmount(color: AppColors.textPrimary),
          decoration: InputDecoration(
            labelText: 'المبلغ',
            errorText: _error,
            suffixText: CurrencyCatalog.forCode(_currency).symbol,
          ),
        ),
        if (widget.currencies.length > 1) ...[
          const SizedBox(height: 10),
          SegmentedPills<String>(
            options: [
              for (final code in widget.currencies)
                (code, CurrencyCatalog.nameOf(code)),
            ],
            selected: _currency,
            onSelected: (code) => setState(() => _currency = code),
          ),
        ],
        const SizedBox(height: 10),
        SheetSectionLabel(expense ? 'نوع المصروف' : 'نوع الدخل'),
        ChoicePills<String>(
          options: cashCategories[_kind]!,
          selected: _category,
          color: color,
          onSelected: (c) => setState(() => _category = c),
        ),
        const SizedBox(height: 10),
        SheetSectionLabel(expense ? 'طريقة الدفع' : 'طريقة القبض'),
        ChoicePills<String>(
          options: const [
            ('cash', 'نقدًا', Icons.payments_outlined),
            ('bank_transfer', 'بنك أو محفظة', Icons.account_balance_outlined),
          ],
          selected: _method,
          onSelected: (m) => setState(() => _method = m),
        ),
        const SizedBox(height: 14),
        InkWell(
          onTap: _pickDate,
          borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
          child: InputDecorator(
            decoration: const InputDecoration(
              labelText: 'التاريخ',
              suffixIcon: Icon(Icons.calendar_today_outlined, size: 18),
            ),
            child: Text(
              DateUtils.isSameDay(_date, DateTime.now())
                  ? 'اليوم'
                  : DateFormat('yyyy/MM/dd').format(_date),
            ),
          ),
        ),
        const SizedBox(height: 14),
        TextField(
          key: const Key('cash-entry-note'),
          controller: _note,
          maxLength: 300,
          minLines: 1,
          maxLines: 3,
          decoration: const InputDecoration(
            labelText: 'ملاحظة (اختياري)',
            hintText: 'مثال: إيجار المحل لشهر ديسمبر',
          ),
        ),
      ],
    );
  }
}
