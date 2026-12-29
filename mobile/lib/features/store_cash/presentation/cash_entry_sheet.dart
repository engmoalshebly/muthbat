import 'dart:io';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_decorations.dart';
import '../../../app/theme/app_scale.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/database/app_database.dart';
import '../../../core/finance/amount_input_formatter.dart';
import '../../../core/finance/currency_info.dart';
import '../../../core/finance/money.dart';
import '../../../core/formatting/code_point_limit.dart';
import '../../../shared/widgets/form_sheet_components.dart';
import '../../../shared/widgets/home_components.dart';
import '../../merchant/presentation/widgets/attachment_picker_widget.dart';
import '../data/store_cash_entry.dart';
import '../data/store_cash_repository.dart';

/// Records one expense or cash income, or corrects [editing]. Pops with the
/// id of the entry in force once it is saved on this device, and with null when
/// nothing changed; sending it is the caller's step.
class CashEntrySheet extends StatefulWidget {
  const CashEntrySheet({
    super.key,
    required this.repository,
    required this.owner,
    required this.businessId,
    required this.currencies,
    required this.role,
    this.initialKind = CashEntryKind.expense,
    this.editing,
  });

  final StoreCashRepository repository;
  final String owner, businessId;

  /// The user's role in the store.
  final String role;

  /// The store's currencies, its own first.
  final List<String> currencies;
  final CashEntryKind initialKind;
  final StoreCashEntry? editing;

  @override
  State<CashEntrySheet> createState() => _CashEntrySheetState();
}

class _CashEntrySheetState extends State<CashEntrySheet> {
  final _amount = TextEditingController();
  final _payee = TextEditingController();
  final _note = TextEditingController();
  final _reason = TextEditingController();
  final _amountField = GlobalKey();

  /// What the server takes, in code points.
  static const _payeeLimit = 80, _noteLimit = 300, _reasonLimit = 300;
  late CashEntryKind _kind = widget.editing?.kind ?? widget.initialKind;
  late String _category =
      widget.editing?.category ?? cashCategories[_kind]!.first.$1;
  late String _currency = widget.editing?.currency ?? widget.currencies.first;
  late String _method = widget.editing?.paymentMethod ?? 'cash';
  late DateTime _date =
      widget.editing?.date ?? DateUtils.dateOnly(DateTime.now());
  String? _error;
  bool _saving = false;

  /// Names written before, offered under the payee field.
  List<String> _payees = const [];
  int _payeesAsked = 0;

  /// The photo chosen here, and whether the entry's own was taken off.
  File? _photo;
  bool _photoRemoved = false;

  /// The entry's own photo, when this device can show it.
  File? _ownPhoto;

  @override
  void initState() {
    super.initState();
    final e = widget.editing;
    if (e != null) {
      _amount.text = Money.fromMinorUnits(e.amountMinor).toCompactString();
      _payee.text = limitCodePoints(e.payee, _payeeLimit);
      _note.text = limitCodePoints(e.note, _noteLimit);
      // A correction not sent yet is changed in place, its reason with it.
      if (e.status != CashEntryStatus.synced && e.replacesRequestId != null) {
        _reason.text = limitCodePoints(e.amendReason ?? '', _reasonLimit);
      }
      // Refused beside a file of the server: that file is the receipt, and
      // the photo here is not it.
      final path = e.receiptPath;
      final refused =
          e.receiptState == ReceiptState.refused && e.receiptFileId != null;
      if (path != null && !refused && File(path).existsSync()) {
        _ownPhoto = File(path);
      }
    }
    _suggest();
  }

  @override
  void dispose() {
    _amount.dispose();
    _payee.dispose();
    _note.dispose();
    _reason.dispose();
    super.dispose();
  }

  Future<void> _suggest() async {
    final asked = ++_payeesAsked;
    try {
      final names = await widget.repository.payees(
        widget.owner,
        widget.businessId,
        _kind,
        prefix: _payee.text,
        role: widget.role,
      );
      if (mounted && asked == _payeesAsked) setState(() => _payees = names);
    } catch (_) {
      // Only a help to typing: the form works without it.
    }
  }

  Future<void> _pickDate() async {
    final now = DateUtils.dateOnly(DateTime.now());
    final limit = DateTime(now.year - 2, now.month, now.day);
    // An entry being edited may be outside what a new one can take.
    final own = widget.editing?.date ?? now;
    final chosen = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: own.isBefore(limit) ? own : limit,
      lastDate: own.isAfter(now) ? own : now,
    );
    if (chosen != null && mounted) setState(() => _date = chosen);
  }

  ReceiptChange get _receiptChange => _photo != null
      ? ReceiptChange.replace
      : _photoRemoved
      ? ReceiptChange.none
      : ReceiptChange.keep;

  bool _unchanged(StoreCashEntry e, Money amount) =>
      _receiptChange == ReceiptChange.keep &&
      amount.minorUnits == e.amountMinor &&
      _currency == e.currency &&
      _category == e.category &&
      _method == e.paymentMethod &&
      DateUtils.isSameDay(_date, e.date) &&
      _note.text.trim() == e.note.trim() &&
      _payee.text.trim() == e.payee.trim();

  void _fail(String message) {
    if (!mounted) return;
    setState(() {
      _saving = false;
      _error = message;
    });
    // The message is under the amount, which may be scrolled away.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final field = _amountField.currentContext;
      if (field != null) Scrollable.ensureVisible(field);
    });
  }

  /// Hands [id] to whoever opened the form and takes it away, and nothing
  /// else: it may be on its way out already, or have something over it.
  void _close(String id) {
    if (!mounted) return;
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    if (route.isCurrent) {
      Navigator.pop(context, id);
    } else {
      Navigator.of(context).removeRoute(route, id);
    }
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
      _fail('أدخل مبلغًا صحيحًا أكبر من صفر');
      return;
    }
    final editing = widget.editing;
    if (editing != null && _unchanged(editing, amount)) {
      Navigator.pop(context);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    // Read now: the sheet may be closed while the photo is copied.
    final chosen = _photo?.path;
    final change = _receiptChange;
    final kind = _kind, category = _category, currency = _currency;
    final method = _method, date = _date;
    final payee = _payee.text, note = _note.text, reason = _reason.text;
    final store = AppDatabase.instance;
    String? kept;
    var saved = false;
    try {
      if (chosen != null) {
        try {
          kept = await store.persistAttachment(chosen);
        } catch (_) {
          _fail('تعذر حفظ المرفق على الجهاز. اختر الصورة مرة أخرى.');
          return;
        }
      }
      final id = editing == null
          ? await widget.repository.add(
              widget.owner,
              businessId: widget.businessId,
              kind: kind,
              category: category,
              amount: amount,
              currency: currency,
              paymentMethod: method,
              date: date,
              note: note,
              payee: payee,
              receiptPath: kept,
            )
          : await widget.repository.amend(
              widget.owner,
              editing.requestId,
              role: widget.role,
              category: category,
              amount: amount,
              currency: currency,
              paymentMethod: method,
              date: date,
              note: note,
              payee: payee,
              receipt: change,
              receiptPath: kept,
              reason: reason,
            );
      saved = true;
      _close(id);
    } on StateError catch (e) {
      _fail(switch (e.message) {
        'not_allowed' => 'دورك في المتجر لا يسمح بتعديل هذه العملية.',
        'not_amendable' =>
          'لا يمكن تعديل هذه العملية الآن. انتظر اكتمال رفعها ثم أعد المحاولة.',
        _ => _notSaved,
      });
    } catch (_) {
      _fail(_notSaved);
    } finally {
      if (kept != null) {
        await store.finishAttachmentSave(kept, saved: saved);
      }
    }
  }

  static const _notSaved = 'تعذر الحفظ على الجهاز. أعد المحاولة.';

  /// The photo the entry has, until it is taken off.
  Widget _oldPhoto(File? photo) => Row(
    children: [
      if (photo != null) ...[
        ClipRRect(
          borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
          child: Image.file(
            photo,
            key: const Key('cash-entry-old-photo'),
            width: 54,
            height: 54,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => const Icon(Icons.image_outlined),
          ),
        ),
        const SizedBox(width: AppSpace.md),
      ],
      Expanded(
        child: Text(
          'توجد صورة مرفقة',
          style: AppTypography.bodySmall(color: AppColors.textSecondary),
        ),
      ),
      IconButton(
        tooltip: 'حذف المرفق',
        icon: const Icon(
          Icons.delete_outline_rounded,
          color: AppColors.debtRed,
          size: 20,
        ),
        onPressed: _saving ? null : () => setState(() => _photoRemoved = true),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final expense = _kind == CashEntryKind.expense;
    final now = DateUtils.dateOnly(DateTime.now());
    final yesterday = DateTime(now.year, now.month, now.day - 1);
    final day = DateUtils.isSameDay(_date, now)
        ? 'today'
        : DateUtils.isSameDay(_date, yesterday)
        ? 'yesterday'
        : 'other';
    final editing = widget.editing;
    // A currency turned off later can still be that of the entry edited.
    final currencies = {...widget.currencies, ?editing?.currency}.toList();
    final typed = _payee.text.trim();
    final sheet = FormSheet(
      title: editing != null
          ? (expense ? 'تعديل مصروف' : 'تعديل دخل نقدي')
          : (expense ? 'تسجيل مصروف' : 'تسجيل دخل نقدي'),
      subtitle: expense
          ? 'ما صرفه المتجر، ومنه شراء البضاعة'
          : 'ما قبضته نقدًا دون تسجيله دينًا على عميل',
      icon: expense ? Icons.trending_down_rounded : Icons.trending_up_rounded,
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
        if (editing == null) ...[
          SegmentedPills<CashEntryKind>(
            options: const [
              (CashEntryKind.expense, 'مصروف'),
              (CashEntryKind.income, 'دخل نقدي'),
            ],
            selected: _kind,
            onSelected: (kind) {
              setState(() {
                _kind = kind;
                _category = cashCategories[kind]!.first.$1;
                _payees = const [];
              });
              _suggest();
            },
          ),
          const SizedBox(height: 10),
        ],
        FormNote(
          text: expense
              ? 'لا تسجّل هنا ما تأخذه لنفسك أو لبيتك، لأنه ينقص ربح المتجر.'
              : 'سداد العملاء سجّله من «تسجيل سداد»، حتى لا يُحسب مرتين.',
        ),
        const SizedBox(height: 14),
        KeyedSubtree(
          key: _amountField,
          child: TextField(
            key: const Key('cash-entry-amount'),
            controller: _amount,
            autofocus: true,
            textDirection: TextDirection.ltr,
            textAlign: TextAlign.center,
            inputFormatters: const [AmountInputFormatter()],
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            onChanged: (_) {
              if (_error != null) setState(() => _error = null);
            },
            style: AppTypography.financialAmount(
              color: AppColors.textPrimary,
              fontSize: AppTypeSize.display,
            ),
            decoration: InputDecoration(
              labelText: 'المبلغ',
              floatingLabelBehavior: FloatingLabelBehavior.always,
              floatingLabelAlignment: FloatingLabelAlignment.center,
              hintText: '0',
              hintStyle: AppTypography.financialAmount(
                color: AppColors.textMuted,
                fontSize: AppTypeSize.display,
              ),
              fillColor: AppColors.primaryContainer,
              errorText: _error,
              errorMaxLines: 3,
              helper: Center(
                child: Text(
                  CurrencyCatalog.nameOf(_currency),
                  style: AppTypography.caption(color: AppColors.textSecondary),
                ),
              ),
            ),
          ),
        ),
        if (currencies.length > 1) ...[
          const SizedBox(height: 10),
          SegmentedPills<String>(
            options: [
              for (final code in currencies)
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
        const SheetSectionLabel('التاريخ'),
        ChoicePills<String>(
          options: [
            ('today', 'اليوم', Icons.today_outlined),
            ('yesterday', 'أمس', Icons.history_rounded),
            (
              'other',
              day == 'other'
                  ? DateFormat('yyyy/MM/dd').format(_date)
                  : 'تاريخ آخر',
              Icons.calendar_today_outlined,
            ),
          ],
          selected: day,
          onSelected: (chosen) => chosen == 'other'
              ? _pickDate()
              : setState(() => _date = chosen == 'today' ? now : yesterday),
        ),
        const Divider(height: 33, color: AppColors.borderLight),
        const SheetSectionLabel('تفاصيل اختيارية'),
        TextField(
          key: const Key('cash-entry-payee'),
          controller: _payee,
          maxLength: _payeeLimit,
          inputFormatters: const [CodePointLimitFormatter(_payeeLimit)],
          buildCounter: codePointCounter(_payee),
          onChanged: (_) {
            setState(() {});
            _suggest();
          },
          decoration: InputDecoration(labelText: expense ? 'المستفيد' : 'من'),
        ),
        if (_payees.any((name) => name != typed)) ...[
          Wrap(
            spacing: AppSpace.sm,
            children: [
              for (final name in _payees)
                if (name != typed)
                  ActionChip(
                    label: Text(name, overflow: TextOverflow.ellipsis),
                    onPressed: () {
                      _payee.text = limitCodePoints(name, _payeeLimit);
                      setState(() {});
                      _suggest();
                    },
                  ),
            ],
          ),
          const SizedBox(height: 10),
        ],
        TextField(
          key: const Key('cash-entry-note'),
          controller: _note,
          maxLength: _noteLimit,
          inputFormatters: const [CodePointLimitFormatter(_noteLimit)],
          buildCounter: codePointCounter(_note),
          minLines: 1,
          maxLines: 3,
          decoration: const InputDecoration(
            labelText: 'ملاحظة',
            hintText: 'مثال: إيجار المحل لشهر ديسمبر',
          ),
        ),
        const SizedBox(height: 10),
        if (editing != null && editing.hasReceipt && !_photoRemoved)
          _oldPhoto(_ownPhoto)
        else
          // Keyed: it holds the chosen photo while widgets above come and go.
          AttachmentPickerWidget(
            key: const Key('cash-entry-photo'),
            label: 'صورة الفاتورة',
            onFileSelected: (file) => setState(() => _photo = file),
          ),
        if (editing != null) ...[
          const SizedBox(height: 14),
          TextField(
            key: const Key('cash-entry-reason'),
            controller: _reason,
            maxLength: _reasonLimit,
            inputFormatters: const [CodePointLimitFormatter(_reasonLimit)],
            buildCounter: codePointCounter(_reason),
            minLines: 1,
            maxLines: 3,
            decoration: const InputDecoration(labelText: 'سبب التعديل'),
          ),
        ],
      ],
    );
    // While it saves the form neither closes nor takes another tap.
    // Dragging closes a bottom sheet without asking PopScope, so the drag is
    // taken here before the sheet's own handler gets it.
    return PopScope(
      canPop: !_saving,
      child: GestureDetector(
        onVerticalDragStart: _saving ? (_) {} : null,
        child: AbsorbPointer(absorbing: _saving, child: sheet),
      ),
    );
  }
}
