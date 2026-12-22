import 'package:muthbat/app/theme/app_decorations.dart';
import 'package:muthbat/app/theme/app_scale.dart';
import '../widgets/customer_sync_notice.dart';
import 'package:muthbat/shared/widgets/top_notice.dart';
import 'dart:io';
import 'dart:async';
import 'dart:convert';
import '../../../../core/sync/sync_engine.dart';
import '../../../../core/database/app_database.dart';

import 'package:flutter/material.dart';
import '../../../../shared/widgets/account_components.dart';
import '../../../../shared/widgets/home_components.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../../core/finance/currency_info.dart';
import '../../../../core/services/statement_sharing_service.dart';
import '../../../../app/theme/app_colors.dart';
import '../../../../app/theme/app_icons.dart';
import '../../../../app/theme/app_typography.dart';
import '../../data/models/business_customer_model.dart';
import '../../data/models/ledger_entry_model.dart';
import '../controllers/merchant_controller.dart';
import '../widgets/create_ledger_entry_sheet.dart';
import '../widgets/discount_entry_sheet.dart';
import '../widgets/generate_statement_sheet.dart';
import '../widgets/reversal_confirm_sheet.dart';
import '../widgets/amend_entry_sheet.dart';
import '../../../../shared/widgets/ledger_entry_items_section.dart';
import '../../../platform_review/platform_review_widgets.dart';
import '../../../shop_requests/presentation/shop_requests_screen.dart';

class CustomerLedgerScreen extends ConsumerStatefulWidget {
  final BusinessCustomerModel customer;

  const CustomerLedgerScreen({super.key, required this.customer});

  @override
  ConsumerState<CustomerLedgerScreen> createState() =>
      _CustomerLedgerScreenState();
}

class _CustomerLedgerScreenState extends ConsumerState<CustomerLedgerScreen> {
  late BusinessCustomerModel _customer;

  /// Every entry of the customer, newest first.
  List<LedgerEntryModel> _allEntries = [];
  bool _tableView = false;
  bool _isLoading = true;
  bool _entriesLoadInFlight = false;
  bool _entriesReloadRequested = false;
  StreamSubscription<SyncProgress>? _syncSubscription;
  String? _selectedCurrencyFilter; // null = all, or 'YER', 'SAR', 'USD'

  String _currencySymbol(String code) => CurrencyCatalog.forCode(code).symbol;

  static const _tableViewPrefKey = 'customer_ledger.table_view';

  List<LedgerEntryModel>? _filtered;
  String? _filteredCode;
  List<LedgerEntryModel>? _filteredSource;

  /// The entries shown, after the currency filter. Cached, because the
  /// list and table builders read it once per row.
  List<LedgerEntryModel> get _entries {
    final code = _selectedCurrencyFilter;
    if (code == null) return _allEntries;
    if (_filtered == null ||
        _filteredCode != code ||
        !identical(_filteredSource, _allEntries)) {
      _filteredCode = code;
      _filteredSource = _allEntries;
      _filtered = _allEntries
          .where((entry) => entry.currencyCode.toUpperCase() == code)
          .toList();
    }
    return _filtered!;
  }

  /// The customer's currencies, the store's base currency first (as on the
  /// home card), then the rest alphabetically.
  List<String> get _availableCurrencies {
    final codes = {
      ..._customer.currencyBalances.keys.map((e) => e.toUpperCase()),
      ..._allEntries.map((e) => e.currencyCode.toUpperCase()),
    }.toList()..sort();
    final base = ref
        .read(merchantControllerProvider)
        .currencyCode
        .toUpperCase();
    if (codes.remove(base)) codes.insert(0, base);
    return codes;
  }

  Future<void> _loadViewMode() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final table = prefs.getBool(_tableViewPrefKey) ?? false;
      if (mounted && table != _tableView) setState(() => _tableView = table);
    } catch (_) {
      // The cards view stays the default.
    }
  }

  Future<void> _setTableView(bool table) async {
    if (table == _tableView) return;
    setState(() => _tableView = table);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_tableViewPrefKey, table);
    } catch (_) {
      // Only the remembered choice is lost.
    }
  }

  @override
  void initState() {
    super.initState();
    _customer = widget.customer;
    _loadViewMode();
    _loadEntries();
    _syncSubscription = SyncEngine.instance.progressStream.listen((progress) {
      if (mounted &&
          (progress.state == SyncState.synced ||
              progress.state == SyncState.error ||
              progress.state == SyncState.idle)) {
        _loadEntries(showLoading: false);
      }
    });
  }

  @override
  void dispose() {
    _syncSubscription?.cancel();
    super.dispose();
  }

  Future<void> _loadEntries({bool showLoading = true}) async {
    if (_entriesLoadInFlight) {
      _entriesReloadRequested = true;
      return;
    }
    _entriesLoadInFlight = true;
    if (showLoading && _allEntries.isEmpty) setState(() => _isLoading = true);
    try {
      final repo = ref.read(merchantRepositoryProvider);

      // تحديث بيانات العميل الحالي
      final resolvedId =
          await AppDatabase.instance.getServerId(_customer.id) ?? _customer.id;
      final updatedCust = await repo.getCustomer(resolvedId);
      // All currencies at once: the filter, the per-currency totals and the
      // running balance are worked out from the same list.
      final list = await repo.getLedgerEntries(resolvedId);
      if (mounted) {
        final nextCustomer = updatedCust ?? _customer;
        if (!showLoading &&
            jsonEncode(nextCustomer.toMap()) == jsonEncode(_customer.toMap()) &&
            jsonEncode(list.map((item) => item.toMap()).toList()) ==
                jsonEncode(_allEntries.map((item) => item.toMap()).toList())) {
          return;
        }
        setState(() {
          _customer = nextCustomer;
          _allEntries = list;
          _isLoading = false;
        });
      }
    } catch (error) {
      debugPrint('[CustomerLedgerScreen] Local ledger refresh failed: $error');
      if (mounted && showLoading) setState(() => _isLoading = false);
    } finally {
      _entriesLoadInFlight = false;
      if (_entriesReloadRequested && mounted) {
        _entriesReloadRequested = false;
        unawaited(_loadEntries(showLoading: false));
      }
    }
  }

  void _openCreateEntry(String type) async {
    final result = await CreateLedgerEntrySheet.open(
      context,
      customer: _customer,
      initialType: type,
    );

    if (result == true) {
      await _loadEntries();
      ref.read(merchantControllerProvider.notifier).loadDashboard();
    }
  }

  void _openDiscount() async {
    final result = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.transparent,
      builder: (_) => DiscountEntrySheet(customer: _customer),
    );

    if (result == true) {
      await _loadEntries();
      ref.read(merchantControllerProvider.notifier).loadDashboard();
    }
  }

  Future<void> _showAddEntryActions() async {
    final action = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: AppColors.transparent,
      builder: (sheetContext) => SafeArea(
        top: false,
        child: Container(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
          decoration: const BoxDecoration(
            color: AppColors.white,
            borderRadius: BorderRadius.vertical(
              top: Radius.circular(AppDecorations.radiusSheet),
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppColors.borderMedium,
                    borderRadius: BorderRadius.circular(
                      AppDecorations.radiusLine,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 18),
              Text(
                'إضافة عملية',
                style: AppTypography.titleMedium(color: AppColors.textPrimary),
              ),
              const SizedBox(height: 10),
              ListTile(
                leading: const Icon(AppIcons.debt, color: AppColors.debtRed),
                title: const Text('تسجيل دين'),
                onTap: () => Navigator.pop(sheetContext, 'debt'),
              ),
              ListTile(
                leading: const Icon(
                  AppIcons.payment,
                  color: AppColors.paymentGreen,
                ),
                title: const Text('تسجيل سداد'),
                onTap: () => Navigator.pop(sheetContext, 'payment'),
              ),
              ListTile(
                leading: const Icon(
                  AppIcons.discount,
                  color: AppColors.accentGold,
                ),
                title: const Text('إضافة خصم'),
                onTap: () => Navigator.pop(sheetContext, 'discount'),
              ),
            ],
          ),
        ),
      ),
    );
    if (!mounted) return;
    switch (action) {
      case 'debt':
      case 'payment':
        _openCreateEntry(action!);
        return;
      case 'discount':
        _openDiscount();
        return;
    }
  }

  void _openReversal(LedgerEntryModel entry) async {
    final result = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.transparent,
      builder: (_) =>
          ReversalConfirmSheet(entry: entry, businessCustomerId: _customer.id),
    );

    if (result == true) {
      await _loadEntries();
      ref.read(merchantControllerProvider.notifier).loadDashboard();
    }
  }

  Future<void> _openAmend(LedgerEntryModel entry) async {
    final result = await AmendEntrySheet.open(context, entry);
    if (result == true && mounted) {
      await _loadEntries();
      ref.read(merchantControllerProvider.notifier).loadDashboard();
      if (!mounted) return;
      TopNotice.of(context).showSnackBar(
        const SnackBar(
          content: Text('تم تعديل القيد وحفظ سجل التعديل'),
          backgroundColor: AppColors.success,
        ),
      );
    }
  }

  void _openStatement() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.transparent,
      builder: (_) => GenerateStatementSheet(customer: _customer),
    );
  }

  Future<void> _editCustomer() async {
    final name = TextEditingController(text: _customer.localDisplayName);
    final note = TextEditingController(text: _customer.localNote ?? '');
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('تحرير بيانات العميل'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: name,
              decoration: const InputDecoration(labelText: 'الاسم'),
            ),
            TextField(
              controller: note,
              maxLines: 3,
              decoration: const InputDecoration(labelText: 'ملاحظة داخلية'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(dialogContext, name.text.trim().length >= 2),
            child: const Text('حفظ'),
          ),
        ],
      ),
    );
    if (accepted != true || !mounted) return;
    final ok = await ref
        .read(merchantControllerProvider.notifier)
        .updateCustomer(
          customerId: _customer.id,
          displayName: name.text,
          note: note.text,
          creditLimit: _customer.creditLimit,
          defaultDueDays: _customer.defaultDueDays,
        );
    if (!mounted) return;
    if (ok) await _loadEntries();
    if (!mounted) return;
    final error = ref.read(merchantControllerProvider).lastError;
    TopNotice.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok ? 'تم حفظ تعديل العميل' : (error ?? 'تعذر تحديث بيانات العميل'),
        ),
        backgroundColor: ok ? AppColors.success : AppColors.error,
      ),
    );
  }

  Future<void> _archiveCustomer() async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('أرشفة العميل؟'),
        content: const Text(
          'سيختفي من القائمة النشطة، مع بقاء قيوده وأرصدته محفوظة دون حذف.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('أرشفة'),
          ),
        ],
      ),
    );
    if (accepted != true || !mounted) return;
    final ok = await ref
        .read(merchantControllerProvider.notifier)
        .archiveCustomer(_customer.id);
    if (!mounted) return;
    if (ok) {
      TopNotice.of(context).showSnackBar(
        const SnackBar(content: Text('تمت أرشفة العميل مع الاحتفاظ بسجله')),
      );
      Navigator.pop(context);
    } else {
      TopNotice.of(context).showSnackBar(
        SnackBar(
          content: Text(
            ref.read(merchantControllerProvider).lastError ??
                'تعذر أرشفة العميل',
          ),
          backgroundColor: AppColors.error,
        ),
      );
    }
  }

  Future<void> _confirmCancelUnsent(LedgerEntryModel entry) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('إلغاء القيد؟'),
        content: const Text(
          'هذا القيد محفوظ على هذا الجهاز فقط ولم يُرسل إلى الخادم بعد. '
          'سيُحذف نهائيًا ويُعاد رصيد العميل كما كان، دون تسجيل قيد عكسي.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('تراجع'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.error),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('إلغاء القيد'),
          ),
        ],
      ),
    );
    if (accepted != true || !mounted) return;
    final ok = await ref
        .read(merchantControllerProvider.notifier)
        .cancelUnsentEntry(entry.clientRequestId);
    if (!mounted) return;
    TopNotice.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? 'أُلغي القيد قبل إرساله'
              : ref.read(merchantControllerProvider).lastError ??
                    'تعذر إلغاء القيد',
        ),
        backgroundColor: ok ? null : AppColors.error,
      ),
    );
    await _loadEntries(showLoading: false);
  }

  Future<void> _showEntryActions(LedgerEntryModel entry) async {
    if (entry.isReversed) return;
    var cancellable = false;
    if (entry.syncStatus != 'synced') {
      try {
        final ids = await ref
            .read(merchantControllerProvider.notifier)
            .cancellableEntryRequestIds(entry.businessCustomerId);
        cancellable = ids.contains(entry.clientRequestId);
      } catch (_) {
        cancellable = false;
      }
    }
    if (!mounted) return;
    if (entry.entryType == 'reversal' && !cancellable) return;

    showModalBottomSheet(
      context: context,
      backgroundColor: AppColors.transparent,
      builder: (ctx) => Container(
        padding: const EdgeInsets.fromLTRB(24, 20, 24, 32),
        decoration: const BoxDecoration(
          color: AppColors.white,
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(AppDecorations.radiusSheet),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Center(
              child: Container(
                width: 44,
                height: 4,
                decoration: BoxDecoration(
                  color: AppColors.borderMedium,
                  borderRadius: BorderRadius.circular(
                    AppDecorations.radiusLine,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 16),
            Text(
              'إجراءات العملية',
              style: AppTypography.titleMedium(color: AppColors.textPrimary),
            ),
            const SizedBox(height: 4),
            Text(
              entry.description,
              style: AppTypography.caption(color: AppColors.textSecondary),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 20),
            if (cancellable)
              ListTile(
                key: const Key('cancel-unsent-entry'),
                leading: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppColors.error.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(
                      AppDecorations.radiusControl,
                    ),
                  ),
                  child: const Icon(
                    Icons.delete_outline_rounded,
                    color: AppColors.error,
                  ),
                ),
                title: const Text(
                  'إلغاء القيد (لم يُرسل بعد)',
                  style: TextStyle(fontWeight: FontWeight.w500),
                ),
                subtitle: const Text(
                  'حذف القيد من هذا الجهاز قبل وصوله إلى الخادم',
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  _confirmCancelUnsent(entry);
                },
              )
            else ...[
              if (AmendEntrySheet.canAmend(entry)) ...[
                ListTile(
                  leading: Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: AppColors.primary.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(
                        AppDecorations.radiusControl,
                      ),
                    ),
                    child: const Icon(
                      Icons.edit_note_rounded,
                      color: AppColors.primary,
                    ),
                  ),
                  title: const Text(
                    'تعديل القيد (المبلغ أو البيان)',
                    style: TextStyle(fontWeight: FontWeight.w500),
                  ),
                  subtitle: const Text(
                    'تصحيح القيد بعكس تلقائي وقيد بديل مع حفظ سجل التعديل',
                  ),
                  onTap: () {
                    Navigator.pop(ctx);
                    _openAmend(entry);
                  },
                ),
                const SizedBox(height: 8),
              ],
              ListTile(
                leading: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppColors.warning.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(
                      AppDecorations.radiusControl,
                    ),
                  ),
                  child: const Icon(
                    AppIcons.reversal,
                    color: AppColors.warning,
                  ),
                ),
                title: const Text(
                  'عكس القيد (إلغاء العملية)',
                  style: TextStyle(fontWeight: FontWeight.w500),
                ),
                subtitle: const Text(
                  'إدراج قيد تسوية معاكس للحفاظ على تدقيق السجل',
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  _openReversal(entry);
                },
              ),
            ],
            const SizedBox(height: 8),
            if (entry.entryType != 'reversal')
              ListTile(
                leading: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppColors.primaryContainer,
                    borderRadius: BorderRadius.circular(
                      AppDecorations.radiusControl,
                    ),
                  ),
                  child: const Icon(
                    AppIcons.whatsapp,
                    color: AppColors.primary,
                  ),
                ),
                title: const Text(
                  'مشاركة سند مالي عبر واتساب',
                  style: TextStyle(fontWeight: FontWeight.w500),
                ),
                subtitle: const Text(
                  'إرسال سند موثق بتفاصيل القيد والرصيد المتبقي للعميل',
                ),
                onTap: () async {
                  Navigator.pop(ctx);
                  final bizName = ref
                      .read(merchantControllerProvider)
                      .businessName;
                  final sent =
                      await StatementSharingService.shareReceiptViaWhatsApp(
                        businessName: bizName.isNotEmpty
                            ? bizName
                            : 'دفتر الحساب',
                        customer: _customer,
                        entry: entry,
                      );
                  if (!sent && mounted) {
                    TopNotice.of(context).showSnackBar(
                      const SnackBar(
                        content: Text(
                          'تعذر فتح تطبيق واتساب. يرجى التأكد من تثبيته على جهازك.',
                        ),
                        backgroundColor: AppColors.warning,
                        behavior: SnackBarBehavior.floating,
                      ),
                    );
                  }
                },
              ),
          ],
        ),
      ),
    );
  }

  void _showEntryDetails(LedgerEntryModel entry) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.transparent,
      builder: (sheetCtx) => _LedgerEntryDetailsSheet(
        entry: entry,
        currencySymbol: _currencySymbol(entry.currencyCode),
        onAmend: AmendEntrySheet.canAmend(entry)
            ? () {
                Navigator.pop(sheetCtx);
                _openAmend(entry);
              }
            : null,
      ),
    );
  }

  PopupMenuItem<String> _menuItem(
    String value,
    IconData icon,
    String label, {
    Color color = AppColors.textPrimary,
  }) => PopupMenuItem<String>(
    value: value,
    height: 44,
    child: Row(
      children: [
        Icon(
          icon,
          size: 19,
          color: color == AppColors.textPrimary ? AppColors.primaryDark : color,
        ),
        const SizedBox(width: 12),
        Text(
          label,
          style: TextStyle(
            fontSize: AppTypeSize.label,
            fontWeight: FontWeight.w500,
            color: color,
          ),
        ),
      ],
    ),
  );

  Future<void> _onHeaderMenu(String value) async {
    switch (value) {
      case 'messages':
        final resolvedCustomerId =
            await AppDatabase.instance.getServerId(_customer.id) ??
            _customer.id;
        final bizId = ref.read(merchantControllerProvider).businessId;
        final resolvedBizId =
            await AppDatabase.instance.getServerId(bizId) ?? bizId;
        if (!mounted) return;
        await ShopRequestsScreen.openMerchant(
          context,
          businessId: resolvedBizId,
          businessCustomerId: resolvedCustomerId,
          title: 'طلبات ${_customer.localDisplayName}',
        );
      case 'whatsapp':
        final bizName = ref.read(merchantControllerProvider).businessName;
        final sent =
            await StatementSharingService.shareCustomerSummaryViaWhatsApp(
              businessName: bizName.isNotEmpty ? bizName : 'دفتر الحساب',
              customer: _customer,
              recentEntries: _entries,
            );
        if (!sent && mounted) {
          TopNotice.of(context).showSnackBar(
            const SnackBar(
              content: Text('تعذر فتح واتساب. تأكد من تثبيته.'),
              backgroundColor: AppColors.warning,
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
      case 'report':
        await showAbuseReportSheet(
          context,
          businessCustomerId: _customer.id,
          workspace: 'merchant',
          name: _customer.localDisplayName,
        );
      case 'edit':
        _editCustomer();
      case 'archive':
        _archiveCustomer();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.backgroundLight,
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _showAddEntryActions,
        tooltip: 'إضافة دين أو سداد أو خصم',
        backgroundColor: AppColors.primary,
        foregroundColor: AppColors.white,
        icon: const Icon(Icons.add_rounded),
        label: const Text('إضافة عملية'),
      ),
      appBar: AppBar(
        elevation: 0,
        backgroundColor: AppColors.backgroundLight,
        iconTheme: const IconThemeData(color: AppColors.textPrimary),
        titleSpacing: 0,
        toolbarHeight: 62,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _customer.localDisplayName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTypography.titleMedium(
                color: AppColors.textPrimary,
              ).copyWith(fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 2),
            const Text(
              'دفتر حساب العميل',
              style: TextStyle(
                fontSize: AppTypeSize.caption,
                color: AppColors.textSecondary,
                fontWeight: FontWeight.w400,
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            style: pageActionStyle,
            icon: const Icon(Icons.file_download_outlined),
            tooltip: 'تصدير كشف حساب',
            onPressed: _openStatement,
          ),
          const SizedBox(width: 8),
          PopupMenuButton<String>(
            tooltip: 'خيارات العميل',
            position: PopupMenuPosition.under,
            offset: const Offset(0, 6),
            color: AppColors.white,
            elevation: 3,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
              side: const BorderSide(color: AppColors.borderLight),
            ),
            onSelected: _onHeaderMenu,
            itemBuilder: (_) => [
              _menuItem('messages', Icons.forum_outlined, 'المراسلات والطلبات'),
              _menuItem('whatsapp', AppIcons.whatsapp, 'مشاركة الملخص بواتساب'),
              // Only someone with an account of their own can be reported.
              if (_customer.linkStatus == 'linked')
                _menuItem('report', Icons.flag_outlined, 'الإبلاغ عن العميل'),
              if (ref.read(merchantControllerProvider).isBusinessOwner) ...[
                const PopupMenuDivider(height: 8),
                _menuItem('edit', Icons.edit_outlined, 'تعديل بيانات العميل'),
                _menuItem(
                  'archive',
                  Icons.archive_outlined,
                  'أرشفة العميل',
                  color: AppColors.error,
                ),
              ],
            ],
            child: Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: AppColors.primaryContainer,
                borderRadius: BorderRadius.circular(
                  AppDecorations.radiusControl,
                ),
              ),
              child: const Icon(
                Icons.more_horiz_rounded,
                size: 20,
                color: AppColors.primaryDark,
              ),
            ),
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _loadEntries,
        color: AppColors.primary,
        child: CustomScrollView(
          physics: const BouncingScrollPhysics(
            parent: AlwaysScrollableScrollPhysics(),
          ),
          slivers: [
            SliverToBoxAdapter(child: CustomerSyncNotice(customer: _customer)),
            // 1. رصيد العميل: بطاقة لكل عملة بنفس تصميم بطاقة الرئيسية
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.only(top: 12),
                child: _buildBalanceCarousel(),
              ),
            ),
            SliverToBoxAdapter(child: _buildContactStrip()),

            // 2. عنوان الكشف، طريقة العرض، وفلترة العملات
            SliverToBoxAdapter(child: _buildEntriesHeader()),

            // 3. العمليات: بطاقات أو جدول
            if (_isLoading)
              const SliverFillRemaining(
                child: Center(
                  child: CircularProgressIndicator(color: AppColors.primary),
                ),
              )
            else if (_entries.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.all(AppSpace.section),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          AppIcons.statement,
                          size: 54,
                          color: AppColors.textSecondary.withValues(alpha: 0.5),
                        ),
                        const SizedBox(height: 16),
                        Text(
                          'لا توجد عمليات مسجلة لهذا العميل',
                          style: AppTypography.titleSmall(
                            color: AppColors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'استخدم زر «إضافة عملية» لتسجيل دين أو سداد أو خصم.',
                          textAlign: TextAlign.center,
                          style: AppTypography.caption(
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              )
            else if (_tableView)
              ..._buildEntriesTable()
            else
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 100),
                sliver: SliverList(
                  delegate: SliverChildBuilderDelegate(
                    (context, index) => _buildEntryCard(_entries[index]),
                    childCount: _entries.length,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  // ==================== رصيد العميل ====================

  /// Balance per currency, keyed by upper-case code.
  Map<String, double> get _balances {
    final stored = _customer.currencyBalances;
    if (stored.isEmpty) return {'YER': _customer.currentBalance};
    return {
      for (final entry in stored.entries) entry.key.toUpperCase(): entry.value,
    };
  }

  Widget _buildBalanceCarousel() {
    final balances = _balances;
    final codes = <String>{..._availableCurrencies, ...balances.keys}.toList();
    return BalanceHeroCarousel(
      title: 'رصيد العميل',
      icon: Icons.account_balance_wallet_outlined,
      pages: [
        for (final code in codes) _balancePage(code, balances[code] ?? 0),
      ],
    );
  }

  BalanceHeroPage _balancePage(String code, double balance) {
    // Same rule as the reports: reversed entries and their reversals are
    // left out, so the two figures are what is still in effect.
    var debts = 0.0;
    var settled = 0.0;
    for (final entry in _allEntries) {
      if (entry.currencyCode.toUpperCase() != code) continue;
      if (entry.isReversed || entry.entryType == 'reversal') continue;
      if (entry.direction == 'debit') {
        debts += entry.amount;
      } else {
        settled += entry.amount;
      }
    }
    final label = balance > 0.004
        ? 'المستحق لك على العميل'
        : balance < -0.004
        ? 'رصيد لصالح العميل'
        : 'الحساب مسدد بالكامل';
    return BalanceHeroPage(
      currencyCode: code,
      label: label,
      amount: balance.abs(),
      // Sub-cent leftovers count as settled, as in the label above.
      surface: AppColors.balanceSurface(balance.abs() < 0.005 ? 0 : balance),
      stats: [
        ('الديون', formatMoneyAmount(debts, code)),
        ('السداد والخصم', formatMoneyAmount(settled, code)),
      ],
    );
  }

  Widget _buildContactStrip() {
    final phone = _customer.phone?.trim() ?? '';
    final (
      statusText,
      statusColor,
      statusIcon,
    ) = switch (_customer.linkStatus) {
      'linked' => (
        'حساب موثق ومربوط',
        AppColors.success,
        Icons.verified_rounded,
      ),
      'pending' => (
        'بانتظار موافقة العميل',
        AppColors.warning,
        Icons.hourglass_top_rounded,
      ),
      _ => ('غير مربوط بحساب', AppColors.textMuted, Icons.link_off_rounded),
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: AppColors.white,
          borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
          border: Border.all(color: AppColors.borderLight),
        ),
        child: Row(
          children: [
            const Icon(
              Icons.phone_outlined,
              size: 18,
              color: AppColors.textMuted,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                phone.isEmpty ? 'لا يوجد رقم مسجل' : '\u2066$phone\u2069',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTypography.bodySmall(color: AppColors.textPrimary),
              ),
            ),
            const SizedBox(width: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: statusColor.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(AppDecorations.radiusPill),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(statusIcon, size: 14, color: statusColor),
                  const SizedBox(width: 4),
                  Text(
                    statusText,
                    style: AppTypography.caption(
                      color: statusColor,
                    ).copyWith(fontWeight: FontWeight.w500),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ==================== رأس الكشف ====================

  Widget _buildEntriesHeader() {
    final currencies = _availableCurrencies;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'كشف العمليات (${_entries.length})',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.titleMedium(
                    color: AppColors.textPrimary,
                  ).copyWith(fontWeight: FontWeight.w700),
                ),
              ),
              const SizedBox(width: 8),
              _buildViewToggle(),
            ],
          ),
          if (currencies.length > 1) ...[
            const SizedBox(height: 10),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  _buildCurrencyFilterChip(null, 'كل العملات'),
                  for (final code in currencies) ...[
                    const SizedBox(width: 6),
                    _buildCurrencyFilterChip(
                      code,
                      CurrencyCatalog.forCode(code).name,
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildViewToggle() {
    Widget option({
      required bool table,
      required IconData icon,
      required String label,
    }) {
      final selected = _tableView == table;
      return Semantics(
        button: true,
        selected: selected,
        label: label,
        excludeSemantics: true,
        child: Tooltip(
          message: label,
          child: InkWell(
            onTap: () => _setTableView(table),
            borderRadius: BorderRadius.circular(AppDecorations.radiusSmall),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              width: 38,
              height: 30,
              decoration: BoxDecoration(
                color: selected ? AppColors.primary : AppColors.transparent,
                borderRadius: BorderRadius.circular(AppDecorations.radiusSmall),
              ),
              child: Icon(
                icon,
                size: 18,
                color: selected ? AppColors.white : AppColors.textSecondary,
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: AppColors.white,
        borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
        border: Border.all(color: AppColors.borderLight),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          option(
            table: false,
            icon: Icons.view_agenda_outlined,
            label: 'عرض كبطاقات',
          ),
          const SizedBox(width: 2),
          option(
            table: true,
            icon: Icons.table_rows_outlined,
            label: 'عرض كجدول',
          ),
        ],
      ),
    );
  }

  Widget _buildCurrencyFilterChip(String? currencyCode, String label) {
    final isSelected = _selectedCurrencyFilter == currencyCode;
    return Semantics(
      button: true,
      selected: isSelected,
      child: InkWell(
        onTap: () => setState(() => _selectedCurrencyFilter = currencyCode),
        borderRadius: BorderRadius.circular(AppDecorations.radiusPill),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
          decoration: BoxDecoration(
            color: isSelected ? AppColors.primary : AppColors.white,
            borderRadius: BorderRadius.circular(AppDecorations.radiusPill),
            border: Border.all(
              color: isSelected ? AppColors.primary : AppColors.borderLight,
            ),
          ),
          child: Text(
            label,
            style: AppTypography.caption(
              color: isSelected ? AppColors.white : AppColors.textPrimary,
            ).copyWith(fontWeight: FontWeight.w500),
          ),
        ),
      ),
    );
  }

  // ==================== نصوص العملية ====================

  static String _entryTypeLabel(LedgerEntryModel entry) =>
      switch (entry.entryType) {
        'debt' => 'دين',
        'payment' => 'سداد',
        'discount' => 'خصم',
        'fee' => 'رسوم',
        'reversal' => 'عكس عملية',
        'opening_balance' => 'رصيد افتتاحي',
        _ => 'عملية مالية',
      };

  static String _entryCategoryLabel(LedgerEntryModel entry) {
    final custom = entry.localCategoryLabel?.trim() ?? '';
    if (custom.isNotEmpty) return custom;
    return switch (entry.category) {
      'goods' => 'بضاعة',
      'cash' => 'نقد',
      'service' => 'خدمة',
      'transfer' => 'حوالة',
      _ => '',
    };
  }

  static String _entryPaymentLabel(LedgerEntryModel entry) {
    switch (entry.paymentMethod) {
      case 'bank_transfer':
        final bank = entry.bankOrAgentName?.trim() ?? '';
        return bank.isEmpty ? 'تحويل بنكي' : 'تحويل: $bank';
      case 'cheque':
        return 'شيك';
      default:
        return '';
    }
  }

  static String _entryTitle(LedgerEntryModel entry) {
    final description = entry.description.trim();
    return description.isNotEmpty ? description : _entryTypeLabel(entry);
  }

  static DateTime? _entryDate(LedgerEntryModel entry) =>
      DateTime.tryParse(entry.occurredAt)?.toLocal();

  /// '+200' for what raises the customer's debt, '-100' for what lowers it.
  static String _signedAmount(LedgerEntryModel entry, {bool symbol = true}) {
    final sign = entry.direction == 'debit' ? '+' : '-';
    final number =
        '\u2066$sign${formatAmountNumber(entry.amount, entry.currencyCode)}\u2069';
    if (!symbol) return number;
    return '$number ${CurrencyCatalog.forCode(entry.currencyCode).symbol}';
  }

  /// A line through a cancelled amount. Drawn by hand: TextDecoration is not
  /// painted on the amounts, which are wrapped in direction isolates.
  static Widget _struck(
    Widget child, {
    required bool on,
    required Color color,
  }) {
    if (!on) return child;
    return Stack(
      alignment: Alignment.center,
      children: [
        child,
        Positioned.fill(
          child: Center(
            child: Container(height: 1.5, color: color.withValues(alpha: 0.8)),
          ),
        ),
      ],
    );
  }

  Widget _tag(String text, Color color, {Color? background, IconData? icon}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: background ?? color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(AppDecorations.radiusTiny),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 11, color: color),
            const SizedBox(width: 3),
          ],
          Text(
            text,
            style: AppTypography.caption(
              color: color,
            ).copyWith(fontWeight: FontWeight.w500),
          ),
        ],
      ),
    );
  }

  Widget _syncBadge(LedgerEntryModel entry) {
    final (text, color, icon) = switch (entry.syncStatus) {
      'synced' => ('موثق', AppColors.success, Icons.cloud_done_rounded),
      'blocked' => (
        'تحتاج مراجعة',
        AppColors.error,
        Icons.error_outline_rounded,
      ),
      'dead_letter' => ('مرفوض', AppColors.error, Icons.error_outline_rounded),
      _ => ('بانتظار المزامنة', AppColors.textMuted, Icons.schedule_rounded),
    };
    return _tag(text, color, icon: icon);
  }

  // ==================== عرض البطاقات ====================

  Widget _buildEntryCard(LedgerEntryModel entry) {
    final color = AppColors.transactionColor(entry.entryType);
    final reversed = entry.isReversed;
    final date = _entryDate(entry);
    final dateText = date == null
        ? entry.occurredAt
        : DateFormat('d MMMM yyyy، hh:mm a', 'ar').format(date);
    final category = _entryCategoryLabel(entry);
    final payment = _entryPaymentLabel(entry);
    final reference = entry.referenceNumber?.trim() ?? '';
    final hasAttachment = entry.attachmentPath?.trim().isNotEmpty ?? false;
    final tags = <Widget>[
      _tag(_entryTypeLabel(entry), color),
      if (reversed) _tag('مُلغاة', AppColors.warning),
      if (entry.disputeStatus == 'open')
        _tag('عليها اعتراض', AppColors.error, icon: Icons.gavel_rounded),
      if (category.isNotEmpty)
        _tag(
          category,
          AppColors.badgeGoodsText,
          background: AppColors.badgeGoodsBg,
        ),
      if (payment.isNotEmpty)
        _tag(
          payment,
          AppColors.badgeCashText,
          background: AppColors.badgeCashBg,
        ),
      if (reference.isNotEmpty)
        _tag(
          'مرجع $reference',
          AppColors.badgeRefText,
          background: AppColors.badgeRefBg,
        ),
      if (hasAttachment)
        _tag('مرفق', AppColors.primary, icon: Icons.attach_file_rounded),
      if (entry.dueDate != null)
        _tag(
          'يستحق ${entry.dueDate}',
          AppColors.accentGold,
          icon: Icons.event_available_rounded,
        ),
    ];

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: reversed ? AppColors.backgroundLight : AppColors.white,
        borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
        child: InkWell(
          onTap: () => _showEntryDetails(entry),
          onLongPress: () => _showEntryActions(entry),
          borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
          child: Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
              border: Border.all(
                color: reversed
                    ? AppColors.warning.withValues(alpha: 0.3)
                    : AppColors.borderLight,
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.10),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(
                    AppIcons.transaction(entry.entryType),
                    color: color,
                    size: 19,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _entryTitle(entry),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: AppTypography.bodyMedium(
                          color: reversed
                              ? AppColors.textSecondary
                              : AppColors.textPrimary,
                        ).copyWith(fontWeight: FontWeight.w500, height: 1.3),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        dateText,
                        style: AppTypography.bodySmall(
                          color: AppColors.textMuted,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(spacing: 4, runSpacing: 4, children: tags),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    _struck(
                      Text(
                        _signedAmount(entry),
                        style: AppTypography.bodyMedium(
                          color: color,
                        ).copyWith(fontWeight: FontWeight.w700),
                      ),
                      on: reversed,
                      color: color,
                    ),
                    const SizedBox(height: 6),
                    _syncBadge(entry),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ==================== عرض الجدول ====================

  /// Balance after each entry in [code], oldest first. Null when the entries
  /// on the device do not add up to the customer's balance (e.g. some are not
  /// synced yet), so the table never shows a running balance that is wrong.
  Map<String, double>? _runningBalances(String code) {
    final inCurrency = _allEntries
        .where((entry) => entry.currencyCode.toUpperCase() == code)
        .toList()
        .reversed;
    var balance = 0.0;
    final after = <String, double>{};
    for (final entry in inCurrency) {
      balance += entry.direction == 'debit' ? entry.amount : -entry.amount;
      after[entry.id] = balance;
    }
    final expected = _balances[code];
    if (expected == null || (expected - balance).abs() > 0.009) return null;
    return after;
  }

  List<Widget> _buildEntriesTable() {
    final currencies = _availableCurrencies;
    final code =
        _selectedCurrencyFilter ??
        (currencies.length == 1 ? currencies.first : null);
    final running = code == null ? null : _runningBalances(code);
    // With every currency mixed, each amount carries its own symbol.
    final withSymbol = code == null;
    final amountWidth = withSymbol ? 78.0 : 66.0;
    const dateWidth = 50.0;
    const balanceWidth = 72.0;
    final scaler = MediaQuery.textScalerOf(context);

    final headerStyle = AppTypography.caption(
      color: AppColors.primaryDark,
    ).copyWith(fontWeight: FontWeight.w700);
    final cellStyle = AppTypography.caption(color: AppColors.textPrimary);
    final mutedStyle = AppTypography.caption(color: AppColors.textMuted);

    Widget amountCell(
      String text,
      double width,
      TextStyle style, {
      bool struck = false,
    }) => SizedBox(
      width: scaler.scale(width),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: AlignmentDirectional.centerEnd,
        child: _struck(
          Text(text, maxLines: 1, style: style),
          on: struck && text.isNotEmpty,
          color: style.color ?? AppColors.textPrimary,
        ),
      ),
    );

    String money(double value, String currency) {
      final number = '\u2066${formatAmountNumber(value, currency)}\u2069';
      return withSymbol
          ? '$number ${CurrencyCatalog.forCode(currency).symbol}'
          : number;
    }

    var debitTotal = 0.0;
    var creditTotal = 0.0;
    for (final entry in _entries) {
      if (entry.direction == 'debit') {
        debitTotal += entry.amount;
      } else {
        creditTotal += entry.amount;
      }
    }

    Widget header() => Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      decoration: const BoxDecoration(
        color: AppColors.primaryContainer,
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppDecorations.radiusMedium),
        ),
      ),
      child: Row(
        children: [
          SizedBox(
            width: scaler.scale(dateWidth),
            child: Text('التاريخ', style: headerStyle),
          ),
          Expanded(child: Text('البيان', style: headerStyle)),
          amountCell('مدين', amountWidth, headerStyle),
          amountCell('دائن', amountWidth, headerStyle),
          if (running != null) amountCell('الرصيد', balanceWidth, headerStyle),
        ],
      ),
    );

    Widget row(int index) {
      final entry = _entries[index];
      final reversed = entry.isReversed;
      final color = AppColors.transactionColor(entry.entryType);
      final date = _entryDate(entry);
      final amountStyle = AppTypography.caption(
        color: color,
      ).copyWith(fontWeight: FontWeight.w700);
      final amount = money(entry.amount, entry.currencyCode);
      final note = [
        _entryTypeLabel(entry),
        if (reversed) 'مُلغاة',
        if (entry.disputeStatus == 'open') 'عليها اعتراض',
        if (entry.syncStatus == 'blocked' || entry.syncStatus == 'dead_letter')
          'مرفوضة'
        else if (entry.syncStatus != 'synced')
          'بانتظار المزامنة',
      ].join(' • ');
      final balance = running?[entry.id];
      return Material(
        color: index.isOdd
            ? AppColors.backgroundLight.withValues(alpha: 0.6)
            : AppColors.white,
        child: InkWell(
          onTap: () => _showEntryDetails(entry),
          onLongPress: () => _showEntryActions(entry),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            decoration: const BoxDecoration(
              border: Border(top: BorderSide(color: AppColors.borderLight)),
            ),
            child: Row(
              children: [
                SizedBox(
                  width: scaler.scale(dateWidth),
                  child: date == null
                      ? Text(entry.occurredAt, style: mutedStyle, maxLines: 2)
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              DateFormat('dd/MM', 'ar').format(date),
                              style: cellStyle.copyWith(
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            Text(
                              DateFormat('yyyy', 'ar').format(date),
                              style: mutedStyle,
                            ),
                          ],
                        ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _entryTitle(entry),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: cellStyle.copyWith(
                          fontWeight: FontWeight.w500,
                          color: reversed
                              ? AppColors.textSecondary
                              : AppColors.textPrimary,
                        ),
                      ),
                      Text(
                        note,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTypography.caption(
                          color: reversed ? AppColors.warning : color,
                        ),
                      ),
                    ],
                  ),
                ),
                amountCell(
                  entry.direction == 'debit' ? amount : '',
                  amountWidth,
                  amountStyle,
                  struck: reversed,
                ),
                amountCell(
                  entry.direction == 'debit' ? '' : amount,
                  amountWidth,
                  amountStyle,
                  struck: reversed,
                ),
                if (running != null)
                  amountCell(
                    balance == null ? '' : money(balance, code!),
                    balanceWidth,
                    cellStyle.copyWith(fontWeight: FontWeight.w700),
                  ),
              ],
            ),
          ),
        ),
      );
    }

    Widget footer() {
      final totalStyle = AppTypography.caption(
        color: AppColors.textPrimary,
      ).copyWith(fontWeight: FontWeight.w700);
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
        decoration: const BoxDecoration(
          color: AppColors.primaryContainer,
          borderRadius: BorderRadius.vertical(
            bottom: Radius.circular(AppDecorations.radiusMedium),
          ),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                withSymbol
                    ? 'الإجمالي'
                    : 'الإجمالي (${CurrencyCatalog.forCode(code).name})',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: headerStyle,
              ),
            ),
            if (!withSymbol) ...[
              amountCell(money(debitTotal, code), amountWidth, totalStyle),
              amountCell(money(creditTotal, code), amountWidth, totalStyle),
              if (running != null)
                amountCell(
                  money(debitTotal - creditTotal, code),
                  balanceWidth,
                  totalStyle,
                ),
            ] else
              Text(
                'اختر عملة لعرض الإجمالي والرصيد',
                style: AppTypography.caption(color: AppColors.textSecondary),
              ),
          ],
        ),
      );
    }

    return [
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 100),
        sliver: DecoratedSliver(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
            border: Border.all(color: AppColors.borderLight),
          ),
          sliver: SliverList(
            delegate: SliverChildBuilderDelegate((context, index) {
              if (index == 0) return header();
              if (index == _entries.length + 1) return footer();
              return row(index - 1);
            }, childCount: _entries.length + 2),
          ),
        ),
      ),
    ];
  }
}

class _LedgerEntryDetailsSheet extends StatelessWidget {
  final LedgerEntryModel entry;
  final String currencySymbol;
  final VoidCallback? onAmend;

  const _LedgerEntryDetailsSheet({
    required this.entry,
    required this.currencySymbol,
    this.onAmend,
  });

  String get _attachmentPath => entry.attachmentPath?.trim() ?? '';

  bool get _isRemoteAttachment =>
      _attachmentPath.startsWith('http://') ||
      _attachmentPath.startsWith('https://');

  bool get _isImageAttachment {
    final path = _isRemoteAttachment
        ? (Uri.tryParse(_attachmentPath)?.path ?? _attachmentPath)
        : _attachmentPath;
    final lower = path.toLowerCase();
    return lower.endsWith('.jpg') ||
        lower.endsWith('.jpeg') ||
        lower.endsWith('.png') ||
        lower.endsWith('.webp') ||
        lower.endsWith('.gif');
  }

  String _typeLabel() {
    switch (entry.entryType) {
      case 'debt':
        return 'دين على العميل';
      case 'payment':
        return 'سداد مستلم';
      case 'discount':
        return 'خصم';
      case 'reversal':
        return 'عكس عملية';
      case 'opening_balance':
        return 'رصيد افتتاحي';
      default:
        return 'عملية مالية';
    }
  }

  String _categoryLabel() {
    if (entry.localCategoryLabel != null) return entry.localCategoryLabel!;
    switch (entry.category) {
      case 'goods':
        return 'بضاعة';
      case 'cash':
        return 'نقد';
      case 'service':
        return 'خدمة';
      case 'transfer':
        return 'حوالة';
      default:
        return 'أخرى';
    }
  }

  String _paymentMethodLabel() {
    switch (entry.paymentMethod) {
      case 'cash':
        return 'نقدًا';
      case 'bank_transfer':
        return entry.bankOrAgentName?.trim().isNotEmpty == true
            ? 'تحويل بنكي — ${entry.bankOrAgentName}'
            : 'تحويل بنكي';
      case 'cheque':
        return 'شيك';
      case 'offset':
        return 'مقاصة';
      default:
        return entry.paymentMethod;
    }
  }

  String _formatDate(String raw) {
    final date = DateTime.tryParse(raw);
    if (date == null) return raw;
    return DateFormat('yyyy/MM/dd - hh:mm a', 'ar').format(date.toLocal());
  }

  String _fileName() {
    if (_attachmentPath.isEmpty) return 'المرفق';
    return _attachmentPath.split(RegExp(r'[\\/]')).last;
  }

  Color get _accentColor => AppColors.transactionColor(entry.entryType);

  Widget _detailRow({required String label, required String value}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: const TextStyle(
                color: AppColors.textPrimary,
                fontSize: AppTypeSize.detail,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          const SizedBox(width: 16),
          Text(
            label,
            style: const TextStyle(
              color: AppColors.textSecondary,
              fontSize: AppTypeSize.caption,
              fontWeight: FontWeight.w400,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAttachment(BuildContext context) {
    if (_attachmentPath.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: AppColors.backgroundLight,
          borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
          border: Border.all(color: AppColors.borderLight),
        ),
        child: const Row(
          children: [
            Icon(Icons.attach_file_rounded, color: AppColors.textMuted),
            SizedBox(width: 8),
            Text(
              'لا يوجد مرفق لهذه العملية',
              style: TextStyle(
                color: AppColors.textSecondary,
                fontSize: AppTypeSize.caption,
              ),
            ),
          ],
        ),
      );
    }

    final localFileExists =
        _isRemoteAttachment || File(_attachmentPath).existsSync();
    if (_isImageAttachment && localFileExists) {
      return GestureDetector(
        onTap: () => _showImageViewer(context),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
          child: Stack(
            alignment: Alignment.bottomCenter,
            children: [
              _imageWidget(height: 210),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(vertical: 8),
                color: AppColors.black.withValues(alpha: 0.55),
                child: const Text(
                  'اضغط لعرض الصورة كاملة',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: AppColors.white,
                    fontSize: AppTypeSize.caption,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.backgroundLight,
        borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
        border: Border.all(color: AppColors.borderLight),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: AppColors.primary.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
            ),
            child: const Icon(
              Icons.insert_drive_file_outlined,
              color: AppColors.primary,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              localFileExists ? _fileName() : 'المرفق غير متاح على هذا الجهاز',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: AppColors.textPrimary,
                fontSize: AppTypeSize.caption,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          if (localFileExists)
            IconButton(
              tooltip: 'فتح المرفق',
              onPressed: () => _openAttachment(context),
              icon: const Icon(
                Icons.open_in_new_rounded,
                color: AppColors.primary,
                size: 20,
              ),
            ),
        ],
      ),
    );
  }

  Widget _imageWidget({double? height}) {
    final image = _isRemoteAttachment
        ? Image.network(
            _attachmentPath,
            height: height,
            width: double.infinity,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => _imageErrorWidget(),
          )
        : Image.file(
            File(_attachmentPath),
            height: height,
            width: double.infinity,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => _imageErrorWidget(),
          );
    return image;
  }

  Widget _imageErrorWidget() {
    return Container(
      height: 150,
      color: AppColors.backgroundLight,
      alignment: Alignment.center,
      child: const Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.broken_image_outlined,
            color: AppColors.textMuted,
            size: 32,
          ),
          SizedBox(height: 6),
          Text(
            'تعذر عرض الصورة',
            style: TextStyle(
              color: AppColors.textSecondary,
              fontSize: AppTypeSize.caption,
            ),
          ),
        ],
      ),
    );
  }

  void _showImageViewer(BuildContext context) {
    showDialog<void>(
      context: context,
      barrierColor: AppColors.black87,
      builder: (_) => Dialog(
        backgroundColor: AppColors.transparent,
        insetPadding: const EdgeInsets.all(AppSpace.md),
        child: Stack(
          children: [
            InteractiveViewer(
              minScale: 0.8,
              maxScale: 4,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(
                  AppDecorations.radiusMedium,
                ),
                child: _imageWidget(),
              ),
            ),
            Positioned(
              top: 8,
              left: 8,
              child: IconButton(
                onPressed: () => Navigator.pop(context),
                style: IconButton.styleFrom(
                  backgroundColor: AppColors.black54,
                  foregroundColor: AppColors.white,
                ),
                icon: const Icon(Icons.close_rounded),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openAttachment(BuildContext context) async {
    final uri = _isRemoteAttachment
        ? Uri.tryParse(_attachmentPath)
        : Uri.file(_attachmentPath);
    if (uri == null ||
        !await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      if (context.mounted) {
        TopNotice.of(context).showSnackBar(
          const SnackBar(
            content: Text('تعذر فتح المرفق على هذا الجهاز'),
            backgroundColor: AppColors.warning,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final amountSign = entry.direction == 'credit' ? '-' : '+';

    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.88,
      ),
      decoration: const BoxDecoration(
        color: AppColors.white,
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(AppDecorations.radiusSheet),
        ),
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 42,
                  height: 4,
                  decoration: BoxDecoration(
                    color: AppColors.borderMedium,
                    borderRadius: BorderRadius.circular(
                      AppDecorations.radiusLine,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'تفاصيل العملية',
                      style: AppTypography.titleMedium(
                        color: AppColors.textPrimary,
                      ).copyWith(fontWeight: FontWeight.w700),
                    ),
                  ),
                  IconButton(
                    tooltip: 'إغلاق',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close_rounded),
                    color: AppColors.textSecondary,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(AppSpace.lg),
                decoration: BoxDecoration(
                  color: _accentColor.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(
                    AppDecorations.radiusMedium,
                  ),
                  border: Border.all(
                    color: _accentColor.withValues(alpha: 0.18),
                  ),
                ),
                child: Column(
                  children: [
                    Text(
                      _typeLabel(),
                      style: TextStyle(
                        color: _accentColor,
                        fontSize: AppTypeSize.detail,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      '\u2066$amountSign${formatAmountNumber(entry.amount, entry.currencyCode)}\u2069 $currencySymbol',
                      style: TextStyle(
                        color: _accentColor,
                        fontSize: AppTypeSize.heading,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              if (entry.description.trim().isNotEmpty)
                _detailRow(label: 'البيان', value: entry.description.trim()),
              _detailRow(
                label: 'تاريخ العملية',
                value: _formatDate(entry.occurredAt),
              ),
              _detailRow(label: 'التصنيف', value: _categoryLabel()),
              if (entry.entryType == 'payment')
                _detailRow(label: 'طريقة السداد', value: _paymentMethodLabel()),
              if (entry.referenceNumber?.trim().isNotEmpty == true)
                _detailRow(
                  label: 'رقم المرجع',
                  value: entry.referenceNumber!.trim(),
                ),
              if (entry.externalReference?.trim().isNotEmpty == true)
                _detailRow(
                  label: 'المرجع الخارجي',
                  value: entry.externalReference!.trim(),
                ),
              if (entry.dueDate?.trim().isNotEmpty == true)
                _detailRow(
                  label: 'تاريخ الاستحقاق',
                  value: entry.dueDate!.trim(),
                ),
              const Divider(height: 18),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _statusChip(
                    icon: entry.syncStatus == 'synced'
                        ? Icons.cloud_done_rounded
                        : entry.syncStatus == 'dead_letter'
                        ? Icons.error_outline_rounded
                        : Icons.hourglass_top_rounded,
                    label: entry.syncStatus == 'synced'
                        ? 'موثقة على الخادم'
                        : entry.syncStatus == 'dead_letter'
                        ? 'مرفوضة وتحتاج مراجعة'
                        : entry.syncStatus == 'blocked'
                        ? 'محفوظة محليًا؛ متوقفة بسبب فشل العملية السابقة'
                        : entry.syncStatus == 'failed'
                        ? 'محفوظة؛ تعذّر الإرسال مؤقتًا'
                        : 'محفوظة وتنتظر الإرسال',
                    color: entry.syncStatus == 'synced'
                        ? AppColors.success
                        : entry.syncStatus == 'dead_letter'
                        ? AppColors.error
                        : AppColors.warning,
                  ),
                  _statusChip(
                    icon: Icons.receipt_long_outlined,
                    label: 'تُحتسب مباشرة دون انتظار موافقة العميل',
                    color: AppColors.textSecondary,
                  ),
                  if (entry.isReversed)
                    _statusChip(
                      icon: Icons.block_rounded,
                      label: 'ملغاة بعكس القيد',
                      color: AppColors.warning,
                    ),
                  if (entry.disputeStatus != 'none')
                    _statusChip(
                      icon: Icons.report_problem_outlined,
                      label: 'نزاع: ${entry.disputeStatus}',
                      color: AppColors.debtRed,
                    ),
                ],
              ),
              const SizedBox(height: 16),
              Text(
                'المرفق',
                style: AppTypography.titleSmall(
                  color: AppColors.textPrimary,
                ).copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              _buildAttachment(context),
              LedgerEntryItemsSection(
                entryId: entry.id,
                entryType: entry.entryType,
                currencyCode: entry.currencyCode,
                isSynced: entry.syncStatus == 'synced',
              ),
              EntryHistorySection(
                entryId: entry.id,
                isSynced: entry.syncStatus == 'synced',
              ),
              if (onAmend != null) ...[
                const SizedBox(height: 16),
                OutlinedButton.icon(
                  onPressed: onAmend,
                  icon: const Icon(Icons.edit_note_rounded),
                  label: const Text('تعديل القيد'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _statusChip({
    required IconData icon,
    required String label,
    required Color color,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(AppDecorations.radiusSmall),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 4),
          Text(
            label,
            style: TextStyle(
              color: color,
              fontSize: AppTypeSize.caption,
              fontWeight: FontWeight.w400,
            ),
          ),
        ],
      ),
    );
  }
}
