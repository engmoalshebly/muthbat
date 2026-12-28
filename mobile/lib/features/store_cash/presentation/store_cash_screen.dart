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
import '../../../core/finance/money.dart';
import '../../../core/security/cloud_session.dart';
import '../../../core/services/cloud_error_text.dart';
import '../../../shared/widgets/account_components.dart';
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
  late DateTime _month;
  late String _currency = widget.currencies.first;
  CashEntryKind? _kind;
  late final _receipts = widget.receipts ?? CashReceiptRepository();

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
    if (saved != null) {
      setState(() {
        _month = DateTime(saved.date.year, saved.date.month);
        _currency = saved.currency;
        if (_kind != null) _kind = saved.kind;
      });
    }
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

  bool get _hasPhoto =>
      _entry.receiptState != ReceiptState.none ||
      _entry.receiptFileId != null ||
      _entry.receiptPath != null ||
      (_entry.hasReceipt && !_entry.voided);

  /// The server was promised a photo, and neither it nor this device has one.
  bool get _photoMissing =>
      _entry.hasReceipt &&
      _entry.receiptState == ReceiptState.none &&
      _entry.receiptFileId == null &&
      _entry.receiptPath == null;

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
    final color = e.isExpense ? AppColors.debtRed : AppColors.paymentGreen;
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
    final actions = <Widget>[
      if (e.status == CashEntryStatus.refused)
        FilledButton(
          onPressed: () => done(_EntryAction.retry),
          child: const Text('إعادة الإرسال'),
        ),
      if (cancellable)
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: AppColors.error),
          onPressed: () => done(_EntryAction.cancel),
          child: const Text('إلغاء العملية'),
        ),
      if (editable)
        OutlinedButton(
          onPressed: () => done(_EntryAction.edit),
          child: const Text('تعديل'),
        ),
      if (e.removable)
        OutlinedButton(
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
      accent: color,
      actions: _rows(actions),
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
        _line('التاريخ', _day(e)),
        _line(e.isExpense ? 'طريقة الدفع' : 'طريقة القبض', _methodName(e)),
        if (e.payee.isNotEmpty) _line(e.isExpense ? 'المستفيد' : 'من', e.payee),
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
        if (_status(e) case (final label, _)) _line('الحالة', label),
        if ((e.voided || e.voidPending) &&
            !e.amended &&
            (e.voidReason ?? '').isNotEmpty)
          _line('سبب الإلغاء', e.voidReason!),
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
          if (original != null)
            for (final (label, change) in _changes(original, e))
              _line(label, change),
          if ((e.amendReason ?? '').isNotEmpty)
            _line('سبب التعديل', e.amendReason!),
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
