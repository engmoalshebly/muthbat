import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:uuid/uuid.dart';

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_decorations.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/finance/amount_input_formatter.dart';
import '../../../core/finance/currency_info.dart';
import '../../../core/finance/money.dart';
import '../../../shared/widgets/form_sheet_components.dart';
import '../../../shared/widgets/home_components.dart';
import '../data/expense_book.dart';
import '../data/expense_store.dart';

String expenseMoney(int minor, String currency) =>
    formatMoneyAmount(Money.fromMinorUnits(minor).toDouble(), currency);

const _icons = {
  'food': Icons.restaurant_rounded,
  'transport': Icons.directions_car_outlined,
  'home': Icons.home_outlined,
  'health': Icons.medical_services_outlined,
  'education': Icons.school_outlined,
  'phone': Icons.phone_android_rounded,
  'family': Icons.family_restroom_rounded,
  'salary': Icons.work_outline_rounded,
  'daily_work': Icons.handyman_outlined,
  'sale': Icons.sell_outlined,
  'other': Icons.more_horiz_rounded,
};

IconData expenseIcon(String? category) =>
    _icons[category] ?? Icons.more_horiz_rounded;

/// Opens [sheet] over the whole width, above the keyboard.
Future<T?> showExpenseSheet<T>(BuildContext context, Widget sheet) =>
    showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.transparent,
      builder: (_) => sheet,
    );

Future<bool?> askYesNo(
  BuildContext context, {
  required String title,
  required String text,
  String yes = 'نعم',
  String no = 'لا',
  bool destructive = false,
}) => showDialog<bool>(
  context: context,
  builder: (dialogContext) => AlertDialog(
    title: Text(title),
    content: Text(text),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(dialogContext, false),
        child: Text(no),
      ),
      FilledButton(
        style: destructive
            ? FilledButton.styleFrom(backgroundColor: AppColors.error)
            : null,
        onPressed: () => Navigator.pop(dialogContext, true),
        child: Text(yes),
      ),
    ],
  ),
);

/// Saving shared by the forms: once at a time, with the reason of a refusal
/// shown under the amount.
mixin SheetSaving<W extends StatefulWidget> on State<W> {
  bool saving = false;
  String? error;

  /// One per opened form, so repeating a save records one entry.
  final requestId = const Uuid().v4();

  void clearError() {
    if (error != null) setState(() => error = null);
  }

  /// Runs [action] and closes the form with its result.
  Future<void> save<T>(Future<T> Function() action) async {
    if (saving) return;
    setState(() {
      saving = true;
      error = null;
    });
    try {
      final result = await action();
      if (mounted) Navigator.pop(context, result);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        saving = false;
        error = switch (e) {
          FormatException(:final message) => message,
          StateError(:final message) => message,
          _ => 'تعذر الحفظ على الجهاز. أعد المحاولة.',
        };
      });
    }
  }

  int parse(TextEditingController text, String currency) {
    try {
      return Money.fromCurrencyText(
        text.text.trim(),
        decimalScale: CurrencyCatalog.forCode(currency).decimalScale,
      ).minorUnits;
    } on FormatException {
      throw const FormatException('أدخل مبلغًا صحيحًا');
    }
  }

  List<Widget> saveActions(VoidCallback onSave, {String label = 'حفظ'}) => [
    FilledButton(
      onPressed: saving ? null : onSave,
      child: Text(saving ? 'جارٍ الحفظ…' : label),
    ),
    OutlinedButton(
      onPressed: saving ? null : () => Navigator.pop(context),
      child: const Text('إلغاء'),
    ),
  ];
}

/// The amount as typed, without separators the field adds itself.
String amountText(int minor, String currency) =>
    formatAmountNumber(Money.fromMinorUnits(minor).toDouble(), currency);

class AmountField extends StatelessWidget {
  const AmountField({
    super.key,
    required this.controller,
    required this.currency,
    required this.onChanged,
    this.label = 'المبلغ',
    this.error,
    this.autofocus = true,
    this.fieldKey = const Key('expense-amount'),
  });
  final TextEditingController controller;
  final String currency, label;
  final String? error;
  final bool autofocus;
  final VoidCallback onChanged;
  final Key fieldKey;

  @override
  Widget build(BuildContext context) => TextField(
    key: fieldKey,
    controller: controller,
    autofocus: autofocus,
    textDirection: TextDirection.ltr,
    textAlign: TextAlign.right,
    inputFormatters: const [AmountInputFormatter()],
    keyboardType: const TextInputType.numberWithOptions(decimal: true),
    onChanged: (_) => onChanged(),
    style: AppTypography.financialAmount(color: AppColors.textPrimary),
    decoration: InputDecoration(
      labelText: label,
      errorText: error,
      errorMaxLines: 3,
      suffixText: CurrencyCatalog.forCode(currency).symbol,
    ),
  );
}

class CurrencyPills extends StatelessWidget {
  const CurrencyPills({
    super.key,
    required this.selected,
    required this.onSelected,
  });
  final String selected;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) => SegmentedPills<String>(
    options: [
      for (final code in CurrencyCatalog.allowedCodes)
        (code, CurrencyCatalog.nameOf(code)),
    ],
    selected: selected,
    onSelected: onSelected,
  );
}

class CategoryPills extends StatelessWidget {
  const CategoryPills({
    super.key,
    required this.income,
    required this.selected,
    required this.onSelected,
  });
  final bool income;
  final String selected;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) => ChoicePills<String>(
    options: [
      for (final MapEntry(:key, :value)
          in (income ? incomeCategories : expenseCategories).entries)
        (key, value, expenseIcon(key)),
    ],
    selected: selected,
    color: income ? AppColors.paymentGreen : AppColors.debtRed,
    onSelected: onSelected,
  );
}

class DayField extends StatelessWidget {
  const DayField({
    super.key,
    required this.day,
    required this.today,
    required this.onPicked,
  });
  final DateTime day, today;
  final ValueChanged<DateTime> onPicked;

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: () async {
      final first = ExpenseBook.firstDay(today);
      final chosen = await showDatePicker(
        context: context,
        initialDate: day.isBefore(first) ? first : day,
        firstDate: first,
        lastDate: today,
      );
      if (chosen != null) onPicked(dayOf(chosen));
    },
    borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
    child: InputDecorator(
      decoration: const InputDecoration(
        labelText: 'التاريخ',
        suffixIcon: Icon(Icons.calendar_today_outlined, size: 18),
      ),
      child: Text(
        day == today ? 'اليوم' : DateFormat('yyyy/MM/dd').format(day),
      ),
    ),
  );
}

/// Records an expense or an income, or corrects one. Pops with its id.
class ExpenseEntrySheet extends StatefulWidget {
  const ExpenseEntrySheet({
    super.key,
    required this.store,
    required this.bookId,
    required this.currency,
    this.income = false,
    this.op,
  });
  final ExpenseStore store;
  final String? bookId;
  final String currency;
  final bool income;

  /// The entry being corrected.
  final BookMap? op;

  @override
  State<ExpenseEntrySheet> createState() => _ExpenseEntrySheetState();
}

class _ExpenseEntrySheetState extends State<ExpenseEntrySheet>
    with SheetSaving {
  late final _amount = TextEditingController(
    text: widget.op == null
        ? ''
        : amountText(widget.op!['minor'] as int, _currency),
  );
  late final _note = TextEditingController(
    text: widget.op?['note'] as String? ?? '',
  );
  late String _currency = widget.op?['currency'] as String? ?? widget.currency;
  late String _category =
      widget.op?['category'] as String? ??
      (widget.income ? incomeCategories : expenseCategories).keys.first;
  late DateTime _day = widget.op == null
      ? widget.store.today
      : parseDay(widget.op!['day'] as String);

  @override
  void dispose() {
    _amount.dispose();
    _note.dispose();
    super.dispose();
  }

  void _save() => save(() async {
    final minor = parse(_amount, _currency);
    return widget.store.edit((book, today) {
      final op = widget.op;
      if (op != null) {
        ExpenseBook.editOp(
          book,
          op['id'] as String,
          minor: minor,
          category: _category,
          day: _day,
          today: today,
          note: _note.text,
        );
        return op['id'] as String;
      }
      final add = widget.income
          ? ExpenseBook.addIncome
          : ExpenseBook.addExpense;
      return add(
        book,
        requestId: requestId,
        minor: minor,
        currency: _currency,
        category: _category,
        day: _day,
        today: today,
        note: _note.text,
      );
    }, bookId: widget.bookId);
  });

  @override
  Widget build(BuildContext context) {
    final income = widget.income;
    final editing = widget.op != null;
    return FormSheet(
      title: editing
          ? (income ? 'تعديل الدخل' : 'تعديل المصروف')
          : (income ? 'تسجيل دخل' : 'تسجيل مصروف'),
      icon: income ? Icons.trending_up_rounded : Icons.trending_down_rounded,
      accent: income ? AppColors.paymentGreen : AppColors.debtRed,
      actions: saveActions(_save),
      children: [
        AmountField(
          controller: _amount,
          currency: _currency,
          error: error,
          onChanged: clearError,
        ),
        if (!editing) ...[
          const SizedBox(height: 10),
          CurrencyPills(
            selected: _currency,
            onSelected: (code) => setState(() => _currency = code),
          ),
        ],
        const SizedBox(height: 10),
        SheetSectionLabel(income ? 'نوع الدخل' : 'نوع المصروف'),
        CategoryPills(
          income: income,
          selected: _category,
          onSelected: (c) => setState(() => _category = c),
        ),
        const SizedBox(height: 14),
        DayField(
          day: _day,
          today: widget.store.today,
          onPicked: (day) => setState(() => _day = day),
        ),
        const SizedBox(height: 14),
        TextField(
          controller: _note,
          maxLength: 300,
          minLines: 1,
          maxLines: 3,
          decoration: const InputDecoration(labelText: 'ملاحظة (اختياري)'),
        ),
      ],
    );
  }
}

/// «كم معك الآن؟»: where the balance starts counting from.
class BalanceSheet extends StatefulWidget {
  const BalanceSheet({
    super.key,
    required this.store,
    required this.bookId,
    required this.currency,
    this.afterIncome = false,
    this.op,
  });
  final ExpenseStore store;
  final String? bookId;
  final String currency;
  final bool afterIncome;
  final BookMap? op;

  @override
  State<BalanceSheet> createState() => _BalanceSheetState();
}

class _BalanceSheetState extends State<BalanceSheet> with SheetSaving {
  late String _currency = widget.op?['currency'] as String? ?? widget.currency;
  late final _amount = TextEditingController(
    text: widget.op == null
        ? ''
        : amountText(widget.op!['minor'] as int, _currency),
  );

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  void _save() => save(() async {
    final minor = parse(_amount, _currency);
    return widget.store.edit((book, today) {
      final op = widget.op;
      if (op != null) {
        ExpenseBook.editOp(
          book,
          op['id'] as String,
          minor: minor,
          day: parseDay(op['day'] as String),
          today: today,
          note: '',
        );
        return op['id'] as String;
      }
      return ExpenseBook.setBalance(
        book,
        requestId: requestId,
        minor: minor,
        currency: _currency,
        today: today,
      );
    }, bookId: widget.bookId);
  });

  @override
  Widget build(BuildContext context) => FormSheet(
    title: widget.op == null ? 'كم معك الآن؟' : 'تعديل ما كان معك',
    subtitle: widget.afterIncome
        ? 'اكتبه شاملًا هذا الدخل'
        : 'اكتبه لتعرف المتاح لك بعد التزاماتك',
    icon: Icons.account_balance_wallet_outlined,
    actions: saveActions(_save),
    children: [
      AmountField(
        controller: _amount,
        currency: _currency,
        error: error,
        onChanged: clearError,
      ),
      if (widget.op == null && !widget.afterIncome) ...[
        const SizedBox(height: 10),
        CurrencyPills(
          selected: _currency,
          onSelected: (code) => setState(() => _currency = code),
        ),
      ],
      const SizedBox(height: 14),
      const FormNote(
        text:
            'يبدأ الحساب من هذه اللحظة. ديونك في الدفتر لا تغيّر هذا الرقم، '
            'فاضبطه هنا متى اختلف عن الواقع.',
      ),
    ],
  );
}

/// «صرف عملة»: money that changed currency, neither spent nor earned.
class ExchangeSheet extends StatefulWidget {
  const ExchangeSheet({
    super.key,
    required this.store,
    required this.bookId,
    required this.currency,
    this.op,
  });
  final ExpenseStore store;
  final String? bookId;
  final String currency;
  final BookMap? op;

  @override
  State<ExchangeSheet> createState() => _ExchangeSheetState();
}

class _ExchangeSheetState extends State<ExchangeSheet> with SheetSaving {
  late String _from = widget.op?['currency'] as String? ?? widget.currency;
  late String _to =
      widget.op?['to_currency'] as String? ??
      CurrencyCatalog.allowedCodes.firstWhere((code) => code != _from);
  late final _out = TextEditingController(
    text: widget.op == null
        ? ''
        : amountText(widget.op!['minor'] as int, _from),
  );
  late final _in = TextEditingController(
    text: widget.op == null
        ? ''
        : amountText(widget.op!['to_minor'] as int, _to),
  );
  late DateTime _day = widget.op == null
      ? widget.store.today
      : parseDay(widget.op!['day'] as String);

  @override
  void dispose() {
    _out.dispose();
    _in.dispose();
    super.dispose();
  }

  void _save() => save(() async {
    final from = parse(_out, _from), to = parse(_in, _to);
    return widget.store.edit((book, today) {
      final op = widget.op;
      if (op != null) {
        ExpenseBook.editOp(
          book,
          op['id'] as String,
          minor: from,
          toMinor: to,
          day: _day,
          today: today,
          note: '',
        );
        return op['id'] as String;
      }
      return ExpenseBook.exchange(
        book,
        requestId: requestId,
        fromMinor: from,
        fromCurrency: _from,
        toMinor: to,
        toCurrency: _to,
        day: _day,
        today: today,
      );
    }, bookId: widget.bookId);
  });

  @override
  Widget build(BuildContext context) {
    final editing = widget.op != null;
    return FormSheet(
      title: 'صرف عملة',
      subtitle: 'لا يُحسب مصروفًا ولا دخلًا',
      icon: Icons.currency_exchange_rounded,
      actions: saveActions(_save),
      children: [
        AmountField(
          controller: _out,
          currency: _from,
          label: 'خرج منك',
          error: error,
          onChanged: clearError,
        ),
        if (!editing) ...[
          const SizedBox(height: 10),
          CurrencyPills(
            selected: _from,
            onSelected: (code) => setState(() => _from = code),
          ),
        ],
        const SizedBox(height: 18),
        AmountField(
          controller: _in,
          currency: _to,
          label: 'دخل إليك',
          autofocus: false,
          fieldKey: const Key('expense-amount-in'),
          onChanged: clearError,
        ),
        if (!editing) ...[
          const SizedBox(height: 10),
          CurrencyPills(
            selected: _to,
            onSelected: (code) => setState(() => _to = code),
          ),
        ],
        const SizedBox(height: 14),
        DayField(
          day: _day,
          today: widget.store.today,
          onPicked: (day) => setState(() => _day = day),
        ),
      ],
    );
  }
}

/// «دفعت» or «استلمت»: what was really paid or received, and when.
class SettleSheet extends StatefulWidget {
  const SettleSheet({
    super.key,
    required this.store,
    required this.bookId,
    required this.due,
    required this.remaining,
  });
  final ExpenseStore store;
  final String bookId;
  final BookMap due;
  final int remaining;

  @override
  State<SettleSheet> createState() => _SettleSheetState();
}

class _SettleSheetState extends State<SettleSheet> with SheetSaving {
  late final String _currency = widget.due['currency'] as String;
  late final _amount = TextEditingController(
    text: amountText(widget.remaining, _currency),
  );
  late DateTime _day = widget.store.today;
  bool _asking = false;

  bool get _income => widget.due['kind'] == 'income';

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_asking || saving) return;
    // Regular income varies; whatever came is this month's.
    var complete = _income;
    int? minor;
    try {
      minor = parse(_amount, _currency);
    } on FormatException {
      // Reported by save below.
    }
    if (!_income && minor != null && minor > 0 && minor < widget.remaining) {
      _asking = true;
      final answer = await askYesNo(
        context,
        title: 'هل اكتمل الالتزام؟',
        text:
            'المبلغ أقل من المطلوب بـ '
            '${expenseMoney(widget.remaining - minor, _currency)}. '
            'إن لم يكتمل يبقى الباقي محجوزًا.',
        yes: 'نعم، اكتمل',
        no: 'لا، بقي منه',
      );
      _asking = false;
      if (answer == null || !mounted) return;
      complete = answer;
    }
    await save(() async {
      final amount = parse(_amount, _currency);
      return widget.store.edit(
        (book, today) => ExpenseBook.settleDue(
          book,
          widget.due['id'] as String,
          requestId: requestId,
          minor: amount,
          day: _day,
          today: today,
          complete: complete,
        ),
        bookId: widget.bookId,
      );
    });
  }

  @override
  Widget build(BuildContext context) => FormSheet(
    title: _income ? 'استلمت الدخل' : 'دفعت الالتزام',
    subtitle: widget.due['name'] as String,
    icon: Icons.check_circle_outline_rounded,
    accent: _income ? AppColors.paymentGreen : AppColors.primary,
    actions: saveActions(_save),
    children: [
      AmountField(
        controller: _amount,
        currency: _currency,
        label: _income ? 'المبلغ الذي استلمته' : 'المبلغ الذي دفعته',
        autofocus: false,
        error: error,
        onChanged: clearError,
      ),
      const SizedBox(height: 14),
      DayField(
        day: _day,
        today: widget.store.today,
        onPicked: (day) => setState(() => _day = day),
      ),
    ],
  );
}
