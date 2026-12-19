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
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';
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
  List<LedgerEntryModel> _entries = [];
  bool _isLoading = true;
  bool _entriesLoadInFlight = false;
  bool _entriesReloadRequested = false;
  StreamSubscription<SyncProgress>? _syncSubscription;
  String? _selectedCurrencyFilter; // null = all, or 'YER', 'SAR', 'USD'

  String _currencySymbol(String code) => CurrencyCatalog.forCode(code).symbol;

  List<String> get _availableCurrencies => {
    ..._customer.currencyBalances.keys.map((e) => e.toUpperCase()),
    ..._entries.map((e) => e.currencyCode.toUpperCase()),
  }.toList()..sort();

  @override
  void initState() {
    super.initState();
    _customer = widget.customer;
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
    if (showLoading && _entries.isEmpty) setState(() => _isLoading = true);
    try {
      final repo = ref.read(merchantRepositoryProvider);

      // تحديث بيانات العميل الحالي
      final resolvedId =
          await AppDatabase.instance.getServerId(_customer.id) ?? _customer.id;
      final updatedCust = await repo.getCustomer(resolvedId);
      final list = await repo.getLedgerEntries(
        resolvedId,
        currencyCode: _selectedCurrencyFilter,
      );
      if (mounted) {
        final nextCustomer = updatedCust ?? _customer;
        if (!showLoading &&
            jsonEncode(nextCustomer.toMap()) == jsonEncode(_customer.toMap()) &&
            jsonEncode(list.map((item) => item.toMap()).toList()) ==
                jsonEncode(_entries.map((item) => item.toMap()).toList())) {
          return;
        }
        setState(() {
          _customer = nextCustomer;
          _entries = list;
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
            borderRadius: BorderRadius.vertical(top: Radius.circular(AppDecorations.radiusSheet)),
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
          borderRadius: BorderRadius.vertical(top: Radius.circular(AppDecorations.radiusSheet)),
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
        Icon(icon, size: 19, color: color == AppColors.textPrimary
            ? AppColors.primaryDark
            : color),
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
      case 'edit':
        _editCustomer();
      case 'archive':
        _archiveCustomer();
    }
  }

  @override
  Widget build(BuildContext context) {
    final formatter = NumberFormat('#,##0.##', 'ar');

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
            // 1. بطاقة الرصيد والبيانات العامة للعميل
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                child: Container(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                  decoration: BoxDecoration(
                    gradient: AppColors.cardGradient,
                    borderRadius: BorderRadius.circular(
                      AppDecorations.radiusSheet,
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: AppColors.primary.withValues(alpha: 0.14),
                        blurRadius: 18,
                        offset: const Offset(0, 8),
                      ),
                    ],
                  ),
                  child: Column(
                    children: [
                      // رقم الهاتف ومعلومات الربط
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Expanded(
                            child: Row(
                              children: [
                                const Icon(
                                  Icons.phone_outlined,
                                  color: AppColors.white70,
                                  size: 16,
                                ),
                                const SizedBox(width: 6),
                                Flexible(
                                  child: Text(
                                    _customer.phone != null ? '\u2066${_customer.phone}\u2069' : 'بدون رقم مسجل',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: AppTypography.bodySmall(
                                      color: AppColors.white70,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: _customer.linkStatus == 'linked'
                                  ? AppColors.paymentGreen.withValues(
                                      alpha: 0.2,
                                    )
                                  : AppColors.accentGold.withValues(alpha: 0.2),
                              borderRadius: BorderRadius.circular(
                                AppDecorations.radiusControl,
                              ),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  _customer.linkStatus == 'linked'
                                      ? Icons.verified_rounded
                                      : Icons.link_off_rounded,
                                  size: 14,
                                  color: _customer.linkStatus == 'linked'
                                      ? AppColors.secondaryLight
                                      : AppColors.accentGold,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  _customer.linkStatus == 'linked'
                                      ? 'حساب موثق ومربوط'
                                      : 'حساب محلي غير مربوط',
                                  style: TextStyle(
                                    fontSize: AppTypeSize.caption,
                                    fontWeight: FontWeight.w500,
                                    color: _customer.linkStatus == 'linked'
                                        ? AppColors.secondaryLight
                                        : AppColors.accentGold,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),

                      // بطاقة الأرصدة متعددة العملات
                      _buildHomeStyleBalanceCard(formatter),
                    ],
                  ),
                ),
              ),

              // 2. شريط فلترة العملات (إذا كان هناك قيود بعملات مختلفة)
            ),

            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
                child: Row(
                  children: [
                    Text(
                      'كشف العمليات (${_entries.length})',
                      style: AppTypography.titleMedium(
                        color: AppColors.textPrimary,
                      ).copyWith(fontWeight: FontWeight.w700),
                    ),
                    const Spacer(),
                    // فلاتر العملات
                    _buildCurrencyFilterChip(null, 'الكل'),
                    const SizedBox(width: 4),
                    ..._availableCurrencies.expand(
                      (code) => [
                        const SizedBox(width: 4),
                        _buildCurrencyFilterChip(code, _currencySymbol(code)),
                      ],
                    ),
                  ],
                ),
              ),
            ),

            // 3. قائمة العمليات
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
                          style: AppTypography.caption(
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              )
            else
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 10, 20, 100),
                sliver: SliverList(
                  delegate: SliverChildBuilderDelegate((context, index) {
                    final entry = _entries[index];
                    final isDebt = entry.entryType == 'debt';
                    final isPayment = entry.entryType == 'payment';
                    final isDiscount = entry.entryType == 'discount';
                    final isReversal = entry.entryType == 'reversal';
                    final isReversed = entry.isReversed;
                    final currSymbol = _currencySymbol(entry.currencyCode);

                    // تحديد اللون والأيقونة حسب نوع العملية
                    Color entryColor;
                    IconData entryIcon;
                    String entrySign;
                    if (isReversal) {
                      entryColor = AppColors.transactionColor(entry.entryType);
                      entryIcon = AppIcons.reversal;
                      entrySign = entry.direction == 'debit' ? '+' : '-';
                    } else if (isDebt) {
                      entryColor = AppColors.debtRed;
                      entryIcon = AppIcons.debt;
                      entrySign = '+';
                    } else if (isPayment) {
                      entryColor = AppColors.paymentGreen;
                      entryIcon = AppIcons.payment;
                      entrySign = '-';
                    } else if (isDiscount) {
                      entryColor = AppColors.discount;
                      entryIcon = AppIcons.discount;
                      entrySign = '-';
                    } else {
                      entryColor = AppColors.info;
                      entryIcon = AppIcons.balance;
                      entrySign = '';
                    }

                    // أيقونة التصنيف وطريقة السداد
                    String categoryLabel = '';
                    if (entry.category == 'goods') categoryLabel = '📦 بضاعة';
                    if (entry.category == 'cash') categoryLabel = '💵 نقد';
                    if (entry.category == 'service') categoryLabel = '🛠️ خدمة';
                    if (entry.category == 'transfer') {
                      categoryLabel = '🔄 حوالة';
                    }

                    String paymentLabel = '';
                    if (entry.paymentMethod == 'bank_transfer') {
                      paymentLabel =
                          '🏦 تحويل${entry.bankOrAgentName != null ? " (${entry.bankOrAgentName})" : ""}';
                    } else if (entry.paymentMethod == 'cheque') {
                      paymentLabel = '📝 شيك';
                    }

                    return GestureDetector(
                      onTap: () => _showEntryDetails(entry),
                      onLongPress: () => _showEntryActions(entry),
                      child: Opacity(
                        opacity: isReversed ? 0.5 : 1.0,
                        child: Container(
                          margin: const EdgeInsets.only(bottom: 12),
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: isReversed
                                ? AppColors.backgroundLight
                                : AppColors.white,
                            borderRadius: BorderRadius.circular(
                              AppDecorations.radiusMedium,
                            ),
                            border: Border.all(
                              color: isReversed
                                  ? AppColors.warning.withValues(alpha: 0.3)
                                  : AppColors.borderLight,
                            ),
                            boxShadow: isReversed
                                ? []
                                : [
                                    BoxShadow(
                                      color: AppColors.primary.withValues(
                                        alpha: 0.02,
                                      ),
                                      blurRadius: 8,
                                      offset: const Offset(0, 2),
                                    ),
                                  ],
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              // أيقونة نوع العملية
                              Container(
                                padding: const EdgeInsets.all(10),
                                decoration: BoxDecoration(
                                  color: entryColor.withValues(alpha: 0.1),
                                  borderRadius: BorderRadius.circular(
                                    AppDecorations.radiusMedium,
                                  ),
                                ),
                                child: Icon(
                                  entryIcon,
                                  color: entryColor,
                                  size: 20,
                                ),
                              ),
                              const SizedBox(width: 12),

                              // تفاصيل البيان والتاريخ والتصنيفات
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            entry.description.isNotEmpty
                                                ? entry.description
                                                : (isDebt
                                                      ? 'قيد دين'
                                                      : 'سداد دفعة'),
                                            style:
                                                AppTypography.titleSmall(
                                                  color: isReversed
                                                      ? AppColors.textSecondary
                                                      : AppColors.textPrimary,
                                                ).copyWith(
                                                  fontWeight: FontWeight.w500,
                                                  fontSize: AppTypeSize.detail,
                                                ),
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                        ),
                                        if (isReversal ||
                                            isDiscount ||
                                            isReversed)
                                          Container(
                                            margin: const EdgeInsets.only(
                                              right: 6,
                                            ),
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 6,
                                              vertical: 2,
                                            ),
                                            decoration: BoxDecoration(
                                              color: isReversed
                                                  ? AppColors.warning
                                                        .withValues(alpha: 0.15)
                                                  : (isReversal
                                                        ? AppColors.warning
                                                              .withValues(
                                                                alpha: 0.15,
                                                              )
                                                        : AppColors.accentGold
                                                              .withValues(
                                                                alpha: 0.15,
                                                              )),
                                              borderRadius:
                                                  BorderRadius.circular(
                                                    AppDecorations.radiusSmall,
                                                  ),
                                            ),
                                            child: Text(
                                              isReversed
                                                  ? 'مُلغى'
                                                  : (isReversal
                                                        ? 'عكس'
                                                        : 'خصم'),
                                              style: TextStyle(
                                                fontSize: AppTypeSize.caption,
                                                fontWeight: FontWeight.w500,
                                                color: isReversed || isReversal
                                                    ? AppColors.warning
                                                    : AppColors.accentGold,
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                    const SizedBox(height: 4),

                                    // شارات التصنيف وطريقة السداد
                                    Wrap(
                                      spacing: 4,
                                      runSpacing: 4,
                                      children: [
                                        if ((entry.localCategoryLabel ??
                                                categoryLabel)
                                            .isNotEmpty)
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 5,
                                              vertical: 1.5,
                                            ),
                                            decoration: BoxDecoration(
                                              color: AppColors.badgeGoodsBg,
                                              borderRadius:
                                                  BorderRadius.circular(
                                                    AppDecorations.radiusTiny,
                                                  ),
                                            ),
                                            child: Text(
                                              entry.localCategoryLabel ??
                                                  categoryLabel,
                                              style: const TextStyle(
                                                fontSize: AppTypeSize.caption,
                                                color: AppColors.badgeGoodsText,
                                                fontWeight: FontWeight.w500,
                                              ),
                                            ),
                                          ),
                                        if (paymentLabel.isNotEmpty)
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 5,
                                              vertical: 1.5,
                                            ),
                                            decoration: BoxDecoration(
                                              color: AppColors.badgeCashBg,
                                              borderRadius:
                                                  BorderRadius.circular(
                                                    AppDecorations.radiusTiny,
                                                  ),
                                            ),
                                            child: Text(
                                              paymentLabel,
                                              style: const TextStyle(
                                                fontSize: AppTypeSize.caption,
                                                color: AppColors.badgeCashText,
                                                fontWeight: FontWeight.w500,
                                              ),
                                            ),
                                          ),
                                        if (entry.referenceNumber != null)
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 5,
                                              vertical: 1.5,
                                            ),
                                            decoration: BoxDecoration(
                                              color: AppColors.badgeRefBg,
                                              borderRadius:
                                                  BorderRadius.circular(
                                                    AppDecorations.radiusTiny,
                                                  ),
                                            ),
                                            child: Text(
                                              'مرجع: ${entry.referenceNumber}',
                                              style: const TextStyle(
                                                fontSize: AppTypeSize.caption,
                                                color: AppColors.badgeRefText,
                                              ),
                                            ),
                                          ),
                                        if (entry.attachmentPath != null &&
                                            entry.attachmentPath!
                                                .trim()
                                                .isNotEmpty)
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 5,
                                              vertical: 1.5,
                                            ),
                                            decoration: BoxDecoration(
                                              color: AppColors.primaryContainer,
                                              borderRadius:
                                                  BorderRadius.circular(
                                                    AppDecorations.radiusTiny,
                                                  ),
                                            ),
                                            child: const Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Icon(
                                                  Icons.attach_file_rounded,
                                                  size: 10,
                                                  color: AppColors.primary,
                                                ),
                                                SizedBox(width: 2),
                                                Text(
                                                  'مرفق',
                                                  style: TextStyle(
                                                    fontSize:
                                                        AppTypeSize.caption,
                                                    color: AppColors.primary,
                                                    fontWeight: FontWeight.w500,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                      ],
                                    ),

                                    const SizedBox(height: 4),
                                    Text(
                                      DateFormat(
                                        'yyyy/MM/dd - hh:mm a',
                                        'ar',
                                      ).format(
                                        DateTime.parse(entry.occurredAt).toLocal(),
                                      ),
                                      style: AppTypography.caption(
                                        color: AppColors.textSecondary,
                                      ).copyWith(fontSize: AppTypeSize.caption),
                                    ),
                                    if (entry.dueDate != null) ...[
                                      const SizedBox(height: 3),
                                      Row(
                                        children: [
                                          const Icon(
                                            Icons.event_available_rounded,
                                            size: 12,
                                            color: AppColors.accentGold,
                                          ),
                                          const SizedBox(width: 4),
                                          Text(
                                            'تاريخ الاستحقاق: ${entry.dueDate}',
                                            style:
                                                AppTypography.caption(
                                                  color: AppColors.accentGold,
                                                ).copyWith(
                                                  fontSize: AppTypeSize.caption,
                                                ),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                              const SizedBox(width: 10),

                              // المبلغ المالي والعملة وحالة المزامنة
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  Text(
                                    '\u2066$entrySign${formatter.format(entry.amount)}\u2069',
                                    style: TextStyle(
                                      fontSize: AppTypeSize.body,
                                      fontWeight: FontWeight.w700,
                                      color: entryColor,
                                      decoration: isReversed
                                          ? TextDecoration.lineThrough
                                          : null,
                                    ),
                                  ),
                                  Text(
                                    currSymbol,
                                    style: TextStyle(
                                      fontSize: AppTypeSize.caption,
                                      fontWeight: FontWeight.w500,
                                      color: entryColor,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  if (entry.syncStatus == 'dead_letter' ||
                                      entry.syncStatus == 'blocked')
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 5,
                                        vertical: 1.5,
                                      ),
                                      decoration: BoxDecoration(
                                        color: AppColors.errorLight,
                                        borderRadius: BorderRadius.circular(
                                          AppDecorations.radiusTiny,
                                        ),
                                      ),
                                      child: Text(
                                        entry.syncStatus == 'blocked'
                                            ? 'تحتاج مراجعة بيانات العميل'
                                            : 'مرفوض',
                                        style: const TextStyle(
                                          fontSize: AppTypeSize.caption,
                                          color: AppColors.error,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                    )
                                  else if (entry.syncStatus != 'synced')
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 5,
                                        vertical: 1.5,
                                      ),
                                      decoration: BoxDecoration(
                                        color: AppColors.textMuted.withValues(
                                          alpha: 0.15,
                                        ),
                                        borderRadius: BorderRadius.circular(
                                          AppDecorations.radiusTiny,
                                        ),
                                      ),
                                      child: const Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            Icons.check_circle_outline,
                                            size: 9,
                                            color: AppColors.textMuted,
                                          ),
                                          SizedBox(width: 2),
                                          Text(
                                            'محفوظة',
                                            style: TextStyle(
                                              fontSize: AppTypeSize.caption,
                                              color: AppColors.textMuted,
                                              fontWeight: FontWeight.w500,
                                            ),
                                          ),
                                        ],
                                      ),
                                    )
                                  else
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 5,
                                        vertical: 1.5,
                                      ),
                                      decoration: BoxDecoration(
                                        color: AppColors.successLight,
                                        borderRadius: BorderRadius.circular(
                                          AppDecorations.radiusTiny,
                                        ),
                                      ),
                                      child: const Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            Icons.cloud_done_rounded,
                                            size: 9,
                                            color: AppColors.success,
                                          ),
                                          SizedBox(width: 2),
                                          Text(
                                            'موثق',
                                            style: TextStyle(
                                              fontSize: AppTypeSize.caption,
                                              color: AppColors.success,
                                              fontWeight: FontWeight.w500,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  }, childCount: _entries.length),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// ويدجت عرض أرصدة العملات المتعددة
  Widget _buildHomeStyleBalanceCard(NumberFormat formatter) {
    final balances = _customer.currencyBalances.isEmpty
        ? <String, double>{'YER': _customer.currentBalance}
        : _customer.currencyBalances;
    final first = balances.entries.first;
    final firstInfo = CurrencyCatalog.forCode(first.key);

    Widget breakdownCard({
      required String label,
      required double amount,
      required IconData icon,
      required Color color,
    }) {
      return Expanded(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            color: AppColors.white.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
            border: Border.all(color: AppColors.white.withValues(alpha: 0.07)),
          ),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.all(AppSpace.xs),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(
                    AppDecorations.radiusSmall,
                  ),
                ),
                child: Icon(icon, size: 13, color: color),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: const TextStyle(
                        color: AppColors.white70,
                        fontSize: AppTypeSize.caption,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${formatter.format(amount)} ${firstInfo.symbol}',
                      style: TextStyle(
                        color: AppColors.white,
                        fontSize: AppTypeSize.caption,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Row(
          children: [
            Container(
              padding: const EdgeInsets.all(5),
              decoration: BoxDecoration(
                color: AppColors.white.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(AppDecorations.radiusSmall),
              ),
              child: const Icon(
                Icons.account_balance_wallet_rounded,
                color: AppColors.accentGold,
                size: 15,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '💱 ${firstInfo.name}',
              style: const TextStyle(
                color: AppColors.white,
                fontSize: AppTypeSize.detail,
                fontWeight: FontWeight.w500,
              ),
            ),
            const Spacer(),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: AppColors.white.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(AppDecorations.radiusSmall),
              ),
              child: Text(
                balances.length > 1
                    ? '${balances.length} عملات'
                    : 'حساب العميل',
                style: const TextStyle(
                  color: AppColors.accentGold,
                  fontSize: AppTypeSize.caption,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (balances.length == 1)
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                formatter.format(first.value.abs()),
                style: AppTypography.financialAmount(
                  color: AppColors.white,
                  fontSize: AppTypeSize.heading,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                firstInfo.symbol,
                style: const TextStyle(
                  color: AppColors.white70,
                  fontSize: AppTypeSize.detail,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const Spacer(),
              Text(
                first.value > 0 ? 'إجمالي ما لك (ديون)' : 'الرصيد الحالي',
                style: const TextStyle(
                  color: AppColors.white70,
                  fontSize: AppTypeSize.caption,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          )
        else
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: balances.entries.map((entry) {
              final info = CurrencyCatalog.forCode(entry.key);
              return Text(
                '${formatter.format(entry.value.abs())} ${info.symbol}',
                style: const TextStyle(
                  color: AppColors.white,
                  fontSize: AppTypeSize.subtitle,
                  fontWeight: FontWeight.w700,
                ),
              );
            }).toList(),
          ),
        const SizedBox(height: 10),
        if (balances.length == 1)
          Row(
            children: [
              breakdownCard(
                label: 'له (دفعة مقدمة)',
                amount: first.value < 0 ? first.value.abs() : 0,
                icon: Icons.south_west_rounded,
                color: AppColors.secondaryLight,
              ),
              const SizedBox(width: 8),
              breakdownCard(
                label: 'عليه (دين)',
                amount: first.value > 0 ? first.value : 0,
                icon: Icons.north_east_rounded,
                color: AppColors.accentGold,
              ),
            ],
          )
        else
          Text(
            'الأرصدة معروضة منفصلة حسب العملة',
            style: const TextStyle(
              color: AppColors.white70,
              fontSize: AppTypeSize.caption,
              fontWeight: FontWeight.w500,
            ),
          ),
      ],
    );
  }

  Widget _buildCurrencyFilterChip(String? currencyCode, String label) {
    final isSelected = _selectedCurrencyFilter == currencyCode;
    return GestureDetector(
      onTap: () {
        setState(() => _selectedCurrencyFilter = currencyCode);
        _loadEntries();
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: isSelected ? AppColors.primary : AppColors.white,
          borderRadius: BorderRadius.circular(AppDecorations.radiusSmall),
          border: Border.all(
            color: isSelected ? AppColors.primary : AppColors.borderLight,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: AppTypeSize.caption,
            fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
            color: isSelected ? AppColors.white : AppColors.textPrimary,
          ),
        ),
      ),
    );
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
        borderRadius: BorderRadius.vertical(top: Radius.circular(AppDecorations.radiusSheet)),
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
