import 'dart:async';
import '../../../../core/formatting/entry_description.dart';
import 'package:muthbat/app/theme/app_decorations.dart';
import 'package:muthbat/shared/widgets/empty_state.dart';
import 'package:muthbat/core/formatting/date_display.dart';
import 'package:muthbat/core/finance/currency_info.dart';
import 'package:muthbat/app/theme/app_scale.dart';
import '../../../../app/theme/app_colors.dart';
import '../../../../app/theme/app_icons.dart';
import '../../../../app/router/app_routes.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../auth/presentation/controllers/auth_controller.dart';
import '../../../../shared/widgets/account_components.dart';
import '../../../../shared/widgets/home_components.dart';
import 'package:share_plus/share_plus.dart';
import '../../../../core/security/cloud_session.dart';
import '../../../../core/services/cloud_error_text.dart';
import '../../data/customer_ledger_math.dart';
import '../../data/customer_ledger_pdf.dart';
import '../widgets/customer_entry_row.dart';
import '../../../../shared/widgets/top_notice.dart';
import '../../../../shared/widgets/offline_note.dart';
import '../../data/customer_repository.dart';
import '../../data/customer_cache.dart';
import '../../data/customer_local_store.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../../core/config/supabase_config.dart';
import '../../../merchant/data/models/ledger_entry_item_model.dart';
import '../../../payment_notices/my_payment_notices.dart';
import '../../../profiles/presentation/store_profile_screen.dart';
import '../../../shop_requests/presentation/shop_requests_screen.dart';
import 'customer_entry_details_screen.dart';
import '../../data/models/customer_summary_model.dart';

class CustomerAccountLedgerScreen extends ConsumerStatefulWidget {
  final CustomerBusinessSummary summary;
  final CustomerRepository? repository;
  final String? focusEntryId;
  const CustomerAccountLedgerScreen({
    super.key,
    required this.summary,
    this.repository,
    this.focusEntryId,
  });
  @override
  ConsumerState<CustomerAccountLedgerScreen> createState() =>
      _CustomerAccountLedgerScreenState();
}

class _CustomerAccountLedgerScreenState
    extends ConsumerState<CustomerAccountLedgerScreen> {
  late final _repository = widget.repository ?? CustomerRepository();
  final _cache = CustomerCache();
  final _rows = <Map<String, dynamic>>[];
  late final String? _owner = _repository.userId;
  bool _busy = false, _more = true, _cached = false;
  String? _error, _updated;
  int _offset = 0;
  bool _exporting = false;
  String _filter = 'all';
  String _query = '';
  late CustomerBusinessSummary _displaySummary = widget.summary;
  bool _refreshing = false, _offline = false;
  final _scroll = ScrollController();
  final _focusKey = GlobalKey();
  bool _focusShown = false;

  Future<void> _exportPdf() async {
    if (_exporting || _busy || !_current) return;
    setState(() => _exporting = true);
    try {
      final snapshot =
          await _repository.local.ledger(
            _owner!,
            widget.summary.businessCustomerId,
            widget.summary.currencyCode,
          ) ??
          await _repository.fetchCompleteLedger(
            businessCustomerId: widget.summary.businessCustomerId,
            currency: widget.summary.currencyCode,
          );
      if (!_current) return;
      final summary = snapshot.summaries.single;
      final itemsByEntryId = <String, List<LedgerEntryItemModel>>{};
      if (SupabaseConfig.cloudReady &&
          Supabase.instance.client.auth.currentUser != null) {
        try {
          final ids = [
            for (final e in snapshot.entries)
              if (e['entry_type'] == 'debt' && e['id'] != null)
                e['id'].toString(),
          ];
          if (ids.isNotEmpty) {
            final rows = await Supabase.instance.client
                .from('ledger_entry_items')
                .select(
                  'entry_id, line_no, item_name, unit, quantity, unit_price, line_total',
                )
                .inFilter('entry_id', ids)
                .order('line_no')
                .timeout(const Duration(seconds: 8));
            for (final row in rows) {
              final eid = row['entry_id'].toString();
              itemsByEntryId
                  .putIfAbsent(eid, () => [])
                  .add(LedgerEntryItemModel.fromMap(row));
            }
          }
        } catch (_) {
          // Offline export proceeds smoothly without blocking on items lookup.
        }
      }
      final bytes = await customerLedgerPdf(
        summary: summary,
        entries: snapshot.entries,
        updatedAt: snapshot.updatedAt,
        isComplete: true,
        itemsByEntryId: itemsByEntryId,
      );
      if (!mounted || !_current) return;
      final box = context.findRenderObject() as RenderBox?;
      await SharePlus.instance.share(
        ShareParams(
          files: [
            XFile.fromData(
              bytes,
              mimeType: 'application/pdf',
              name: 'customer-statement.pdf',
            ),
          ],
          fileNameOverrides: ['customer-statement.pdf'],
          sharePositionOrigin: box == null
              ? null
              : box.localToGlobal(Offset.zero) & box.size,
        ),
      );
    } catch (e) {
      if (mounted) {
        TopNotice.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'تعذر تحميل الكشف الكامل. تحقق من الاتصال وأعد التصدير.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  String get _key =>
      'ledger:${widget.summary.businessCustomerId}:${widget.summary.currencyCode}';
  bool get _current =>
      mounted && _owner != null && _owner == _repository.userId;

  @override
  void initState() {
    super.initState();
    CustomerLocalStore.ledgerChanges.addListener(_restoreSyncedLedger);
    _load(reset: true);
  }

  @override
  void dispose() {
    CustomerLocalStore.ledgerChanges.removeListener(_restoreSyncedLedger);
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _restoreSyncedLedger() async {
    if (!_current || _busy) return;
    try {
      final saved = await _repository.local.ledger(
        _owner!,
        widget.summary.businessCustomerId,
        widget.summary.currencyCode,
      );
      if (!_current || _busy || saved == null) return;
      if (_updated != null &&
          DateTime.parse(saved.updatedAt).isBefore(DateTime.parse(_updated!))) {
        return;
      }
      setState(() {
        _rows
          ..clear()
          ..addAll(saved.entries);
        _displaySummary = saved.summaries.single;
        _updated = saved.updatedAt;
        _more = false;
        _cached = true;
      });
    } catch (_) {
      /* Keep the visible, complete projection. */
    }
  }

  int _refreshes = 0;

  Future<void> _load({bool reset = false}) async {
    if (_busy || !_current) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    // A complete downloaded ledger supports all history/search/export offline.
    try {
      final local = await _repository.local.ledger(
        _owner!,
        widget.summary.businessCustomerId,
        widget.summary.currencyCode,
      );
      if (!_current) return;
      if (local != null) {
        setState(() {
          _rows
            ..clear()
            ..addAll(local.entries);
          _updated = local.updatedAt;
          _displaySummary = local.summaries.single;
          _cached = true;
          _more = false;
          _busy = false;
        });
        if (reset) _refreshCompleteLedger();
        return;
      }
    } catch (_) {
      /* Retain legacy cache for the first upgrade. */
    }
    if (reset && _rows.isEmpty) {
      try {
        final saved = await _cache.read(_owner!, _key);
        if (!_current) return;
        if (saved != null) {
          setState(() {
            _rows.addAll(
              List<Map<String, dynamic>>.from(saved['rows'] as List),
            );
            _updated = saved['updated_at'] as String?;
            _cached = true;
          });
        }
      } catch (_) {
        /* Cache failure does not prevent fetching. */
      }
    }
    try {
      final page = await _repository.fetchLedgerPage(
        businessCustomerId: widget.summary.businessCustomerId,
        currency: widget.summary.currencyCode,
        offset: reset ? 0 : _offset,
      );
      if (!_current) return;
      setState(() {
        if (reset) {
          _rows.clear();
          _offset = 0;
        }
        final existing = _rows.map((e) => e['id']).toSet();
        _rows.addAll(page.where((e) => existing.add(e['id'])));
        _offset += page.length;
        _more = page.length == 50;
        _cached = false;
        _updated = DateTime.now().toUtc().toIso8601String();
      });
      try {
        await _cache.write(_owner!, _key, {
          'rows': _rows,
          'updated_at': _updated,
        });
      } catch (_) {}
    } catch (e) {
      final signIn = await needsSignIn(e);
      if (_current) {
        setState(() {
          _offline = isWaitingForConnection(e);
          // An account without entries is complete as it is.
          _error = !_offline
              ? _repository.friendlyError(e)
              : signIn
              ? OfflineNote.signIn
              : _rows.isNotEmpty
              ? 'نعرض آخر حركات محفوظة. يكتمل الكشف تلقائيًا عند الاتصال.'
              : widget.summary.entryCount == 0
              ? null
              : 'لم يُنزّل هذا الكشف على جهازك بعد. يُنزّل تلقائيًا عند توفر الإنترنت.';
          _cached = _rows.isNotEmpty;
        });
      }
    } finally {
      if (_current) setState(() => _busy = false);
    }
  }

  Future<void> _refreshCompleteLedger() async {
    if (_refreshing) return;
    _refreshing = true;
    try {
      final snapshot = await _repository.fetchCompleteLedger(
        businessCustomerId: widget.summary.businessCustomerId,
        currency: widget.summary.currencyCode,
      );
      if (!_current) return;
      await _repository.local.saveLedger(
        _owner!,
        snapshot,
        relationship: widget.summary.businessCustomerId,
        currency: widget.summary.currencyCode,
      );
      if (!_current) return;
      setState(() {
        _rows
          ..clear()
          ..addAll(snapshot.entries);
        _updated = snapshot.updatedAt;
        _displaySummary = snapshot.summaries.single;
        _cached = false;
        _more = false;
      });
    } catch (_) {
      /* The last complete ledger remains available offline. */
    } finally {
      _refreshing = false;
    }
  }

  void _openRow(Map<String, dynamic> row) => Navigator.push(
    context,
    AppRoutes.accountPage(
      builder: (_) => CustomerEntryDetailsScreen(
        ownerId: _owner,
        businessName: widget.summary.businessName,
        entry: Map<String, dynamic>.from(row),
      ),
    ),
  );

  Future<void> _reportPayment() => MyPaymentNotices.report(
    context,
    businessCustomerId: widget.summary.businessCustomerId,
    businessName: widget.summary.businessName,
    currencyCode: widget.summary.currencyCode,
    balance: _displaySummary.currentBalance,
    actions: _repository,
  );

  Widget _hero() {
    final balance = _displaySummary.currentBalance;
    final last = DateTime.tryParse(_displaySummary.lastEntryAt ?? '');
    return BalanceHeroCarousel(
      title: 'رصيد حسابك',
      icon: AppIcons.store,
      inset: false,
      pages: [
        BalanceHeroPage(
          currencyCode: widget.summary.currencyCode,
          label: balance > 0
              ? 'المستحق عليك'
              : balance < 0
              ? 'رصيدك لدى المتجر'
              : 'الحساب خالص',
          amount: balance.abs(),
          stats: [
            ('الحركات', '${_displaySummary.entryCount}'),
            ('آخر حركة', last == null ? '—' : formatDayHeading(last)),
          ],
          action: ('أبلغ عن سداد', AppIcons.payment, _reportPayment),
        ),
      ],
    );
  }

  Widget _row(
    Map<String, dynamic> row, {
    required bool last,
    double? balanceAfter,
  }) {
    final when = DateTime.tryParse('${row['occurred_at'] ?? ''}');
    final focused = row['id'] == widget.focusEntryId;
    return CustomerEntryRow(
      key: focused ? _focusKey : null,
      row: row,
      subtitle: [
        customerEntryTypes[row['entry_type']] ?? 'حركة',
        if (when != null) formatTimeOfDay(when),
      ].join(' • '),
      balanceAfter: balanceAfter,
      focused: focused,
      last: last,
      onTap: () => _openRow(row),
    );
  }

  /// What the day's listed entries add to the account, with its sign.
  String _dayTotal(List<Map<String, dynamic>> rows, String currency) {
    final total = rows.fold<double>(0, (sum, row) => sum + signedAmount(row));
    final sign = total > 0
        ? '+'
        : total < 0
        ? '-'
        : '';
    return '\u2066$sign${formatAmountNumber(total.abs(), currency)}\u2069 '
        '${CurrencyCatalog.forCode(currency).symbol}';
  }

  /// Totals of the whole statement; hidden until all of it is on the device.
  Widget _totals() {
    final totals = _more
        ? null
        : ledgerTotals(_rows, _displaySummary.currentBalance);
    if (totals == null || _rows.isEmpty) return const SizedBox.shrink();
    final currency = widget.summary.currencyCode;
    Widget cell(String label, String value, Color color) => Expanded(
      child: Column(
        children: [
          Text(
            label,
            style: const TextStyle(
              fontSize: AppTypeSize.caption,
              color: AppColors.textSecondary,
            ),
          ),
          const SizedBox(height: 2),
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              value,
              style: TextStyle(
                fontSize: AppTypeSize.label,
                fontWeight: FontWeight.w700,
                color: color,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
    const divider = SizedBox(
      height: 28,
      child: VerticalDivider(width: 1, color: AppColors.borderLight),
    );
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.white,
        borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
        border: Border.all(color: AppColors.borderLight),
      ),
      child: Row(
        children: [
          cell(
            'إجمالي عليك',
            formatAmountNumber(totals.debits, currency),
            AppColors.debtRed,
          ),
          divider,
          cell(
            'إجمالي لك',
            formatAmountNumber(totals.credits, currency),
            AppColors.paymentGreen,
          ),
        ],
      ),
    );
  }

  /// Brings the entry the page was opened for into view, once. Entries far
  /// down are not laid out yet, so the list is moved towards it first.
  Future<void> _showFocused() async {
    final id = widget.focusEntryId;
    if (id == null || _focusShown) return;
    final index = _rows.indexWhere((row) => row['id'] == id);
    if (index < 0) return;
    _focusShown = true;
    const rowHeight = 64.0;
    for (var attempt = 0; attempt < 12; attempt++) {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
      final target = _focusKey.currentContext;
      if (target != null && target.mounted) {
        // Already in view: the page stays where the person expects it.
        final box = target.findRenderObject();
        if (box is RenderBox && _scroll.hasClients) {
          final top = box.localToGlobal(Offset.zero).dy;
          final screen = MediaQuery.sizeOf(target).height;
          if (_scroll.position.pixels == 0 &&
              top >= 0 &&
              top + box.size.height <= screen) {
            return;
          }
        }
        await Scrollable.ensureVisible(
          target,
          alignment: .3,
          duration: const Duration(milliseconds: 250),
        );
        return;
      }
      if (!_scroll.hasClients) continue;
      final position = _scroll.position;
      final step = position.viewportDimension * .8;
      final guess = attempt == 0
          ? 500 + index * rowHeight
          : position.pixels + step;
      if (attempt > 0 && position.pixels >= position.maxScrollExtent) return;
      _scroll.jumpTo(guess.clamp(0, position.maxScrollExtent).toDouble());
    }
  }

  /// Movements grouped under one heading per day, each day in one card.
  List<Widget> _groupedRows(List<Map<String, dynamic>> rows) {
    final balances = balancesAfter(_rows, _displaySummary.currentBalance);
    final currency = widget.summary.currencyCode;
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final row in rows) {
      final when = DateTime.tryParse('${row['occurred_at'] ?? ''}');
      groups
          .putIfAbsent(when == null ? '—' : formatDayHeading(when), () => [])
          .add(row);
    }
    return [
      for (final group in groups.entries) ...[
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 12, 4, 6),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  group.key,
                  style: const TextStyle(
                    fontSize: AppTypeSize.caption,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
              Text(
                _dayTotal(group.value, currency),
                style: const TextStyle(
                  fontSize: AppTypeSize.caption,
                  color: AppColors.textMuted,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
        Container(
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: AppColors.white,
            borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
            border: Border.all(color: AppColors.borderLight),
          ),
          child: Column(
            children: [
              for (var i = 0; i < group.value.length; i++)
                _row(
                  group.value[i],
                  last: i == group.value.length - 1,
                  balanceAfter: balances['${group.value[i]['id']}'],
                ),
            ],
          ),
        ),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    if (widget.repository == null) {
      ref.watch(authControllerProvider.select((auth) => auth.userId));
    }
    if (!_current) {
      return const Scaffold(
        body: Center(child: Text('تغير الحساب. افتح السجل من حسابك الحالي.')),
      );
    }
    if (!_focusShown && _rows.isNotEmpty) unawaited(_showFocused());
    final visible = _rows
        .where(
          (row) =>
              (_filter == 'all' || row['entry_type'] == _filter) &&
              readableEntryDescription(
                row['description'],
              ).toLowerCase().contains(_query),
        )
        .toList();
    return Scaffold(
      backgroundColor: AppColors.backgroundLight,
      appBar: AppBar(
        backgroundColor: AppColors.backgroundLight,
        elevation: 0,
        toolbarHeight: 62,
        titleSpacing: 0,
        title: Tooltip(
          message: 'بروفايل المتجر',
          child: InkWell(
            onTap: () => Navigator.of(context).push(
              AppRoutes.accountPage(
                builder: (_) => StoreProfileScreen(summary: widget.summary),
              ),
            ),
            borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.summary.businessName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: AppTypeSize.body,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'كشف الحساب • ${CurrencyCatalog.forCode(widget.summary.currencyCode).name}',
                    style: const TextStyle(
                      fontSize: AppTypeSize.caption,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        actions: [
          IconButton(
            style: pageActionStyle,
            tooltip: 'مراسلة المتجر',
            onPressed: () => ShopRequestsScreen.openCustomer(
              context,
              targets: [
                ShopRequestTarget(
                  businessCustomerId: widget.summary.businessCustomerId,
                  name: widget.summary.businessName,
                ),
              ],
              businessCustomerId: widget.summary.businessCustomerId,
            ),
            icon: const Icon(Icons.forum_outlined),
          ),
          const SizedBox(width: 8),
          IconButton(
            style: pageActionStyle,
            tooltip: _exporting ? 'جارٍ تجهيز الكشف' : 'تصدير الكشف PDF',
            onPressed: _busy || _exporting ? null : _exportPdf,
            icon: _exporting
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.file_download_outlined),
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () {
          setState(() => _refreshes++);
          return _load(reset: true);
        },
        child: ListView(
          controller: _scroll,
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
          children: [
            _hero(),
            _totals(),
            MyPaymentNotices(
              businessCustomerId: widget.summary.businessCustomerId,
              balance: _displaySummary.currentBalance,
              actions: _repository,
              round: _refreshes,
            ),
            const SizedBox(height: 16),
            HomeSectionTitle(
              'حركات الحساب',
              inset: false,
              action: _updated == null
                  ? null
                  : Text(
                      _cached
                          ? 'محفوظ • ${formatTimeOfDay(DateTime.parse(_updated!))}'
                          : 'محدّث • ${formatTimeOfDay(DateTime.parse(_updated!))}',
                      style: const TextStyle(
                        fontSize: AppTypeSize.caption,
                        color: AppColors.textMuted,
                      ),
                    ),
            ),
            const SizedBox(height: 10),
            TextField(
              style: const TextStyle(fontSize: AppTypeSize.detail),
              decoration: InputDecoration(
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                hintText: 'ابحث في وصف الحركات',
                prefixIcon: const Icon(Icons.search_rounded, size: 20),
                filled: true,
                fillColor: AppColors.white,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(
                    AppDecorations.radiusControl,
                  ),
                  borderSide: const BorderSide(color: AppColors.borderLight),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(
                    AppDecorations.radiusControl,
                  ),
                  borderSide: const BorderSide(color: AppColors.borderLight),
                ),
              ),
              onChanged: (value) =>
                  setState(() => _query = value.trim().toLowerCase()),
            ),
            const SizedBox(height: 8),
            SegmentedPills<String>(
              options: const [
                ('all', 'الكل'),
                ('debt', 'الديون'),
                ('payment', 'الدفعات'),
                ('discount', 'الخصومات'),
              ],
              selected: _filter,
              onSelected: (value) => setState(() => _filter = value),
            ),
            if (_error != null)
              Container(
                margin: const EdgeInsets.only(top: 10),
                padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
                decoration: BoxDecoration(
                  color: (_offline ? AppColors.primary : AppColors.error)
                      .withValues(alpha: .06),
                  borderRadius: BorderRadius.circular(
                    AppDecorations.radiusControl,
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.cloud_off_rounded,
                      size: 18,
                      color: _offline ? AppColors.primaryDark : AppColors.error,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _error!,
                        style: TextStyle(
                          fontSize: AppTypeSize.caption,
                          color: _offline
                              ? AppColors.textPrimary
                              : AppColors.error,
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: _busy ? null : () => _load(reset: true),
                      child: const Text('إعادة'),
                    ),
                  ],
                ),
              ),
            if (widget.focusEntryId != null && _rows.isNotEmpty)
              Container(
                margin: const EdgeInsets.only(top: 10),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: AppColors.primaryContainer,
                  borderRadius: BorderRadius.circular(
                    AppDecorations.radiusControl,
                  ),
                ),
                child: const Row(
                  children: [
                    Icon(
                      Icons.touch_app_outlined,
                      size: 18,
                      color: AppColors.primaryDark,
                    ),
                    SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'الحركة التي فتحتها مظلّلة أدناه.',
                        style: TextStyle(fontSize: AppTypeSize.caption),
                      ),
                    ),
                  ],
                ),
              ),
            if (!_busy && _rows.isEmpty && _error == null)
              const Padding(
                padding: EdgeInsets.only(top: 12),
                child: EmptyState(
                  icon: Icons.receipt_long_outlined,
                  title: 'لا توجد حركات بهذه العملة.',
                ),
              ),
            if (_rows.isNotEmpty && visible.isEmpty)
              const Padding(
                padding: EdgeInsets.only(top: 12),
                child: EmptyState(
                  icon: Icons.search_off_rounded,
                  title: 'لا توجد حركات مطابقة.',
                ),
              ),
            ..._groupedRows(visible),
            if (_busy)
              const Padding(
                padding: EdgeInsets.all(16),
                child: Center(child: CircularProgressIndicator()),
              ),
            if (!_busy && _more && !_cached && _error == null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: OutlinedButton(
                  onPressed: () => _load(),
                  child: const Text('تحميل حركات أقدم'),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
