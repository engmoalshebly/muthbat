import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/finance/currency_info.dart';
import '../../../core/formatting/arabic_elapsed.dart';
import '../../../core/services/push_notification_service.dart';
import '../../../shared/widgets/account_components.dart';
import '../../../shared/widgets/empty_state.dart';
import '../../../shared/widgets/form_sheet_components.dart';
import '../../../shared/widgets/home_components.dart';
import '../../../shared/widgets/top_notice.dart';
import '../data/expense_book.dart';
import '../data/expense_store.dart';
import '../data/expense_summary.dart';
import 'expense_sheets.dart';
import 'recurring_screen.dart';

/// «مصروفاتي»: the person's own spending, apart from the debts.
class ExpensesScreen extends StatefulWidget {
  const ExpensesScreen({super.key, this.store, this.remindersAllowed});
  final ExpenseStore? store;
  final Future<bool?> Function()? remindersAllowed;

  @override
  State<ExpensesScreen> createState() => _ExpensesScreenState();
}

enum _DueAction { settle, postpone, cancel }

class _ExpensesScreenState extends State<ExpensesScreen>
    with WidgetsBindingObserver {
  late final ExpenseStore _store = widget.store ?? ExpenseStore.instance;
  List<BookMap>? _books;
  bool _failed = false;
  bool _remindersOff = false;
  String? _chosenBook, _chosenCurrency;
  String _firstCurrency = 'YER';

  /// The first day of an earlier month being read; null for the current one.
  DateTime? _earlier;

  BookMap? get _book =>
      _books!.where((b) => b['id'] == _chosenBook).firstOrNull ??
      _books!.firstOrNull;

  String get _currency =>
      _chosenCurrency ??
      (_book == null ? _firstCurrency : mainCurrency(_book!));

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ExpenseStore.changes.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    ExpenseStore.changes.removeListener(_load);
    super.dispose();
  }

  /// A new day may have started, or notifications been allowed.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _load();
  }

  Future<void> _load() async {
    try {
      final books = await _store.books();
      final first = books.isEmpty ? await _store.firstCurrency() : null;
      if (!mounted) return;
      setState(() {
        _books = books;
        _firstCurrency = first ?? _firstCurrency;
        _failed = false;
      });
      final allowed =
          await (widget.remindersAllowed ??
              PushNotificationService.instance.remindersAllowed)();
      if (mounted && _remindersOff != (allowed == false)) {
        setState(() => _remindersOff = allowed == false);
      }
    } catch (e) {
      debugPrint('[Expenses] not opened: ${e.runtimeType}');
      if (mounted) setState(() => _failed = true);
    }
  }

  void _say(String text) =>
      TopNotice.of(context).showSnackBar(SnackBar(content: Text(text)));

  /// Runs a change made without a form.
  Future<void> _change(
    void Function(BookMap book, DateTime today) action,
  ) async {
    try {
      await _store.edit(action, bookId: _book?['id'] as String?);
    } on FormatException catch (e) {
      if (mounted) _say(e.message);
    } catch (_) {
      if (mounted) _say('تعذر الحفظ على الجهاز. أعد المحاولة.');
    }
  }

  Future<void> _add({required bool income}) async {
    final id = await showExpenseSheet<String>(
      context,
      ExpenseEntrySheet(
        store: _store,
        bookId: _book?['id'] as String?,
        currency: _currency,
        income: income,
      ),
    );
    if (id == null || !mounted) return;
    await _showSaved(id);
    if (income) await _askBalance(id);
  }

  /// Shows the month and the currency of what was just recorded.
  Future<void> _showSaved(String id) async {
    await _load();
    if (!mounted || _failed) return;
    final op = _find(id);
    if (op == null) return;
    final month = monthOf(
      parseDay(op['day'] as String),
      _book!['month_start_day'] as int,
    );
    setState(() {
      _chosenCurrency = op['currency'] as String;
      _earlier = month.end.isAfter(_store.today) ? null : month.start;
    });
  }

  BookMap? _find(String id) =>
      ExpenseBook.ops(_book!).where((op) => op['id'] == id).firstOrNull;

  /// After the first income in a currency: what is there altogether.
  Future<void> _askBalance(String incomeId) async {
    if (!mounted || _failed || _book == null) return;
    final income = _find(incomeId);
    if (income == null) return;
    final currency = income['currency'];
    final same = ExpenseBook.ops(
      _book!,
    ).where((op) => op['currency'] == currency);
    if (same.any((op) => op['kind'] == 'balance') ||
        same.where((op) => op['kind'] == 'income').length > 1) {
      return;
    }
    await showExpenseSheet<String>(
      context,
      BalanceSheet(
        store: _store,
        bookId: _book!['id'] as String,
        currency: currency as String,
        afterIncome: true,
      ),
    );
  }

  Future<void> _setBalance() => showExpenseSheet<String>(
    context,
    BalanceSheet(
      store: _store,
      bookId: _book?['id'] as String?,
      currency: _currency,
    ),
  );

  Future<void> _settle(BookMap due) async {
    final id = await showExpenseSheet<String>(
      context,
      SettleSheet(
        store: _store,
        bookId: _book!['id'] as String,
        due: due,
        remaining: ExpenseBook.remaining(_book!, due),
      ),
    );
    if (id == null || !mounted) return;
    await _load();
    if (due['kind'] == 'income') await _askBalance(id);
  }

  Future<void> _dueActions(BookMap due) async {
    final income = due['kind'] == 'income';
    final action = await showExpenseSheet<_DueAction>(
      context,
      FormSheet(
        title: due['name'] as String,
        subtitle: expenseMoney(
          ExpenseBook.remaining(_book!, due),
          due['currency'] as String,
        ),
        icon: expenseIcon(due['category'] as String),
        actions: const [],
        children: [
          Builder(
            builder: (sheet) => Column(
              children: [
                for (final (value, icon, title) in [
                  (
                    _DueAction.settle,
                    Icons.check_circle_outline_rounded,
                    income ? 'استلمت' : 'دفعت',
                  ),
                  (_DueAction.postpone, Icons.event_outlined, 'أجّل'),
                  (_DueAction.cancel, Icons.block_rounded, 'إلغاء هذا الشهر'),
                ])
                  ListTile(
                    leading: Icon(icon),
                    title: Text(title),
                    onTap: () => Navigator.pop(sheet, value),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
    if (action == null || !mounted) return;
    final id = due['id'] as String;
    switch (action) {
      case _DueAction.settle:
        await _settle(due);
      case _DueAction.postpone:
        final today = _store.today;
        final on = parseDay(due['due_on'] as String);
        final day = await showDatePicker(
          context: context,
          helpText: 'الموعد الجديد لهذا الشهر فقط',
          initialDate: on.isBefore(today) ? today : on,
          firstDate: today,
          lastDate: DateTime.utc(today.year + 1, today.month, today.day),
        );
        if (day == null || !mounted) return;
        await _change(
          (book, today) =>
              ExpenseBook.postponeDue(book, id, dayOf(day), today: today),
        );
      case _DueAction.cancel:
        final sure = await askYesNo(
          context,
          title: 'إلغاء هذا الشهر؟',
          text: income
              ? 'لن يُطلب منك تسجيله لهذا الشهر. الأشهر القادمة لا تتغير.'
              : 'لن يُدفع ولن يُحجز لهذا الشهر. الأشهر القادمة لا تتغير.',
          yes: 'إلغاء هذا الشهر',
          no: 'رجوع',
        );
        if (sure == true && mounted) {
          await _change((book, _) => ExpenseBook.cancelDue(book, id));
        }
    }
  }

  Future<void> _openOp(BookMap op) async {
    final remove = await showExpenseSheet<bool>(
      context,
      FormSheet(
        title: _opTitle(op),
        subtitle: _dayLabel(op['day'] as String),
        icon: expenseIcon(op['category'] as String?),
        actions: const [],
        children: [
          Builder(
            builder: (sheet) => Column(
              children: [
                if ((op['note'] as String? ?? '').isNotEmpty)
                  FormNote(text: op['note'] as String),
                ListTile(
                  leading: const Icon(Icons.edit_outlined),
                  title: const Text('تعديل'),
                  onTap: () => Navigator.pop(sheet, false),
                ),
                ListTile(
                  leading: const Icon(
                    Icons.delete_outline_rounded,
                    color: AppColors.error,
                  ),
                  title: const Text('حذف'),
                  onTap: () => Navigator.pop(sheet, true),
                ),
              ],
            ),
          ),
        ],
      ),
    );
    if (remove == null || !mounted) return;
    final bookId = _book!['id'] as String;
    if (!remove) {
      await showExpenseSheet<String>(context, switch (op['kind']) {
        'balance' => BalanceSheet(
          store: _store,
          bookId: bookId,
          currency: _currency,
          op: op,
        ),
        'exchange' => ExchangeSheet(
          store: _store,
          bookId: bookId,
          currency: _currency,
          op: op,
        ),
        _ => ExpenseEntrySheet(
          store: _store,
          bookId: bookId,
          currency: _currency,
          income: op['kind'] == 'income',
          op: op,
        ),
      });
      return;
    }
    final sure = await askYesNo(
      context,
      title: 'حذف العملية؟',
      text: op['due_id'] == null
          ? 'تُحذف نهائيًا وتُعاد الأرقام.'
          : op['kind'] == 'income'
          ? 'تُحذف نهائيًا، ويعود الدخل غير مستلم.'
          : 'تُحذف نهائيًا، ويعود الالتزام غير مدفوع.',
      yes: 'حذف',
      no: 'رجوع',
      destructive: true,
    );
    if (sure == true && mounted) {
      await _change(
        (book, _) => ExpenseBook.deleteOp(book, op['id'] as String),
      );
    }
  }

  Future<void> _more() async {
    final action = await showExpenseSheet<Future<void> Function()>(
      context,
      FormSheet(
        title: 'المزيد',
        actions: const [],
        children: [
          Builder(
            builder: (sheet) => Column(
              children: [
                for (final (icon, title, run) in [
                  (Icons.currency_exchange_rounded, 'صرف عملة', _exchange),
                  (
                    Icons.account_balance_wallet_outlined,
                    'ضبط ما معك',
                    _setBalance,
                  ),
                  (Icons.event_outlined, 'بداية الشهر', _monthStart),
                  if (_book != null)
                    (
                      Icons.delete_outline_rounded,
                      'حذف بيانات مصروفاتي',
                      _deleteAll,
                    ),
                ])
                  ListTile(
                    leading: Icon(icon),
                    title: Text(title),
                    onTap: () => Navigator.pop(sheet, run),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
    if (action != null && mounted) await action();
  }

  Future<void> _exchange() => showExpenseSheet<String>(
    context,
    ExchangeSheet(
      store: _store,
      bookId: _book?['id'] as String?,
      currency: _currency,
    ),
  );

  Future<void> _monthStart() async {
    final current = _book?['month_start_day'] as int? ?? 1;
    final day = await showDialog<int>(
      context: context,
      builder: (dialog) => SimpleDialog(
        title: const Text('يبدأ شهرك من يوم'),
        children: [
          SizedBox(
            width: 280,
            height: 320,
            child: ListView(
              children: [
                for (var day = 1; day <= 28; day++)
                  ListTile(
                    title: Text('يوم $day'),
                    trailing: day == current
                        ? const Icon(Icons.check_rounded)
                        : null,
                    onTap: () => Navigator.pop(dialog, day),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
    if (day == null || !mounted) return;
    await _change((book, _) => ExpenseBook.setMonthStart(book, day));
    if (mounted) setState(() => _earlier = null);
  }

  Future<void> _deleteAll() async {
    final sure = await askYesNo(
      context,
      title: 'حذف بيانات مصروفاتي؟',
      text:
          'تُحذف كل المصروفات والدخل والالتزامات من هذا الهاتف نهائيًا. '
          'دفتر الديون لا يتأثر. النسخ الاحتياطية المحفوظة سابقًا تبقى كما هي.',
      yes: 'حذف نهائي',
      no: 'رجوع',
      destructive: true,
    );
    if (sure != true || !mounted) return;
    try {
      await _store.delete(_book!['id'] as String);
      if (mounted) {
        setState(() {
          _chosenBook = _chosenCurrency = null;
          _earlier = null;
        });
      }
    } catch (_) {
      if (mounted) _say('تعذر الحذف. أعد المحاولة.');
    }
  }

  Future<void> _manage() => Navigator.push<void>(
    context,
    MaterialPageRoute(
      builder: (_) => RecurringScreen(
        store: _store,
        bookId: _book?['id'] as String?,
        currency: _currency,
      ),
    ),
  );

  // ------------------------------------------------------------------- Text

  String _dayLabel(String text) {
    final day = parseDay(text);
    final today = _store.today;
    final ago = today.difference(day).inDays;
    if (ago == 0) return 'اليوم';
    if (ago == 1) return 'أمس';
    return DateFormat(
      day.year == today.year ? 'd MMMM' : 'd MMMM yyyy',
      'ar',
    ).format(day);
  }

  String _dueLabel(BookMap due) {
    final income = due['kind'] == 'income';
    final payments =
        ExpenseBook.ops(
            _book!,
          ).where((op) => op['due_id'] == due['id']).toList()
          ..sort(ExpenseBook.compareOps);
    if (!ExpenseBook.isOpen(_book!, due)) {
      return payments.isEmpty
          ? 'مغلق'
          : 'دُفع ${_dayLabel(payments.last['day'] as String)}';
    }
    final days = parseDay(
      due['due_on'] as String,
    ).difference(_store.today).inDays;
    final when = days == 0
        ? 'اليوم'
        : days == 1
        ? 'غدًا'
        : days > 0
        ? 'بعد ${arabicDayCount(days)}'
        : income
        ? 'مرّ موعده منذ ${arabicDayCount(-days)}'
        : 'متأخر ${arabicDayCount(-days)}';
    final paid = ExpenseBook.paid(_book!, due);
    return paid == 0
        ? when
        : '$when • دُفع منه ${expenseMoney(paid, due['currency'] as String)}';
  }

  String _opTitle(BookMap op) {
    if (op['due_id'] != null) {
      for (final due in ExpenseBook.dues(_book!)) {
        if (due['id'] == op['due_id']) return due['name'] as String;
      }
    }
    return switch (op['kind']) {
      'balance' => 'ضبط ما معك',
      'exchange' => 'صرف عملة',
      'income' => incomeCategories[op['category']]!,
      _ => expenseCategories[op['category']]!,
    };
  }

  // ----------------------------------------------------------------- Layout

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: AppColors.backgroundLight,
    appBar: AppBar(
      backgroundColor: AppColors.backgroundLight,
      foregroundColor: AppColors.textPrimary,
      title: const Text('مصروفاتي'),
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
        : _books == null
        ? const Center(child: CircularProgressIndicator())
        : _list(),
  );

  Widget _list() {
    final today = _store.today;
    // Nothing is written until the first entry.
    final book = _book ?? ExpenseBook.create(currency: 'YER');
    final currency = _currency;
    final summary = ExpenseSummary.of(
      book,
      currency: currency,
      month: _earlier ?? today,
      today: today,
    );
    final range = monthOf(_earlier ?? today, book['month_start_day'] as int);
    final from = dayText(range.start), to = dayText(range.end);
    final ops =
        ExpenseBook.ops(book)
            .where(
              (op) =>
                  (op['currency'] == currency ||
                      op['to_currency'] == currency) &&
                  (op['day'] as String).compareTo(from) >= 0 &&
                  (op['day'] as String).compareTo(to) < 0,
            )
            .toList()
          ..sort((a, b) => ExpenseBook.compareOps(b, a));
    final used = {...currenciesUsed(book), currency};
    final hasPlans = ExpenseBook.plans(book).any((p) => p['active'] == true);
    final dues = [...summary.dues, ...summary.expected, ...summary.upcoming];
    final categories = summary.byCategory.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
      children: [
        if (_books!.length > 1) ...[
          ChoicePills<String>(
            options: [
              for (final (index, b) in _books!.indexed)
                (
                  b['id'] as String,
                  b['owner_id'] != null
                      ? 'مصروفات حسابي'
                      : 'مصروفات الجهاز${_deviceNumber(index)}',
                  b['owner_id'] != null
                      ? Icons.person_outline_rounded
                      : Icons.phone_android_rounded,
                ),
            ],
            selected: book['id'] as String,
            onSelected: (id) => setState(() {
              _chosenBook = id;
              _chosenCurrency = null;
              _earlier = null;
            }),
          ),
          const SizedBox(height: 8),
        ],
        _monthBar(range),
        if (used.length > 1) ...[
          SegmentedPills<String>(
            options: [
              for (final code in used) (code, CurrencyCatalog.nameOf(code)),
            ],
            selected: currency,
            onSelected: (code) => setState(() => _chosenCurrency = code),
          ),
          const SizedBox(height: 10),
        ],
        _hero(summary),
        const SizedBox(height: 12),
        Row(
          children: [
            for (final (label, icon, run) in [
              ('مصروف', Icons.remove_rounded, () => _add(income: false)),
              ('دخل', Icons.add_rounded, () => _add(income: true)),
              ('المزيد', Icons.more_horiz_rounded, _more),
            ])
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  child: _action(label, icon, run),
                ),
              ),
          ],
        ),
        const SizedBox(height: 20),
        if (_remindersOff && hasPlans) ...[
          const FormNote(
            text: 'الإشعارات مغلقة، فلن يصلك تذكير. فعّلها من إعدادات الهاتف.',
            icon: Icons.notifications_off_outlined,
            color: AppColors.warningStrong,
          ),
          const SizedBox(height: 14),
        ],
        if (_earlier == null || dues.isNotEmpty) ...[
          HomeSectionTitle(
            'التزاماتي',
            inset: false,
            action: TextButton(onPressed: _manage, child: const Text('إدارة')),
          ),
          if (dues.isEmpty)
            const EmptyStateInline(
              'أضف إيجارك أو قسطك من «إدارة» ليُحجز مبلغه ويصلك تذكير.',
            )
          else
            AccountOptionGroup(
              children: [for (final due in dues) _dueTile(due)],
            ),
          const SizedBox(height: 6),
        ],
        if (categories.isNotEmpty) ...[
          const HomeSectionTitle('أين صرفت', inset: false),
          const SizedBox(height: 8),
          AccountOptionGroup(
            children: [
              for (final MapEntry(:key, :value) in categories)
                ListTile(
                  dense: true,
                  leading: Icon(expenseIcon(key), color: AppColors.textMuted),
                  title: Text(expenseCategories[key]!),
                  trailing: _money(value, currency),
                ),
            ],
          ),
        ],
        const HomeSectionTitle('العمليات', inset: false),
        const SizedBox(height: 8),
        if (ops.isEmpty)
          const EmptyStateInline('لا توجد عمليات في هذا الشهر.')
        else
          AccountOptionGroup(children: [for (final op in ops) _opTile(op)]),
      ],
    );
  }

  /// Two device books are told apart by a number, the latest used first.
  String _deviceNumber(int index) {
    final device = [
      for (final (i, b) in _books!.indexed)
        if (b['owner_id'] == null) i,
    ];
    return device.length < 2 ? '' : ' ${device.indexOf(index) + 1}';
  }

  Widget _action(String label, IconData icon, VoidCallback run) =>
      FilledButton.tonal(
        onPressed: run,
        style: FilledButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 12),
        ),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 18),
              const SizedBox(width: 6),
              Text(label),
            ],
          ),
        ),
      );

  Widget _monthBar(({DateTime start, DateTime end}) range) {
    final last = range.end.subtract(const Duration(days: 1));
    final label = range.start.day == 1
        ? DateFormat('MMMM yyyy', 'ar').format(range.start)
        : '${DateFormat('d MMMM', 'ar').format(range.start)} – '
              '${DateFormat('d MMMM', 'ar').format(last)}';
    final startDay = _book?['month_start_day'] as int? ?? 1;
    return Row(
      children: [
        IconButton(
          tooltip: 'الشهر السابق',
          onPressed: range.start.isAfter(ExpenseBook.firstDay(_store.today))
              ? () => setState(
                  () => _earlier = monthOf(
                    range.start.subtract(const Duration(days: 1)),
                    startDay,
                  ).start,
                )
              : null,
          icon: const Icon(Icons.chevron_left_rounded),
        ),
        Expanded(
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: AppTypography.titleMedium(color: AppColors.textPrimary),
          ),
        ),
        IconButton(
          tooltip: 'الشهر التالي',
          onPressed: _earlier == null
              ? null
              : () => setState(
                  () => _earlier =
                      monthOf(range.end, startDay).end.isAfter(_store.today)
                      ? null
                      : range.end,
                ),
          icon: const Icon(Icons.chevron_right_rounded),
        ),
      ],
    );
  }

  Widget _hero(ExpenseSummary s) {
    final currency = _currency;
    String money(int minor) => expenseMoney(minor, currency);
    final current = _earlier == null;
    final available = current ? s.available : null;
    final short = available != null && available < 0;
    final large = MediaQuery.textScalerOf(context).scale(14) >= 19;
    final white = AppTypography.bodySmall(color: AppColors.white);

    Widget amount(int minor, String key) => FittedBox(
      fit: BoxFit.scaleDown,
      alignment: AlignmentDirectional.centerStart,
      child: Text(
        money(minor),
        key: Key(key),
        style: AppTypography.displayMedium(color: AppColors.white),
      ),
    );

    return HeroCard(
      title: short
          ? 'التزاماتك أكثر مما معك بـ'
          : available != null
          ? 'المتاح للصرف'
          : 'صرفت هذا الشهر',
      icon: Icons.account_balance_wallet_outlined,
      surface: short ? AppColors.balanceOwedSurface : AppColors.summarySurface,
      fill: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 8),
          if (available != null) ...[
            amount(available.abs(), 'expenses-available'),
            if (s.perDay != null)
              Text(
                'باقي ${arabicDayCount(s.daysLeft)} ≈ ${money(s.perDay!)} في اليوم',
                style: white,
              ),
            HeroStats([
              ('معك', money(s.balance!)),
              ('محجوز', money(s.reserved)),
              ('صرفت', money(s.spent)),
            ], stacked: large),
          ] else ...[
            amount(s.spent, 'expenses-spent'),
            if (current) ...[
              if (s.reserved > 0)
                Text('باقي عليك ${money(s.reserved)}', style: white),
              TextButton(
                onPressed: _setBalance,
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.white,
                  padding: EdgeInsets.zero,
                ),
                child: const Text('كم معك الآن؟ اكتبه لتعرف المتاح لك'),
              ),
            ] else
              Text('دخل ${money(s.income)}', style: white),
          ],
        ],
      ),
    );
  }

  Widget _money(int minor, String currency, [Color? color]) => Text(
    expenseMoney(minor, currency),
    style: AppTypography.bodyMedium(
      color: color ?? AppColors.textPrimary,
    ).copyWith(fontWeight: FontWeight.w700),
  );

  Widget _dueTile(BookMap due) {
    final book = _book!;
    final open = ExpenseBook.isOpen(book, due);
    final late =
        open &&
        due['kind'] == 'bill' &&
        parseDay(due['due_on'] as String).isBefore(_store.today);
    final minor = open
        ? ExpenseBook.remaining(book, due)
        : ExpenseBook.paid(book, due);
    return ListTile(
      key: Key('due-${due['id']}'),
      onTap: open ? () => _dueActions(due) : null,
      leading: Icon(
        !open
            ? Icons.check_circle_rounded
            : late
            ? Icons.warning_amber_rounded
            : expenseIcon(due['category'] as String),
        color: !open
            ? AppColors.paymentGreen
            : late
            ? AppColors.debtRed
            : AppColors.primary,
      ),
      title: Text(due['name'] as String),
      subtitle: Text(
        '${expenseMoney(minor, due['currency'] as String)} • ${_dueLabel(due)}',
        style: AppTypography.caption(
          color: late ? AppColors.debtRed : AppColors.textSecondary,
        ),
      ),
      trailing: open
          ? CompactAction(
              label: due['kind'] == 'income' ? 'استلمت' : 'دفعت',
              onTap: () => _settle(due),
            )
          : null,
    );
  }

  Widget _opTile(BookMap op) {
    final kind = op['kind'] as String;
    // In the list of the currency it came into, an exchange shows that side.
    final incoming = kind == 'exchange' && op['currency'] != _currency;
    final minor = (incoming ? op['to_minor'] : op['minor']) as int;
    final note = op['note'] as String? ?? '';
    return ListTile(
      key: Key('op-${op['id']}'),
      onTap: () => _openOp(op),
      leading: Icon(switch (kind) {
        'balance' => Icons.account_balance_wallet_outlined,
        'exchange' => Icons.currency_exchange_rounded,
        _ => expenseIcon(op['category'] as String),
      }, color: AppColors.textMuted),
      title: Text(_opTitle(op)),
      subtitle: Text(
        [_dayLabel(op['day'] as String), if (note.isNotEmpty) note].join(' • '),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: _money(minor, _currency, switch (kind) {
        'income' => AppColors.paymentGreen,
        'expense' => AppColors.debtRed,
        _ => AppColors.textSecondary,
      }),
    );
  }
}
