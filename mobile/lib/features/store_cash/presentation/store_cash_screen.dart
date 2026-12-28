import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_decorations.dart';
import '../../../app/theme/app_scale.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/database/app_database.dart';
import '../../../core/finance/currency_info.dart';
import '../../../core/finance/money.dart';
import '../../../core/security/cloud_session.dart';
import '../../../core/services/cloud_error_text.dart';
import '../../../shared/widgets/account_components.dart';
import '../../../shared/widgets/empty_state.dart';
import '../../../shared/widgets/form_sheet_components.dart';
import '../../../shared/widgets/home_components.dart';
import '../../../shared/widgets/offline_note.dart';
import '../../../shared/widgets/thread_components.dart';
import '../../../shared/widgets/top_notice.dart';
import '../../auth/presentation/controllers/auth_controller.dart';
import '../../merchant/presentation/controllers/merchant_controller.dart';
import '../data/store_cash_entry.dart';
import '../data/store_cash_repository.dart';
import 'cash_entry_sheet.dart';

/// The route: takes the store, its currencies and the role from the account.
class StoreCashScreen extends ConsumerWidget {
  const StoreCashScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final store = ref.watch(merchantControllerProvider);
    final auth = ref.watch(authControllerProvider);
    final role =
        auth.businessRole ?? (store.isBusinessOwner ? 'owner' : 'viewer');
    if (!StoreCashRepository.roles.contains(role) || auth.userId == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('المصروفات والدخل')),
        body: const EmptyState(
          icon: Icons.lock_outline_rounded,
          title: 'هذه الصفحة غير متاحة لدورك في المتجر',
        ),
      );
    }
    return StoreCashView(
      repository: StoreCashRepository.instance,
      owner: auth.userId!,
      businessId: store.businessId,
      role: role,
      currencies: {
        store.currencyCode.toUpperCase(),
        for (final code in store.supportedCurrencies) code.toUpperCase(),
      }.toList(),
    );
  }
}

class StoreCashView extends StatefulWidget {
  const StoreCashView({
    super.key,
    required this.repository,
    required this.owner,
    required this.businessId,
    required this.role,
    required this.currencies,
  });

  final StoreCashRepository repository;
  final String owner, businessId, role;
  final List<String> currencies;

  @override
  State<StoreCashView> createState() => _StoreCashViewState();
}

class _StoreCashViewState extends State<StoreCashView> {
  List<StoreCashEntry>? _entries;
  bool _failed = false;
  bool _offline = false;
  bool _signIn = false;
  late DateTime _month;
  late String _currency = widget.currencies.first;
  CashEntryKind? _kind;

  bool get _keeper => StoreCashRepository.keepers.contains(widget.role);

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _month = DateTime(now.year, now.month);
    StoreCashRepository.changes.addListener(_load);
    _load();
    _refresh();
  }

  @override
  void dispose() {
    StoreCashRepository.changes.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final entries = await widget.repository.list(
        widget.owner,
        widget.businessId,
        widget.role,
      );
      if (mounted) {
        setState(() {
          _entries = entries;
          _failed = false;
        });
      }
    } catch (_) {
      if (mounted && AppDatabase.instance.accountId == widget.owner) {
        setState(() => _failed = _entries == null);
      }
    }
  }

  Future<void> _refresh() async {
    await widget.repository.flush(widget.owner);
    try {
      await widget.repository.pull(
        widget.owner,
        widget.businessId,
        widget.role,
      );
      if (mounted && _offline) setState(() => _offline = false);
    } catch (e) {
      debugPrint('[StoreCash] read deferred: ${e.runtimeType}');
      final signIn = await needsSignIn(e);
      if (mounted) {
        setState(() {
          _offline = isWaitingForConnection(e);
          _signIn = signIn;
        });
      }
    }
    await _load();
  }

  void _say(String text, {bool error = false}) =>
      TopNotice.of(context).showSnackBar(
        SnackBar(
          content: Text(text),
          backgroundColor: error ? AppColors.error : null,
        ),
      );

  Future<void> _add([CashEntryKind kind = CashEntryKind.expense]) async {
    final id = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.transparent,
      builder: (_) => CashEntrySheet(
        repository: widget.repository,
        owner: widget.owner,
        businessId: widget.businessId,
        currencies: widget.currencies,
        role: widget.role,
        initialKind: kind,
      ),
    );
    if (id == null || !mounted) return;
    final saved = await widget.repository.find(widget.owner, id);
    if (!mounted) return;
    if (saved != null) {
      // Show the entry just made, whatever was selected before.
      setState(() {
        _month = DateTime(saved.date.year, saved.date.month);
        _currency = saved.currency;
        if (_kind != null) _kind = saved.kind;
      });
    }
    await _tell(id, done: 'سُجّلت العملية.');
  }

  /// Tells the outcome of the last step on [id]: a refusal with its reason,
  /// or that it waits for internet.
  Future<void> _tell(String id, {required String done}) async {
    final entry = await widget.repository.sendNow(widget.owner, id);
    if (!mounted || entry == null) return;
    final refusal = entry.error ?? entry.voidError;
    if (refusal != null) {
      _say('لم يقبل الخادم العملية: $refusal', error: true);
    } else if (entry.unsent) {
      _say('حُفظت على جهازك، وتُرفع تلقائيًا عند توفر الإنترنت.');
    } else {
      _say(done);
    }
  }

  Future<void> _open(StoreCashEntry entry) async {
    final action = await showModalBottomSheet<_EntryAction>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.transparent,
      builder: (_) => _EntryDetails(
        entry: entry,
        canCancel: _keeper,
        mine: entry.createdBy == widget.owner,
      ),
    );
    if (action == null || !mounted) return;
    switch (action) {
      case _EntryAction.remove:
        final removed = await widget.repository.remove(
          widget.owner,
          entry.requestId,
        );
        if (!mounted) return;
        _say(
          removed
              ? 'حُذفت العملية من هذا الجهاز.'
              : 'وصلت العملية إلى الخادم. ألغها من تفاصيلها.',
        );
      case _EntryAction.retry:
        await widget.repository.retry(widget.owner, entry.requestId);
        if (mounted) await _tell(entry.requestId, done: 'قُبلت العملية.');
      case _EntryAction.cancel:
        final reason = await _askReason();
        if (reason == null || !mounted) return;
        await widget.repository.cancel(widget.owner, entry.requestId, reason);
        if (mounted) await _tell(entry.requestId, done: 'أُلغيت العملية.');
    }
  }

  Future<String?> _askReason() async {
    final reason = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('إلغاء العملية'),
        content: TextField(
          controller: reason,
          maxLength: 300,
          decoration: const InputDecoration(
            labelText: 'سبب الإلغاء (اختياري)',
            helperText: 'تبقى العملية في السجل وتخرج من الحسابات.',
            helperMaxLines: 2,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('رجوع'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.error),
            onPressed: () => Navigator.pop(dialogContext, reason.text),
            child: const Text('إلغاء العملية'),
          ),
        ],
      ),
    );
  }

  void _moveMonth(int by) =>
      setState(() => _month = DateTime(_month.year, _month.month + by));

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: AppColors.backgroundLight,
    appBar: AppBar(
      backgroundColor: AppColors.backgroundLight,
      foregroundColor: AppColors.textPrimary,
      title: const Text('المصروفات والدخل'),
    ),
    floatingActionButton: _entries == null
        ? null
        : FloatingActionButton.extended(
            onPressed: _add,
            icon: const Icon(Icons.add_rounded),
            label: const Text('عملية جديدة'),
          ),
    body: _failed
        ? EmptyState(
            icon: Icons.refresh_rounded,
            title: 'تعذر فتح السجل على هذا الجهاز',
            action: TextButton(
              onPressed: _load,
              child: const Text('إعادة المحاولة'),
            ),
          )
        : _entries == null
        ? const Center(child: CircularProgressIndicator())
        : RefreshIndicator(onRefresh: _refresh, child: _list()),
  );

  Widget _list() {
    final all = _entries!;
    // A currency turned off later still has its old entries.
    final currencies = {
      ...widget.currencies,
      for (final e in all) e.currency,
    }.toList();
    final month = all
        .where(
          (e) =>
              e.currency == _currency &&
              e.date.year == _month.year &&
              e.date.month == _month.month,
        )
        .toList();
    var income = 0, expenses = 0;
    for (final e in month.where((e) => e.counts)) {
      e.isExpense ? expenses += e.amountMinor : income += e.amountMinor;
    }
    final shown = month.where((e) => _kind == null || e.kind == _kind).toList();
    final elsewhere = all.where((e) => e.unsent && !month.contains(e)).toList();
    String money(int minor) =>
        formatMoneyAmount(Money.fromMinorUnits(minor).toDouble(), _currency);
    final now = DateTime.now();
    final latest = _month.year == now.year && _month.month == now.month;
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
      children: [
        if (_offline)
          OfflineNote(
            _signIn
                ? OfflineNote.signIn
                : 'تُسجَّل العمليات على جهازك، وتُرفع عند توفر الإنترنت.',
          ),
        Row(
          children: [
            IconButton(
              tooltip: 'الشهر السابق',
              onPressed: () => _moveMonth(-1),
              icon: const Icon(Icons.chevron_left_rounded),
            ),
            Expanded(
              child: Text(
                DateFormat('MMMM yyyy', 'ar').format(_month),
                textAlign: TextAlign.center,
                style: AppTypography.titleMedium(color: AppColors.textPrimary),
              ),
            ),
            IconButton(
              tooltip: 'الشهر التالي',
              onPressed: latest ? null : () => _moveMonth(1),
              icon: const Icon(Icons.chevron_right_rounded),
            ),
          ],
        ),
        if (currencies.length > 1) ...[
          const SizedBox(height: 6),
          SegmentedPills<String>(
            options: [
              for (final code in currencies)
                (code, CurrencyCatalog.nameOf(code)),
            ],
            selected: _currency,
            onSelected: (code) => setState(() => _currency = code),
          ),
        ],
        const SizedBox(height: 12),
        ReportMetrics([
          (
            _keeper ? 'المصروفات' : 'ما سجّلته مصروفًا',
            money(expenses),
            Icons.trending_down_rounded,
            expenses == 0 ? AppColors.textMuted : AppColors.debtRed,
          ),
          (
            _keeper ? 'الدخل النقدي' : 'ما سجّلته دخلًا',
            money(income),
            Icons.trending_up_rounded,
            income == 0 ? AppColors.textMuted : AppColors.paymentGreen,
          ),
        ]),
        const SizedBox(height: 14),
        SegmentedPills<CashEntryKind?>(
          options: const [
            (null, 'الكل'),
            (CashEntryKind.expense, 'المصروفات'),
            (CashEntryKind.income, 'الدخل'),
          ],
          selected: _kind,
          onSelected: (k) => setState(() => _kind = k),
        ),
        const SizedBox(height: 14),
        if (elsewhere.isNotEmpty)
          AccountOptionGroup(
            title: 'تحتاج انتباهك من فترات أخرى',
            children: [for (final e in elsewhere) _tile(e)],
          ),
        if (shown.isEmpty)
          EmptyState(
            icon: Icons.receipt_long_outlined,
            title: 'لا توجد عمليات في هذا الشهر',
            subtitle:
                'سجّل ما يصرفه المتجر وما يقبضه نقدًا، لتعرف ربحك التقديري.',
          )
        else
          for (final day in {for (final e in shown) e.date})
            AccountOptionGroup(
              title: _dayLabel(day),
              children: [
                for (final e in shown.where((e) => e.date == day)) _tile(e),
              ],
            ),
      ],
    );
  }

  String _dayLabel(DateTime day) {
    final today = DateUtils.dateOnly(DateTime.now());
    if (day == today) return 'اليوم';
    if (day == DateTime(today.year, today.month, today.day - 1)) return 'أمس';
    return DateFormat('EEEE d MMMM', 'ar').format(day);
  }

  Widget _tile(StoreCashEntry e) {
    final color = e.isExpense ? AppColors.debtRed : AppColors.paymentGreen;
    final off = !e.counts;
    return ListTile(
      key: ValueKey(e.requestId),
      onTap: () => _open(e),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
      leading: Container(
        width: 38,
        height: 38,
        decoration: BoxDecoration(
          color: color.withValues(alpha: off ? .05 : .1),
          borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
        ),
        child: Icon(
          cashCategory(e.kind, e.category).$3,
          size: 20,
          color: off ? AppColors.textMuted : color,
        ),
      ),
      title: Text(
        e.categoryLabel,
        style: AppTypography.titleSmall(color: AppColors.textPrimary),
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (e.note.isNotEmpty)
            Text(
              e.note,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTypography.caption(color: AppColors.textMuted),
            ),
          if (_status(e) case (final label, final tone))
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: StatusPill(label, color: tone),
            ),
        ],
      ),
      trailing: Text(
        formatMoneyAmount(e.amount, e.currency),
        style: AppTypography.titleSmall(
          color: off ? AppColors.textMuted : color,
        ).copyWith(decoration: off ? TextDecoration.lineThrough : null),
      ),
    );
  }
}

(String, Color)? _status(StoreCashEntry e) {
  if (e.status == CashEntryStatus.refused) {
    return ('لم يقبلها الخادم', AppColors.error);
  }
  if (e.voidError != null) return ('تعذر إلغاؤها', AppColors.error);
  if (e.voided) return ('ملغاة', AppColors.textMuted);
  if (e.voidPending) return ('الإلغاء بانتظار الرفع', AppColors.warning);
  if (e.status == CashEntryStatus.pending) {
    return ('بانتظار الرفع', AppColors.warning);
  }
  return null;
}

enum _EntryAction { remove, retry, cancel }

class _EntryDetails extends StatelessWidget {
  const _EntryDetails({
    required this.entry,
    required this.canCancel,
    required this.mine,
  });

  final StoreCashEntry entry;
  final bool canCancel, mine;

  @override
  Widget build(BuildContext context) {
    final e = entry;
    final color = e.isExpense ? AppColors.debtRed : AppColors.paymentGreen;
    final refusal = e.error ?? e.voidError;
    Widget line(String label, String value) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 96,
            child: Text(label, style: AppTypography.bodySmall()),
          ),
          Expanded(
            child: Text(
              value,
              style: AppTypography.bodyMedium(color: AppColors.textPrimary),
            ),
          ),
        ],
      ),
    );
    void done(_EntryAction action) => Navigator.pop(context, action);
    final cancellable =
        canCancel && !e.voided && !e.voidPending && !e.removable;
    return FormSheet(
      title: e.categoryLabel,
      subtitle: e.isExpense ? 'مصروف' : 'دخل نقدي',
      icon: cashCategory(e.kind, e.category).$3,
      accent: color,
      actions: [
        if (e.status == CashEntryStatus.refused)
          FilledButton(
            onPressed: () => done(_EntryAction.retry),
            child: const Text('إعادة الإرسال'),
          ),
        if (e.removable)
          OutlinedButton(
            onPressed: () => done(_EntryAction.remove),
            child: const Text('حذف'),
          ),
        if (cancellable)
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.error),
            onPressed: () => done(_EntryAction.cancel),
            child: const Text('إلغاء العملية'),
          ),
        if (e.status != CashEntryStatus.refused)
          OutlinedButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('إغلاق'),
          ),
      ],
      children: [
        Text(
          formatMoneyAmount(e.amount, e.currency),
          style: AppTypography.financialAmount(color: color),
        ),
        const SizedBox(height: AppSpace.sm),
        if (refusal != null) ...[
          FormNote(
            icon: Icons.error_outline_rounded,
            color: AppColors.error,
            text: refusal,
          ),
          const SizedBox(height: AppSpace.sm),
        ],
        line('التاريخ', DateFormat('yyyy/MM/dd').format(e.date)),
        line(
          e.isExpense ? 'طريقة الدفع' : 'طريقة القبض',
          e.paymentMethod == 'cash' ? 'نقدًا' : 'بنك أو محفظة',
        ),
        if (e.note.isNotEmpty) line('ملاحظة', e.note),
        if (canCancel) line('سجّلها', mine ? 'أنت' : 'أحد أفراد فريق المتجر'),
        if (_status(e) case (final label, _)) line('الحالة', label),
        if ((e.voided || e.voidPending) && (e.voidReason ?? '').isNotEmpty)
          line('سبب الإلغاء', e.voidReason!),
        if (!canCancel && !e.removable && !e.voided)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: FormNote(
              text: 'لإلغاء هذه العملية اطلب ذلك من مالك المتجر أو المدير.',
            ),
          ),
      ],
    );
  }
}
