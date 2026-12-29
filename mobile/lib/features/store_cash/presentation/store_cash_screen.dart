import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_decorations.dart';
import '../../../app/theme/app_scale.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/database/app_database.dart';
import '../../../core/finance/currency_info.dart';
import '../../../core/formatting/code_point_limit.dart';
import '../../../core/security/cloud_session.dart';
import '../../../core/services/cloud_error_text.dart';
import '../../../shared/widgets/empty_state.dart';
import '../../../shared/widgets/form_sheet_components.dart';
import '../../../shared/widgets/home_components.dart';
import '../../../shared/widgets/offline_note.dart';
import '../../../shared/widgets/photo_viewer.dart';
import '../../../shared/widgets/thread_components.dart';
import '../../../shared/widgets/top_notice.dart';
import '../../auth/presentation/controllers/auth_controller.dart';
import '../../merchant/presentation/controllers/merchant_controller.dart';
import '../../merchant/presentation/widgets/attachment_picker_widget.dart';
import '../data/cash_receipt_repository.dart';
import '../data/store_cash_entry.dart';
import '../data/store_cash_repository.dart';
import '../data/store_cash_summary.dart';
import 'cash_entry_sheet.dart';
import 'store_cash_overview.dart';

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
    this.receipts,
  });

  final StoreCashRepository repository;

  /// Where receipt photos are read from; replaced in tests.
  final CashReceiptRepository? receipts;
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
  late CashFilter _filter;
  final _search = TextEditingController();
  Timer? _searching;

  /// The add button folds to its icon while the list is read downwards.
  final _addFolded = ValueNotifier(false);

  /// The kind as it was before a category was chosen; choosing one may set it.
  CashEntryKind? _kindBefore;
  late final _receipts = widget.receipts ?? CashReceiptRepository();

  bool get _keeper => StoreCashRepository.keepers.contains(widget.role);

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _filter = CashFilter(
      month: DateTime(now.year, now.month),
      currency: widget.currencies.first,
    );
    StoreCashRepository.changes.addListener(_load);
    _load();
    _refresh();
  }

  @override
  void dispose() {
    StoreCashRepository.changes.removeListener(_load);
    _searching?.cancel();
    _search.dispose();
    _addFolded.dispose();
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

  void _say(String text, {bool error = false}) {
    if (!mounted) return;
    TopNotice.of(context).showSnackBar(
      SnackBar(
        content: Text(text),
        backgroundColor: error ? AppColors.error : null,
      ),
    );
  }

  /// The form, for a new entry of [kind] or to correct [editing].
  Future<String?> _form({
    CashEntryKind kind = CashEntryKind.expense,
    StoreCashEntry? editing,
  }) => showModalBottomSheet<String>(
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
      editing: editing,
    ),
  );

  Future<void> _add([CashEntryKind kind = CashEntryKind.expense]) async {
    final id = await _form(kind: kind);
    if (id != null && mounted) await _saved(id, done: 'سُجّلت العملية.');
  }

  Future<void> _edit(String requestId) async {
    // Read again: it may have changed while its details were open.
    final entry = await widget.repository.find(widget.owner, requestId);
    if (entry == null || !mounted) return;
    final id = await _form(editing: entry);
    if (id != null && mounted) await _saved(id, done: 'عُدّلت العملية.');
  }

  /// Shows the entry just saved, whatever was selected before, and tells what
  /// became of it.
  Future<void> _saved(String id, {required String done}) async {
    final saved = await widget.repository.find(widget.owner, id);
    if (!mounted) return;
    if (saved != null) _reveal(saved);
    await _tell(id, done: done);
  }

  /// Tells the outcome of the last step on [id]: a refusal with its reason,
  /// or that it waits for internet.
  Future<void> _tell(String id, {required String done}) async {
    final entry = await widget.repository.sendNow(widget.owner, id);
    if (!mounted || entry == null) return;
    final refusal = entry.error ?? entry.voidError;
    if (refusal != null) {
      _say('لم يقبل الخادم العملية: $refusal', error: true);
      // A correction or cancellation refused: what the server holds is not
      // what this device took it to be, so the totals are read again.
      if (entry.replacesRequestId != null || entry.voidError != null) {
        unawaited(_refresh());
      }
    } else if (entry.status != CashEntryStatus.synced || entry.voidPending) {
      // A photo still waiting does not make the entry unsaved.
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
        repository: widget.repository,
        receipts: _receipts,
        owner: widget.owner,
        role: widget.role,
        entry: entry,
        say: _say,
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
      case _EntryAction.edit:
        await _edit(entry.requestId);
      case _EntryAction.replacement:
        final next = await widget.repository.replacementOf(
          widget.owner,
          entry.requestId,
        );
        if (next != null && mounted) await _open(next);
      case _EntryAction.cancel:
        final reason = await _askReason();
        if (reason == null || !mounted) return;
        final cancelled = await widget.repository.cancel(
          widget.owner,
          entry.requestId,
          reason,
        );
        if (!mounted) return;
        if (cancelled) {
          await _tell(entry.requestId, done: 'أُلغيت العملية.');
        } else {
          _say(
            'لم تُلغَ العملية؛ تغيّرت حالتها. راجعها من القائمة.',
            error: true,
          );
          // The notice sends the person to the list: show it there, even if
          // it was opened from another month or is a hidden row by now.
          _reveal(entry);
          setState(() => _filter = _filter.copyWith(showCancelled: true));
          await _refresh();
        }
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
          inputFormatters: const [CodePointLimitFormatter(300)],
          buildCounter: codePointCounter(reason),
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

  /// Moves to the entry's month and currency, and drops whatever filter would
  /// hide it.
  void _reveal(StoreCashEntry saved) {
    var next = _at(DateTime(saved.date.year, saved.date.month), saved.currency);
    if (next.category != null && next.category != saved.category ||
        next.kind != null && next.kind != saved.kind) {
      next = _withoutCategory(next);
    }
    if (next.kind != null && next.kind != saved.kind) {
      next = next.copyWith(kind: saved.kind);
    }
    if (next.paymentMethod != null &&
        next.paymentMethod != saved.paymentMethod) {
      next = next.copyWith(clearPaymentMethod: true);
    }
    if (!matchesQuery(saved, next.query)) {
      _dropSearchText();
      next = next.copyWith(query: '');
    }
    setState(() => _filter = next);
  }

  CashFilter _withoutCategory(CashFilter filter) => filter.category == null
      ? filter
      : filter.copyWith(
          kind: _kindBefore,
          clearKind: _kindBefore == null,
          clearCategory: true,
        );

  /// Another month or currency has its own categories; the search stays.
  CashFilter _at(DateTime month, String currency) =>
      (month == _filter.month && currency == _filter.currency
              ? _filter
              : _withoutCategory(_filter))
          .copyWith(month: month, currency: currency);

  void _moveMonth(int by) => setState(
    () => _filter = _at(
      DateTime(_filter.month.year, _filter.month.month + by),
      _filter.currency,
    ),
  );

  void _searchFor(String text) {
    _searching?.cancel();
    _searching = Timer(const Duration(milliseconds: 300), () {
      if (mounted) {
        setState(() => _filter = _filter.copyWith(query: _search.text));
      }
    });
  }

  void _dropSearchText() {
    _searching?.cancel();
    _search.clear();
  }

  bool get _isSearching => _filter.query.trim().isNotEmpty;

  void _clearSearch() {
    _dropSearchText();
    setState(() => _filter = _filter.copyWith(query: ''));
  }

  void _showCancelled(bool on) =>
      setState(() => _filter = _filter.copyWith(showCancelled: on));

  int get _activeFilters => [
    _filter.category != null,
    _filter.paymentMethod != null,
    _filter.showCancelled,
  ].where((on) => on).length;

  /// The sheet is a route of its own: it is rebuilt here after each choice.
  Future<void> _openFilters() => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppColors.transparent,
    builder: (_) => StatefulBuilder(
      builder: (_, rebuild) {
        void apply(VoidCallback change) {
          change();
          rebuild(() {});
        }

        return CashFilterSheet(
          filter: _filter,
          onCategory: (chosen) => apply(() => _chooseCategory(chosen)),
          onPaymentMethod: (method) => apply(
            () => setState(
              () => _filter = _filter.copyWith(
                paymentMethod: method,
                clearPaymentMethod: method == null,
              ),
            ),
          ),
          onShowCancelled: (on) => apply(() => _showCancelled(on)),
          onClear: () => apply(() {
            _chooseCategory(null);
            setState(
              () => _filter = _filter.copyWith(
                clearPaymentMethod: true,
                showCancelled: false,
              ),
            );
          }),
        );
      },
    ),
  );

  bool _onScroll(ScrollUpdateNotification scroll) {
    if (scroll.depth != 0 || scroll.metrics.axis != Axis.vertical) return false;
    final by = scroll.scrollDelta ?? 0;
    if (scroll.metrics.pixels <= 0 || by < 0) {
      _addFolded.value = false;
    } else if (by > 0) {
      _addFolded.value = true;
    }
    return false;
  }

  void _clearFilters() => setState(
    () => _filter = _filter.copyWith(
      clearKind: true,
      clearCategory: true,
      clearPaymentMethod: true,
    ),
  );

  /// A category stays only while it means the same: «other» is one thing for
  /// an expense and another for income.
  void _chooseKind(CashEntryKind? kind) {
    final category = _filter.category;
    final keeps =
        kind == _filter.kind ||
        category == null ||
        category != 'other' &&
            (kind == null ||
                cashCategories[kind]!.any((c) => c.$1 == category));
    _kindBefore = kind;
    setState(
      () => _filter = _filter.copyWith(
        kind: kind,
        clearKind: kind == null,
        clearCategory: !keeps,
      ),
    );
  }

  /// Filters by [category], moving to [kind] when one is given.
  void _selectCategory(CashEntryKind? kind, String category) {
    if (_filter.category == null) _kindBefore = _filter.kind;
    setState(() => _filter = _filter.copyWith(kind: kind, category: category));
  }

  void _chooseCategory((CashEntryKind, String)? chosen) {
    if (chosen == null) {
      setState(() => _filter = _withoutCategory(_filter));
    } else {
      // «other» alone would take both kinds.
      _selectCategory(chosen.$2 == 'other' ? chosen.$1 : null, chosen.$2);
    }
  }

  /// The expense category the list is filtered by.
  String? get _chosenExpense =>
      _filter.kind == CashEntryKind.income ||
          _filter.category == 'other' && _filter.kind == null
      ? null
      : _filter.category;

  void _tapExpense(String code) => code == _chosenExpense
      ? _chooseCategory(null)
      : _selectCategory(CashEntryKind.expense, code);

  /// What depends only on the entries, the month and the currency: kept while
  /// those do not change.
  _Month? _monthShown;

  _Month _monthOf(List<StoreCashEntry> all) {
    final kept = _monthShown;
    if (kept != null &&
        identical(kept.all, all) &&
        kept.month == _filter.month &&
        kept.currency == _filter.currency) {
      return kept;
    }
    return _monthShown = _Month(all, _filter.month, _filter.currency);
  }

  /// The list, filtered and by day.
  (List<StoreCashEntry>, CashFilter)? _daysFor;
  List<(DateTime, int, int, List<StoreCashEntry>)> _days = const [];

  List<(DateTime, int, int, List<StoreCashEntry>)> _daysOf(
    List<StoreCashEntry> all,
  ) {
    if (!identical(_daysFor?.$1, all) || !identical(_daysFor?.$2, _filter)) {
      _daysFor = (all, _filter);
      // A shorter list may have nothing left to scroll back.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _addFolded.value = false;
      });
      _days = groupByDay(filterEntries(all, _filter));
    }
    return _days;
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: AppColors.backgroundLight,
    appBar: AppBar(
      backgroundColor: AppColors.backgroundLight,
      foregroundColor: AppColors.textPrimary,
      title: const Text('المصروفات والدخل'),
    ),
    // Over the keyboard it would cover the search results.
    floatingActionButton:
        _entries == null || MediaQuery.viewInsetsOf(context).bottom > 0
        ? null
        : ValueListenableBuilder(
            valueListenable: _addFolded,
            builder: (_, folded, _) => FloatingActionButton.extended(
              onPressed: _add,
              isExtended: !folded,
              tooltip: folded ? 'عملية جديدة' : null,
              icon: const Icon(Icons.add_rounded),
              label: const Text('عملية جديدة'),
            ),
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
        : RefreshIndicator(
            onRefresh: _refresh,
            child: NotificationListener<ScrollUpdateNotification>(
              onNotification: _onScroll,
              child: _list(),
            ),
          ),
  );

  Widget _list() {
    final all = _entries!;
    final month = _monthOf(all);
    final days = _daysOf(all);
    return CustomScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 96),
          sliver: SliverMainAxisGroup(
            slivers: [
              SliverToBoxAdapter(child: _header(all, month)),
              if (month.elsewhere.isNotEmpty)
                ..._group(
                  Padding(
                    padding: const EdgeInsetsDirectional.fromSTEB(6, 0, 6, 8),
                    child: Semantics(
                      header: true,
                      child: Text(
                        'تحتاج انتباهك من فترات أخرى',
                        style: AppTypography.bodySmall(
                          color: AppColors.textSecondary,
                        ).copyWith(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                  month.elsewhere,
                ),
              // Another month or filter comes in softly; typing does not.
              TweenAnimationBuilder<double>(
                key: ValueKey((
                  _filter.month,
                  _filter.currency,
                  _filter.kind,
                  _filter.category,
                )),
                tween: Tween(begin: 0, end: 1),
                duration: cashMotion(context),
                builder: (_, opacity, list) =>
                    SliverOpacity(opacity: opacity, sliver: list),
                child: SliverMainAxisGroup(
                  slivers: [
                    if (days.isEmpty)
                      SliverToBoxAdapter(child: _nothing(all, month))
                    else
                      for (final (day, expenses, income, entries) in days)
                        ..._group(
                          CashDayHeader(
                            day: _dayLabel(day),
                            expenses: expenses,
                            income: income,
                            currency: _filter.currency,
                          ),
                          entries,
                        ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// A titled card of rows, built as they come into view.
  List<Widget> _group(Widget title, List<StoreCashEntry> entries) => [
    SliverToBoxAdapter(child: title),
    DecoratedSliver(
      decoration: BoxDecoration(
        color: AppColors.surfaceLight,
        borderRadius: AppDecorations.roundedMedium,
        border: Border.all(color: AppColors.borderLight),
      ),
      sliver: SliverList.separated(
        itemCount: entries.length,
        separatorBuilder: (_, _) => const Divider(
          height: 1,
          thickness: 1,
          color: AppColors.borderLight,
          indent: 74,
        ),
        itemBuilder: (_, i) =>
            Material(type: MaterialType.transparency, child: _tile(entries[i])),
      ),
    ),
    const SliverToBoxAdapter(child: SizedBox(height: 20)),
  ];

  Widget _header(List<StoreCashEntry> all, _Month month) {
    // A currency turned off later still has its old entries.
    final currencies = {
      ...widget.currencies,
      for (final e in all) e.currency,
    }.toList();
    final now = DateTime.now();
    final shown = _filter.month;
    final latest = shown.year == now.year && shown.month == now.month;
    final categories = month.summary.expenseCategories;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_offline)
          OfflineNote(
            _signIn
                ? OfflineNote.signIn
                : 'تُسجَّل العمليات على جهازك، وتُرفع عند توفر الإنترنت.',
          ),
        CashMonthCard(
          month: DateFormat('MMMM yyyy', 'ar').format(shown),
          summary: month.summary,
          currency: _filter.currency,
          previousMonth: DateFormat(
            'MMMM',
            'ar',
          ).format(DateTime(shown.year, shown.month - 1)),
          ownOnly: !_keeper,
          compact: _isSearching,
          onPrevious: () => _moveMonth(-1),
          onNext: latest ? null : () => _moveMonth(1),
        ),
        if (currencies.length > 1) ...[
          const SizedBox(height: 10),
          SegmentedPills<String>(
            options: [
              for (final code in currencies)
                (code, CurrencyCatalog.nameOf(code)),
            ],
            selected: _filter.currency,
            onSelected: (code) =>
                setState(() => _filter = _at(_filter.month, code)),
          ),
        ],
        const SizedBox(height: 14),
        if (categories.isNotEmpty &&
            !_isSearching &&
            _filter.kind != CashEntryKind.income) ...[
          CashCategoryStrip(
            categories: categories,
            currency: _filter.currency,
            selected: _chosenExpense,
            onTap: _tapExpense,
          ),
          const SizedBox(height: 14),
        ],
        // Keyed: a note appearing above must not take the field's focus.
        CashSearchBar(
          key: const ValueKey('cash-filters'),
          search: _search,
          activeFilters: _activeFilters,
          onQueryChanged: _searchFor,
          onQueryCleared: _clearSearch,
          onFilters: _openFilters,
        ),
        const SizedBox(height: 10),
        SegmentedPills<CashEntryKind?>(
          options: const [
            (null, 'الكل'),
            (CashEntryKind.expense, 'المصروفات'),
            (CashEntryKind.income, 'الدخل'),
          ],
          selected: _filter.kind,
          onSelected: _chooseKind,
        ),
        const SizedBox(height: 16),
      ],
    );
  }

  /// Why the list is empty.
  Widget _nothing(List<StoreCashEntry> all, _Month month) {
    if (all.isEmpty) {
      return const EmptyState(
        icon: Icons.receipt_long_outlined,
        // Only what this device has: a read may not have happened yet, and
        // a cashier gets their own entries alone.
        title: 'لا توجد عمليات على هذا الجهاز بعد',
        subtitle: 'سجّل ما يصرفه المتجر وما يقبضه نقدًا، لتعرف ربحك التقديري.',
      );
    }
    if (month.isEmpty) {
      final currencies =
          widget.currencies.length > 1 ||
          all.any((e) => e.currency != _filter.currency);
      return EmptyState(
        icon: Icons.receipt_long_outlined,
        title: currencies
            ? 'لا توجد عمليات بهذه العملة في هذا الشهر'
            : 'لا توجد عمليات في هذا الشهر',
      );
    }
    final filtering =
        _filter.kind != null ||
        _filter.category != null ||
        _filter.paymentMethod != null;
    if (!_isSearching && !filtering) {
      return EmptyState(
        icon: Icons.receipt_long_outlined,
        title: 'كل عمليات هذا الشهر ملغاة أو معدَّلة',
        action: TextButton(
          onPressed: () => _showCancelled(true),
          child: const Text('عرضها'),
        ),
      );
    }
    return EmptyState(
      icon: Icons.search_off_rounded,
      title: 'لا توجد عمليات مطابقة',
      action: TextButton(
        onPressed: _isSearching ? _clearSearch : _clearFilters,
        child: Text(_isSearching ? 'مسح البحث' : 'مسح التصفية'),
      ),
    );
  }

  String _dayLabel(DateTime day) {
    final today = DateUtils.dateOnly(DateTime.now());
    if (day == today) return 'اليوم';
    if (day == DateTime(today.year, today.month, today.day - 1)) return 'أمس';
    return DateFormat('EEEE d MMMM', 'ar').format(day);
  }

  Widget _tile(StoreCashEntry e) {
    final off = !e.counts;
    final muted = AppTypography.caption(color: AppColors.textMuted);
    final payee = e.payee.isEmpty ? '' : '\u2068${e.payee}\u2069 · ';
    return ListTile(
      key: ValueKey(e.requestId),
      onTap: () => _open(e),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
      leading: Container(
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          color: off ? AppColors.borderSubtle : AppColors.primaryContainer,
          borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
        ),
        child: Icon(
          cashCategory(e.kind, e.category).$3,
          size: 20,
          color: off ? AppColors.textMuted : AppColors.primary,
        ),
      ),
      title: Text(
        e.categoryLabel,
        style: AppTypography.titleSmall(color: AppColors.textPrimary),
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Flexible(
                child: Text(
                  '$payee${_methodName(e)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: muted,
                ),
              ),
              if (_photoMark(e) case (final icon, final label, final tone)) ...[
                const SizedBox(width: 4),
                Icon(icon, size: 14, color: tone, semanticLabel: label),
              ],
            ],
          ),
          if (e.note.isNotEmpty)
            Text(
              e.note,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: muted,
            ),
          if (_status(e) case (final label, final tone))
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: StatusPill(label, color: tone),
            ),
        ],
      ),
      // A large amount shrinks rather than push the words off the row.
      trailing: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 110),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Text(
            cashEntryAmount(e),
            style:
                AppTypography.titleSmall(
                  color: off
                      ? AppColors.textMuted
                      : e.isExpense
                      ? AppColors.textPrimary
                      : AppColors.paymentGreen,
                ).copyWith(
                  decoration: e.voided || e.amended
                      ? TextDecoration.lineThrough
                      : null,
                ),
          ),
        ),
      ),
    );
  }
}

/// The part of the page that follows the month and currency alone.
class _Month {
  _Month(this.all, this.month, this.currency)
    : summary = summarizeMonth(all, month, currency) {
    for (final e in all) {
      final here =
          e.currency == currency &&
          e.date.year == month.year &&
          e.date.month == month.month;
      if (here) {
        isEmpty = false;
      } else if (e.unsent) {
        elsewhere.add(e);
      }
    }
  }

  final List<StoreCashEntry> all;
  final DateTime month;
  final String currency;
  final CashMonthSummary summary;

  /// Unsent entries of other months and currencies.
  final elsewhere = <StoreCashEntry>[];
  bool isEmpty = true;
}

/// An entry with a photo, here or on the server.
bool _hasPhotoOf(StoreCashEntry e) =>
    e.receiptState != ReceiptState.none ||
    e.receiptFileId != null ||
    e.receiptPath != null ||
    (e.hasReceipt && !e.voided);

/// The server was promised a photo, and neither it nor this device has one.
bool _photoMissingOf(StoreCashEntry e) =>
    e.hasReceipt &&
    e.receiptState == ReceiptState.none &&
    e.receiptFileId == null &&
    e.receiptPath == null;

/// What a row says about the photo, as its details would.
(IconData, String, Color)? _photoMark(StoreCashEntry e) {
  if (!_hasPhotoOf(e)) return null;
  if (_photoMissingOf(e)) {
    return (
      Icons.image_not_supported_outlined,
      'صورة الفاتورة لم تصل بعد',
      AppColors.textMuted,
    );
  }
  return switch (e.receiptState) {
    ReceiptState.pending => (
      Icons.cloud_upload_outlined,
      'صورة بانتظار الرفع',
      AppColors.warning,
    ),
    ReceiptState.refused => (
      Icons.broken_image_outlined,
      'لم يقبل الخادم الصورة',
      AppColors.error,
    ),
    _ => (Icons.attach_file_rounded, 'صورة مرفقة', AppColors.textSecondary),
  };
}

(String, Color)? _status(StoreCashEntry e) {
  if (e.status == CashEntryStatus.refused) {
    return ('لم يقبلها الخادم', AppColors.error);
  }
  if (e.voidError != null) return ('تعذر إلغاؤها', AppColors.error);
  // Before «ملغاة»: a corrected original is stored as voided too.
  if (e.amended) return ('عُدّلت', AppColors.textMuted);
  if (e.voided) return ('ملغاة', AppColors.textMuted);
  if (e.voidPending) return ('الإلغاء بانتظار الرفع', AppColors.warning);
  if (e.amendPending) return ('التعديل بانتظار الرفع', AppColors.warning);
  if (e.status == CashEntryStatus.pending) {
    return ('بانتظار الرفع', AppColors.warning);
  }
  return null;
}

String _methodName(StoreCashEntry e) =>
    e.paymentMethod == 'cash' ? 'نقدًا' : 'بنك أو محفظة';

String _day(StoreCashEntry e) => DateFormat('yyyy/MM/dd').format(e.date);

/// «قبل ← بعد», each value isolated: two Latin ones would otherwise join the
/// arrow into one left-to-right run, and read in reverse.
String _change(String before, String after) =>
    '\u2068$before\u2069 ← \u2068$after\u2069';

/// What a correction changed, each field as «قبل ← بعد».
List<(String, String)> _changes(StoreCashEntry before, StoreCashEntry after) {
  String text(String value) => value.isEmpty ? '—' : value;
  bool photo(StoreCashEntry e) => e.hasReceipt || e.receiptFileId != null;
  // A photo the server did not have yet gets its file id later: that alone
  // is no change.
  final otherPhoto =
      photo(before) &&
      photo(after) &&
      before.receiptFileId != null &&
      before.receiptFileId != after.receiptFileId;
  return [
    if (before.amountMinor != after.amountMinor ||
        before.currency != after.currency)
      (
        'المبلغ',
        _change(
          formatMoneyAmount(before.amount, before.currency),
          formatMoneyAmount(after.amount, after.currency),
        ),
      ),
    if (before.category != after.category)
      ('النوع', _change(before.categoryLabel, after.categoryLabel)),
    if (before.date != after.date)
      ('التاريخ', _change(_day(before), _day(after))),
    if (before.paymentMethod != after.paymentMethod)
      (
        after.isExpense ? 'طريقة الدفع' : 'طريقة القبض',
        _change(_methodName(before), _methodName(after)),
      ),
    if (before.payee != after.payee)
      (
        after.isExpense ? 'المستفيد' : 'من',
        _change(text(before.payee), text(after.payee)),
      ),
    if (before.note != after.note)
      ('ملاحظة', _change(text(before.note), text(after.note))),
    if (photo(before) != photo(after) || otherPhoto)
      (
        'الصورة',
        _change(
          photo(before) ? 'صورة مرفقة' : '—',
          !photo(after)
              ? '—'
              : otherPhoto
              ? 'صورة جديدة'
              : 'صورة مرفقة',
        ),
      ),
  ];
}

enum _EntryAction { remove, retry, cancel, edit, replacement }

/// The details of one entry. Photo steps are taken here, so their outcome is
/// seen; the rest is handed back to the page.
class _EntryDetails extends StatefulWidget {
  const _EntryDetails({
    required this.repository,
    required this.receipts,
    required this.owner,
    required this.role,
    required this.entry,
    required this.say,
  });

  final StoreCashRepository repository;
  final CashReceiptRepository receipts;
  final String owner, role;
  final StoreCashEntry entry;
  final void Function(String text, {bool error}) say;

  @override
  State<_EntryDetails> createState() => _EntryDetailsState();
}

class _EntryDetailsState extends State<_EntryDetails> {
  late StoreCashEntry _entry = widget.entry;

  /// What this entry corrects, and what corrects it.
  StoreCashEntry? _original, _replacement;

  /// The photo being shown, and what it was loaded for.
  Future<File?>? _photo;
  String? _photoKey;

  bool _busy = false;
  int _reads = 0, _picks = 0;

  bool get _keeper => StoreCashRepository.keepers.contains(widget.role);

  @override
  void initState() {
    super.initState();
    StoreCashRepository.changes.addListener(_read);
    _loadPhoto();
    _read();
  }

  @override
  void dispose() {
    StoreCashRepository.changes.removeListener(_read);
    super.dispose();
  }

  Future<void> _read() async {
    final asked = ++_reads;
    try {
      final repository = widget.repository;
      final id = widget.entry.requestId;
      final entry = await repository.find(widget.owner, id);
      if (!mounted || asked != _reads) return;
      if (entry == null) {
        if (ModalRoute.of(context)?.isCurrent ?? false) Navigator.pop(context);
        return;
      }
      final original = entry.replacesRequestId == null
          ? null
          : await repository.originalOf(widget.owner, id);
      final replacement = entry.amended || entry.amendPending
          ? await repository.replacementOf(widget.owner, id)
          : null;
      if (!mounted || asked != _reads) return;
      // A cashier sees only their own entries.
      StoreCashEntry? seen(StoreCashEntry? other) =>
          _keeper || other?.createdBy == widget.owner ? other : null;
      setState(() {
        _entry = entry;
        _original = seen(original);
        _replacement = seen(replacement);
        _loadPhoto();
      });
    } catch (e) {
      debugPrint('[StoreCash] details not read: ${e.runtimeType}');
    }
  }

  bool get _hasPhoto => _hasPhotoOf(_entry);
  bool get _photoMissing => _photoMissingOf(_entry);

  /// Asks for the photo again only when what it depends on has changed.
  void _loadPhoto() {
    final e = _entry;
    final key = !_hasPhoto
        ? null
        : '${e.receiptState.name}|${e.receiptFileId}|'
              '${e.receiptFileId == null ? e.receiptPath : ''}';
    if (key == _photoKey) return;
    _photoKey = key;
    // Its failure is shown by the FutureBuilder, which may come to it later.
    _photo = key == null ? null : (widget.receipts.load(e)..ignore());
  }

  Future<void> _photoStep(Future<void> Function() step) async {
    if (_busy) return;
    setState(() => _busy = true);
    String? failure;
    try {
      await step();
      unawaited(widget.repository.flush(widget.owner));
    } on StateError catch (e) {
      failure = e.message == 'not_allowed'
          ? 'دورك في المتجر لا يسمح بإضافة صورة لهذه العملية.'
          : _notSaved;
    } on FileSystemException {
      failure = 'تعذر حفظ المرفق على الجهاز. اختر الصورة مرة أخرى.';
    } catch (_) {
      failure = _notSaved;
    }
    // Before looking at this sheet: it may be closed, and the page is not.
    if (failure != null) widget.say(failure, error: true);
    if (!mounted) return;
    setState(() {
      _busy = false;
      // A fresh picker: the one used still shows the photo not taken.
      if (failure != null) _picks++;
    });
    await _read();
  }

  static const _notSaved = 'تعذر الحفظ على الجهاز. أعد المحاولة.';

  Widget _line(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 11),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 96,
          child: Text(
            label,
            style: AppTypography.bodySmall(color: AppColors.textSecondary),
          ),
        ),
        const SizedBox(width: AppSpace.sm),
        Expanded(
          child: Text(
            value,
            style: AppTypography.bodyMedium(color: AppColors.textPrimary),
          ),
        ),
      ],
    ),
  );

  /// [lines] in one card, with a rule between each two.
  Widget _card(List<Widget> lines) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
    decoration: BoxDecoration(
      color: AppColors.white,
      borderRadius: AppDecorations.roundedMedium,
      border: Border.all(color: AppColors.borderLight),
    ),
    child: Column(
      children: [
        for (final (i, line) in lines.indexed) ...[
          if (i > 0) const Divider(height: 1, color: AppColors.borderSubtle),
          line,
        ],
      ],
    ),
  );

  /// The amount, and what became of the entry.
  Widget _amount() {
    final e = _entry;
    final off = !e.counts;
    // A refused entry may still be sent: muted, not struck out.
    final gone = e.voided || e.amended;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
      decoration: BoxDecoration(
        color: off ? AppColors.borderSubtle : AppColors.primaryContainer,
        borderRadius: AppDecorations.roundedMedium,
      ),
      child: Column(
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              cashEntryAmount(e),
              style: AppTypography.financialAmount(
                fontSize: AppTypeSize.display,
                color: off
                    ? AppColors.textMuted
                    : e.isExpense
                    ? AppColors.textPrimary
                    : AppColors.paymentGreen,
              ).copyWith(decoration: gone ? TextDecoration.lineThrough : null),
            ),
          ),
          if (_status(e) case (final label, final color)) ...[
            const SizedBox(height: AppSpace.sm),
            StatusPill(label, color: color),
          ],
        ],
      ),
    );
  }

  Widget _thumbnail() => FutureBuilder<File?>(
    future: _photo,
    builder: (context, snapshot) {
      if (snapshot.connectionState != ConnectionState.done) {
        return const Center(
          child: Padding(
            padding: EdgeInsets.all(8),
            child: SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
        );
      }
      if (snapshot.hasError) {
        return Row(
          children: [
            Expanded(
              child: Text(
                'تعذر تحميل الصورة. اتصل بالإنترنت ثم أعد المحاولة.',
                style: AppTypography.bodySmall(color: AppColors.textSecondary),
              ),
            ),
            TextButton(
              onPressed: () => setState(() {
                _photoKey = null;
                _loadPhoto();
              }),
              child: const Text('إعادة التحميل'),
            ),
          ],
        );
      }
      final file = snapshot.data;
      if (file == null) return const SizedBox.shrink();
      return GestureDetector(
        onTap: () => PhotoViewer.open(context, file),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
          child: Image.file(
            file,
            key: const Key('cash-receipt-photo'),
            height: 180,
            width: double.infinity,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => const SizedBox(
              height: 180,
              child: Icon(Icons.broken_image_outlined),
            ),
          ),
        ),
      );
    },
  );

  /// The photo of the receipt, with what may be done about it here.
  List<Widget> _receipt() {
    final e = _entry;
    final live = !e.voided && !e.amended && !e.amendPending;
    // What attachReceipt takes: a sent entry with no file on the server and
    // nothing waiting here. A photo promised and lost with its device can be
    // given again; of two devices, the second is refused with a reason.
    final mayAdd =
        e.status == CashEntryStatus.synced &&
        live &&
        !e.voidPending &&
        e.receiptFileId == null &&
        e.receiptState == ReceiptState.none &&
        (_keeper || e.createdBy == widget.owner);
    if (!_hasPhoto && !mayAdd) return const [];
    final refused = e.receiptState == ReceiptState.refused;
    // On a correction not sent yet, the server's answer puts the original's
    // photo back over a retry, so it waits till then.
    final retriable =
        e.status == CashEntryStatus.synced || e.replacesRequestId == null;
    return [
      const SizedBox(height: AppSpace.sm),
      if (_hasPhoto) ...[
        const SheetSectionLabel('صورة الفاتورة'),
        if (_photoMissing)
          Text(
            'صورة الفاتورة لم تصل بعد.',
            style: AppTypography.bodySmall(color: AppColors.textSecondary),
          )
        else
          _thumbnail(),
        if (e.receiptState == ReceiptState.pending)
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: StatusPill('بانتظار الرفع', color: AppColors.warning),
            ),
          ),
        if (refused) ...[
          const SizedBox(height: AppSpace.sm),
          FormNote(
            icon: Icons.error_outline_rounded,
            color: AppColors.error,
            text: e.receiptError ?? 'لم يقبل الخادم الصورة.',
          ),
          if (live && e.receiptFileId == null && !retriable)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                'يمكن إعادة رفع الصورة بعد إرسال التعديل.',
                style: AppTypography.bodySmall(color: AppColors.textSecondary),
              ),
            ),
          if (live)
            Wrap(
              spacing: AppSpace.sm,
              children: [
                // With a file on the server, this photo has nowhere to go.
                if (e.receiptFileId == null && retriable)
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () => _photoStep(
                            () => widget.repository.retryReceipt(
                              widget.owner,
                              e.requestId,
                            ),
                          ),
                    child: const Text('إعادة المحاولة'),
                  ),
                TextButton(
                  onPressed: _busy
                      ? null
                      : () => _photoStep(
                          () => widget.repository.dropReceipt(
                            widget.owner,
                            e.requestId,
                          ),
                        ),
                  child: const Text('إزالة الصورة'),
                ),
              ],
            ),
        ],
      ],
      if (mayAdd)
        AbsorbPointer(
          absorbing: _busy,
          child: AttachmentPickerWidget(
            key: ValueKey(_picks),
            label: 'إضافة صورة الفاتورة',
            onFileSelected: (file) {
              if (file == null || !mounted) return;
              _photoStep(
                () => widget.repository.attachReceipt(
                  widget.owner,
                  e.requestId,
                  file.path,
                  role: widget.role,
                ),
              );
            },
          ),
        ),
    ];
  }

  /// Side by side, the labels of two or three buttons break on a narrow
  /// screen: the main one gets a row of its own, the others share the next.
  List<Widget> _rows(List<Widget> actions) => actions.length < 2
      ? actions
      : [
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              actions.first,
              const SizedBox(height: AppSpace.sm),
              Row(
                children: [
                  for (var i = 1; i < actions.length; i++) ...[
                    if (i > 1) const SizedBox(width: 10),
                    Expanded(child: actions[i]),
                  ],
                ],
              ),
            ],
          ),
        ];

  @override
  Widget build(BuildContext context) {
    final e = _entry;
    final refusal = e.error ?? e.voidError;
    final mine = e.createdBy == widget.owner;
    void done(_EntryAction action) => Navigator.pop(context, action);
    final live = !e.voided && !e.voidPending && !e.amended && !e.amendPending;
    // What amend takes. A cashier corrects only what never reached the server.
    final editable =
        live &&
        (_keeper
            ? e.status == CashEntryStatus.synced || e.removable
            : e.removable && mine && e.replacesRequestId == null);
    final cancellable = _keeper && live && !e.removable;
    final recorder = (e.createdByName ?? '').trim();
    final original = _original;
    final corrections = [
      if (e.replacesRequestId != null) ...[
        if (original != null)
          for (final (label, change) in _changes(original, e))
            _line(label, change),
        if ((e.amendReason ?? '').isNotEmpty)
          _line('سبب التعديل', e.amendReason!),
      ],
    ];
    final danger = OutlinedButton.styleFrom(
      foregroundColor: AppColors.error,
      side: const BorderSide(color: AppColors.error),
    );
    final actions = <Widget>[
      if (e.status == CashEntryStatus.refused)
        FilledButton(
          onPressed: () => done(_EntryAction.retry),
          child: const Text('إعادة الإرسال'),
        ),
      if (editable)
        e.status == CashEntryStatus.refused
            ? OutlinedButton(
                onPressed: () => done(_EntryAction.edit),
                child: const Text('تعديل'),
              )
            : FilledButton(
                onPressed: () => done(_EntryAction.edit),
                child: const Text('تعديل'),
              ),
      // Outlined even when it comes first: it is not the step to offer.
      if (cancellable)
        OutlinedButton(
          style: danger,
          onPressed: () => done(_EntryAction.cancel),
          // It may share its row on a narrow screen: smaller, never broken.
          child: const FittedBox(
            fit: BoxFit.scaleDown,
            child: Text('إلغاء العملية'),
          ),
        ),
      if (e.removable)
        OutlinedButton(
          style: danger,
          onPressed: () => done(_EntryAction.remove),
          child: const Text('حذف'),
        ),
      if (e.status != CashEntryStatus.refused)
        OutlinedButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('إغلاق'),
        ),
    ];
    return FormSheet(
      title: e.categoryLabel,
      subtitle: e.isExpense ? 'مصروف' : 'دخل نقدي',
      icon: cashCategory(e.kind, e.category).$3,
      actions: _rows(actions),
      children: [
        _amount(),
        const SizedBox(height: AppSpace.md),
        if (refusal != null) ...[
          FormNote(
            icon: Icons.error_outline_rounded,
            color: AppColors.error,
            text: refusal,
          ),
          const SizedBox(height: AppSpace.md),
        ],
        _card([
          _line('التاريخ', _day(e)),
          _line(e.isExpense ? 'طريقة الدفع' : 'طريقة القبض', _methodName(e)),
          if (e.payee.isNotEmpty)
            _line(e.isExpense ? 'المستفيد' : 'من', e.payee),
          if (e.note.isNotEmpty) _line('ملاحظة', e.note),
          if (_keeper || mine)
            _line(
              'سجّلها',
              mine
                  ? 'أنت'
                  : recorder.isEmpty
                  ? 'أحد أفراد فريق المتجر'
                  : recorder,
            ),
          if ((e.voided || e.voidPending) &&
              !e.amended &&
              (e.voidReason ?? '').isNotEmpty)
            _line('سبب الإلغاء', e.voidReason!),
        ]),
        if ((e.amended || e.amendPending) && _replacement != null)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              onPressed: () => done(_EntryAction.replacement),
              icon: const Icon(Icons.swap_horiz_rounded),
              label: const Text('عرض البديل'),
            ),
          ),
        if (e.replacesRequestId != null) ...[
          const SizedBox(height: AppSpace.sm),
          SheetSectionLabel(
            e.status != CashEntryStatus.refused
                ? 'بديل عن عملية معدَّلة'
                // Cancelled or corrected elsewhere, it no longer stands.
                : original != null && (original.voided || original.voidPending)
                ? 'تعديل لم يُقبل.'
                : 'تعديل لم يُقبل؛ العملية الأصلية ما زالت سارية.',
          ),
          if (corrections.isNotEmpty) _card(corrections),
        ],
        ..._receipt(),
        if (!_keeper && !e.removable && !e.voided)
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
