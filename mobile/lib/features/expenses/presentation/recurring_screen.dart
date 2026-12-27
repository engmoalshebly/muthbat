import 'package:flutter/material.dart';

import '../../../app/theme/app_colors.dart';
import '../../../core/services/push_notification_service.dart';
import '../../../shared/widgets/account_components.dart';
import '../../../shared/widgets/empty_state.dart';
import '../../../shared/widgets/form_sheet_components.dart';
import '../../../shared/widgets/top_notice.dart';
import '../data/expense_book.dart';
import '../data/expense_store.dart';
import 'expense_sheets.dart';

/// Monthly bills and regular income: adding, changing and stopping them.
class RecurringScreen extends StatefulWidget {
  const RecurringScreen({
    super.key,
    required this.store,
    required this.bookId,
    required this.currency,
  });
  final ExpenseStore store;
  final String? bookId;
  final String currency;

  @override
  State<RecurringScreen> createState() => _RecurringScreenState();
}

class _RecurringScreenState extends State<RecurringScreen> {
  BookMap? _book;
  bool _loaded = false, _failed = false, _busy = false;

  @override
  void initState() {
    super.initState();
    ExpenseStore.changes.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    ExpenseStore.changes.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final books = await widget.store.books();
      if (!mounted) return;
      setState(() {
        _book = widget.bookId == null
            ? books.firstOrNull
            : books.where((b) => b['id'] == widget.bookId).firstOrNull;
        _loaded = true;
        _failed = false;
      });
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _edit(String kind, [BookMap? plan]) => showExpenseSheet<String>(
    context,
    PlanSheet(
      store: widget.store,
      bookId: _book?['id'] as String? ?? widget.bookId,
      currency: widget.currency,
      kind: kind,
      plan: plan,
    ),
  );

  Future<void> _setActive(BookMap plan, bool active) async {
    if (_busy) return;
    _busy = true;
    try {
      await widget.store.edit(
        (book, today) => ExpenseBook.setPlanActive(
          book,
          plan['id'] as String,
          active,
          today: today,
        ),
        bookId: _book!['id'] as String,
      );
    } catch (_) {
      if (mounted) {
        TopNotice.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('تعذر الحفظ على الجهاز.')));
      }
    } finally {
      _busy = false;
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: AppColors.backgroundLight,
    appBar: AppBar(
      backgroundColor: AppColors.backgroundLight,
      foregroundColor: AppColors.textPrimary,
      title: const Text('الالتزامات والدخل الثابت'),
    ),
    body: _failed
        ? EmptyState(
            icon: Icons.refresh_rounded,
            title: 'تعذر فتح مصروفاتك. دفتر الديون لم يتأثر.',
            action: TextButton(
              onPressed: _load,
              child: const Text('إعادة المحاولة'),
            ),
          )
        : !_loaded
        ? const Center(child: CircularProgressIndicator())
        : ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            children: [
              for (final (kind, title, add, hint) in const [
                (
                  'bill',
                  'الالتزامات الشهرية',
                  'التزام جديد',
                  'مثل الإيجار والقسط والكهرباء. يُحجز مبلغه من أول الشهر، '
                      'ولا يُحسب مدفوعًا إلا بعد ضغط «دفعت».',
                ),
                (
                  'income',
                  'الدخل الثابت',
                  'دخل ثابت جديد',
                  'مثل الراتب. لا يُضاف إلى ما معك إلا بعد ضغط «استلمت».',
                ),
              ]) ...[
                AccountOptionGroup(
                  title: title,
                  note: hint,
                  children: [
                    if (_book != null)
                      for (final plan in ExpenseBook.plans(
                        _book!,
                      ).where((p) => p['kind'] == kind))
                        _tile(plan),
                    AccountOption(
                      icon: Icons.add_rounded,
                      title: add,
                      subtitle: 'يتكرر كل شهر مع تذكير في موعده',
                      onTap: () => _edit(kind),
                    ),
                  ],
                ),
              ],
            ],
          ),
  );

  Widget _tile(BookMap plan) {
    final active = plan['active'] == true;
    return ListTile(
      key: Key('plan-${plan['id']}'),
      onTap: () => _edit(plan['kind'] as String, plan),
      leading: Icon(
        expenseIcon(plan['category'] as String),
        color: active ? AppColors.primary : AppColors.textMuted,
      ),
      title: Text(plan['name'] as String),
      subtitle: Text(
        '${expenseMoney(plan['minor'] as int, plan['currency'] as String)} • '
        '${active ? 'يوم ${plan['day']} من كل شهر' : 'متوقف'}',
      ),
      trailing: Switch(
        value: active,
        onChanged: (value) => _setActive(plan, value),
      ),
    );
  }
}

/// Adds or changes a bill or a regular income. Pops with its id.
class PlanSheet extends StatefulWidget {
  const PlanSheet({
    super.key,
    required this.store,
    required this.bookId,
    required this.currency,
    required this.kind,
    this.plan,
  });
  final ExpenseStore store;
  final String? bookId;
  final String currency, kind;
  final BookMap? plan;

  @override
  State<PlanSheet> createState() => _PlanSheetState();
}

class _PlanSheetState extends State<PlanSheet> with SheetSaving {
  late String _currency =
      widget.plan?['currency'] as String? ?? widget.currency;
  late final _name = TextEditingController(
    text: widget.plan?['name'] as String? ?? '',
  );
  late final _amount = TextEditingController(
    text: widget.plan == null
        ? ''
        : amountText(widget.plan!['minor'] as int, _currency),
  );
  late String _category =
      widget.plan?['category'] as String? ?? (_income ? 'salary' : 'home');
  late int _day = widget.plan?['day'] as int? ?? widget.store.today.day;
  bool _asking = false;

  bool get _income => widget.kind == 'income';

  @override
  void dispose() {
    _name.dispose();
    _amount.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_asking || saving) return;
    var paid = false;
    final today = widget.store.today;
    if (widget.plan == null && _name.text.trim().isNotEmpty) {
      final day = ExpenseBook.dueDay(today, _day);
      if (day.isBefore(today)) {
        _asking = true;
        final answer = await askYesNo(
          context,
          title: _income
              ? 'هل استلمت دخل هذا الشهر؟'
              : 'هل دفعت التزام هذا الشهر؟',
          text: _income
              ? 'مرّ يومه في هذا الشهر. إن استلمته يبدأ من الشهر القادم.'
              : 'مرّ يومه في هذا الشهر. إن دفعته يبدأ من الشهر القادم ولا يُخصم شيء، وإلا يُحجز الآن.',
        );
        _asking = false;
        if (answer == null || !mounted) return;
        paid = answer;
      }
    }
    await save(() async {
      final minor = parse(_amount, _currency);
      final id = await widget.store.edit((book, today) {
        final plan = widget.plan;
        if (plan != null) {
          ExpenseBook.editPlan(
            book,
            plan['id'] as String,
            name: _name.text,
            minor: minor,
            category: _category,
            day: _day,
            today: today,
          );
          return plan['id'] as String;
        }
        return ExpenseBook.addPlan(
          book,
          kind: widget.kind,
          name: _name.text,
          minor: minor,
          currency: _currency,
          category: _category,
          day: _day,
          today: today,
          paidThisMonth: paid,
        );
      }, bookId: widget.bookId);
      if (widget.plan == null) {
        // The first thing worth a reminder is when the phone may ask.
        await PushNotificationService.instance.syncExpenseReminders(
          askPermission: true,
        );
      }
      return id;
    });
  }

  @override
  Widget build(BuildContext context) => FormSheet(
    title: widget.plan != null
        ? 'تعديل'
        : _income
        ? 'دخل ثابت'
        : 'التزام شهري',
    subtitle: widget.plan == null
        ? 'يتكرر كل شهر في يومه'
        : 'المتأخر والمؤجل والمدفوع منه لا يتغير',
    icon: Icons.event_repeat_rounded,
    accent: _income ? AppColors.paymentGreen : AppColors.primary,
    actions: saveActions(_save),
    children: [
      TextField(
        key: const Key('plan-name'),
        controller: _name,
        autofocus: widget.plan == null,
        maxLength: 100,
        decoration: InputDecoration(
          labelText: 'الاسم',
          hintText: _income ? 'مثال: الراتب' : 'مثال: إيجار البيت',
        ),
      ),
      const SizedBox(height: 6),
      AmountField(
        controller: _amount,
        currency: _currency,
        autofocus: false,
        error: error,
        onChanged: clearError,
      ),
      if (widget.plan == null) ...[
        const SizedBox(height: 10),
        CurrencyPills(
          selected: _currency,
          onSelected: (code) => setState(() => _currency = code),
        ),
      ],
      const SizedBox(height: 14),
      DropdownButtonFormField<int>(
        key: const Key('plan-day'),
        initialValue: _day,
        decoration: InputDecoration(
          labelText: _income ? 'يوم الاستلام' : 'يوم الدفع',
          helperText: _day > 28 ? 'في الشهر الأقصر يصبح آخر يوم فيه' : null,
        ),
        items: [
          for (var day = 1; day <= 31; day++)
            DropdownMenuItem(value: day, child: Text('يوم $day')),
        ],
        onChanged: (day) => setState(() => _day = day ?? _day),
      ),
      const SizedBox(height: 10),
      SheetSectionLabel(_income ? 'نوع الدخل' : 'نوع المصروف'),
      CategoryPills(
        income: _income,
        selected: _category,
        onSelected: (c) => setState(() => _category = c),
      ),
    ],
  );
}
