import 'package:muthbat/shared/widgets/account_components.dart';
import 'archived_customers_screen.dart';
import 'customer_picker_screen.dart';
import '../../data/report_export.dart';
import '../widgets/report_export_sheet.dart';
import '../../../../shared/widgets/home_components.dart';
import '../../../assistant/assistant_controller.dart';
import '../../../assistant/data/assistant_channel.dart';
import '../../../assistant/presentation/assistant_mark.dart';
import '../../../assistant/presentation/assistant_view.dart';
import '../../../../core/services/user_avatar_service.dart';
import '../../../../shared/widgets/customer_balance_row.dart';
import '../../../../shared/widgets/report_components.dart';
import 'package:muthbat/shared/widgets/legal_support_sheets.dart';
import 'package:muthbat/app/theme/app_decorations.dart';
import 'package:muthbat/app/theme/app_scale.dart';
import '../../../profiles/presentation/store_profile_screen.dart';
import '../../../notifications/notifications_screen.dart';
import '../../../auth/presentation/widgets/workspace_switcher.dart';
import '../../../auth/presentation/delete_account_flow.dart';
import '../../../auth/presentation/sign_out_flow.dart';
import '../widgets/customer_sync_notice.dart';
import 'package:muthbat/shared/widgets/top_notice.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import '../../../store_cash/data/store_cash_entry.dart';
import '../../../store_cash/data/store_cash_repository.dart';
import '../../../store_cash/data/store_profit.dart';
import '../../../store_cash/presentation/profit_card.dart';
import '../../../ratings/rating_widgets.dart';
import '../../../store_team/presentation/store_team_screen.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import '../../../../app/router/app_routes.dart';
import '../../../../app/theme/app_colors.dart';
import '../../../../app/theme/app_icons.dart';
import '../../../../app/theme/app_typography.dart';
import '../../../../core/config/supabase_config.dart';
import '../../../../core/database/app_database.dart';
import '../../../../core/sync/sync_engine.dart';
import '../../../../core/finance/currency_info.dart';
import '../../../../core/finance/money.dart';
import '../../data/merchant_api_exception.dart';
import '../../data/period_activity.dart';
import '../../../../shared/widgets/muthbat_bottom_nav.dart';
import '../../../../shared/widgets/legal_consent_gate.dart';
import '../../../auth/presentation/controllers/auth_controller.dart';
import '../../../auth/presentation/widgets/personal_profile_sheet.dart';
import '../../../support/presentation/account_services_screen.dart';
import '../../../subscription/data/subscription_repository.dart';
import '../../../subscription/presentation/my_plan_screen.dart';
import '../../../subscription/presentation/plan_gate.dart';
import '../../../payment_notices/payment_notice_repository.dart';
import '../../../payment_notices/waiting_payment_notices.dart';
import '../../../platform_review/platform_review_repository.dart';
import '../../../platform_review/platform_review_widgets.dart';
import '../../../shop_requests/data/shop_request_repository.dart';
import '../../../shop_requests/presentation/shop_requests_screen.dart';
import '../../data/models/business_customer_model.dart';
import '../controllers/merchant_controller.dart';
import '../widgets/create_ledger_entry_sheet.dart';
import '../widgets/partial_ledger_note.dart';
import 'add_customer_screen.dart';
import '../widgets/business_logo_avatar.dart';

/// الواجهة الرئيسية الاحترافية للتاجر — تصميم عصري فائق الجمال والنعومة
class MerchantHomeScreen extends ConsumerStatefulWidget {
  final int initialTab;

  const MerchantHomeScreen({super.key, this.initialTab = 0});

  @override
  ConsumerState<MerchantHomeScreen> createState() => _MerchantHomeScreenState();
}

class _MerchantHomeScreenState extends ConsumerState<MerchantHomeScreen> {
  int _currentTab = 0; // 0=الرئيسية, 1=العملاء, 2=التقارير, 3=الملف
  int _currentBannerPage = 0;

  final TextEditingController _searchController = TextEditingController();
  late final PageController _bannerController;

  Timer? _bannerTimer;
  Timer? _searchDebounce;
  StreamSubscription<SyncProgress>? _syncProgressSubscription;
  bool _reportsLoading = false;
  bool _reportsRefreshInFlight = false;
  String? _reportsError;
  int _analyticsDays = 30;
  String? _analyticsCurrency;
  int _openShopRequestsCount = 0;
  int _waitingNoticesCount = 0;
  List<StoreCashEntry> _cashEntries = const [];
  PlanAccess _planAccess = PlanAccess.open;

  /// The platform's message while the store is suspended.
  String? _suspension;

  @override
  void initState() {
    super.initState();
    _currentTab = widget.initialTab.clamp(0, 3).toInt();
    _bannerController = PageController();

    StoreCashRepository.changes.addListener(_cashEntriesChanged);
    _startBannerAutoScroll();
    _syncProgressSubscription = SyncEngine.instance.progressStream.listen((
      progress,
    ) {
      if (!mounted ||
          (!progress.dataChanged &&
              progress.state != SyncState.synced &&
              progress.state != SyncState.error &&
              progress.state != SyncState.idle)) {
        return;
      }
      if (_currentTab == 2) {
        _refreshReports(silent: true);
      } else {
        ref
            .read(merchantControllerProvider.notifier)
            .loadDashboard(silent: true);
      }
      _refreshShopRequestsCount();
      _refreshNoticesCount();
      _refreshSuspension();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_currentTab == 2) {
        _refreshReports();
      }
      _refreshShopRequestsCount();
      _refreshNoticesCount();
      _refreshSuspension();
      _refreshPlanAccess();
      if (SupabaseConfig.cloudReady) {
        final auth = ref.read(authControllerProvider);
        if (auth.status == AuthStatus.authenticated && auth.userId != null) {
          unawaited(checkAndPromptLegalConsent(context, userId: auth.userId!));
        }
      }
    });
  }

  Future<void> _refreshShopRequestsCount() async {
    if (!SupabaseConfig.cloudReady || AppDatabase.instance.accountId == null) {
      return;
    }
    try {
      final repo = ShopRequestRepository();
      if (repo.userId == null) return;
      final bizId = ref.read(merchantControllerProvider).businessId;
      if (bizId.isEmpty) return;
      final serverBizId =
          await AppDatabase.instance.getServerId(bizId) ?? bizId;
      final count = await repo.merchantOpenCount(serverBizId);
      if (mounted) setState(() => _openShopRequestsCount = count);
    } catch (_) {
      // Best-effort badge count; offline mode leaves it hidden.
    }
  }

  Future<void> _refreshNoticesCount() async {
    if (!SupabaseConfig.cloudReady || AppDatabase.instance.accountId == null) {
      return;
    }
    final businessId = ref.read(merchantControllerProvider).businessId;
    if (businessId.isEmpty) return;
    try {
      final waiting = await PaymentNoticeRepository().waiting(businessId);
      if (mounted) setState(() => _waitingNoticesCount = waiting.length);
    } catch (_) {
      // Best-effort badge count.
    }
  }

  Future<void> _openPaymentNotices() async {
    final businessId = ref.read(merchantControllerProvider).businessId;
    if (businessId.isEmpty) return;
    await PaymentNoticesScreen.open(context, businessId: businessId);
    if (mounted) unawaited(_refreshNoticesCount());
  }

  Future<void> _refreshSuspension() async {
    if (!SupabaseConfig.cloudReady || AppDatabase.instance.accountId == null) {
      return;
    }
    final businessId = ref.read(merchantControllerProvider).businessId;
    if (businessId.isEmpty) return;
    try {
      final message = await PlatformReviewRepository().suspensionMessage(
        businessId,
      );
      if (mounted && message != _suspension) {
        setState(() => _suspension = message);
      }
    } catch (_) {
      // Not known now: the server still refuses what it must.
    }
  }

  Future<void> _openShopRequestsInbox() async {
    final bizId = ref.read(merchantControllerProvider).businessId;
    if (bizId.isEmpty) return;
    final serverBizId = AppDatabase.instance.accountId != null
        ? (await AppDatabase.instance.getServerId(bizId) ?? bizId)
        : bizId;
    if (!mounted) return;
    await ShopRequestsScreen.openMerchant(context, businessId: serverBizId);
    if (mounted) _refreshShopRequestsCount();
  }

  Future<void> _loadCashEntries() async {
    final owner = AppDatabase.instance.accountId;
    final businessId = ref.read(merchantControllerProvider).businessId;
    if (owner == null || businessId.isEmpty) return;
    try {
      final entries = await StoreCashRepository.instance.list(
        owner,
        businessId,
        ref.read(authControllerProvider).businessRole ??
            (ref.read(merchantControllerProvider).isBusinessOwner
                ? 'owner'
                : null),
      );
      if (mounted && AppDatabase.instance.accountId == owner) {
        setState(() => _cashEntries = entries);
      }
    } catch (e) {
      debugPrint('[MerchantHomeScreen] Cash entries: ${e.runtimeType}');
    }
  }

  void _cashEntriesChanged() {
    if (mounted && _currentTab == 2) unawaited(_loadCashEntries());
  }

  void _openCashEntries() => Navigator.pushNamed(context, AppRoutes.storeCash);

  Future<void> _refreshReports({bool silent = false}) async {
    if (!mounted || _reportsRefreshInFlight) return;
    _reportsRefreshInFlight = true;
    final hasReport = ref
        .read(merchantControllerProvider.notifier)
        .hasLocalReport;
    if (!silent && !hasReport) {
      setState(() {
        _reportsLoading = true;
        _reportsError = null;
      });
    }
    try {
      final controller = ref.read(merchantControllerProvider.notifier);
      await controller.loadDashboard(silent: silent);
      await controller.loadReportEntries();
      await _loadCashEntries();
      if (mounted && _reportsError != null) {
        setState(() => _reportsError = null);
      }
    } catch (_) {
      if (mounted && !silent) {
        setState(
          () => _reportsError = 'تعذر تحميل بيانات التقارير. حاول مرة أخرى.',
        );
      }
    } finally {
      _reportsRefreshInFlight = false;
      if (mounted) setState(() => _reportsLoading = false);
    }
  }

  void _switchTab(int index) {
    if (_currentTab == index) return;
    setState(() => _currentTab = index);
    if (index == 2) _refreshReports();
    if (index == 3) _refreshPlanAccess();
  }

  /// What the store's plan includes, for the locks in the settings tab.
  Future<void> _refreshPlanAccess({bool refresh = false}) async {
    if (!SupabaseConfig.cloudReady) return;
    final businessId = ref.read(merchantControllerProvider).businessId;
    final access = await PlanGate.load(businessId, refresh: refresh);
    if (mounted) setState(() => _planAccess = access);
  }

  /// A lock pill for a feature the plan leaves out, or null.
  Widget? _planLock(PlanFeature feature) => _planAccess.allows(feature.key)
      ? null
      : PlanLockBadge(planCode: _planAccess.requiredPlanFor(feature.key));

  void _startBannerAutoScroll() {
    _bannerTimer = Timer.periodic(const Duration(seconds: 4), (_) {
      if (!mounted || !_bannerController.hasClients) return;
      final next = (_currentBannerPage + 1) % 4;
      _bannerController.animateToPage(
        next,
        duration: const Duration(milliseconds: 600),
        curve: Curves.easeInOutCubic,
      );
    });
  }

  @override
  void dispose() {
    _bannerTimer?.cancel();
    _searchDebounce?.cancel();
    StoreCashRepository.changes.removeListener(_cashEntriesChanged);
    _syncProgressSubscription?.cancel();
    _bannerController.dispose();

    _searchController.dispose();
    super.dispose();
  }

  Future<void> _openAddCustomer() async {
    final customer = await showDialog<BusinessCustomerModel>(
      context: context,
      barrierDismissible: true,
      builder: (_) => const AddCustomerScreen(),
    );
    if (!mounted || customer == null) return;

    TopNotice.of(context).showSnackBar(
      SnackBar(
        content: Text('تم حفظ العميل «${customer.localDisplayName}»'),
        backgroundColor: AppColors.success,
        behavior: SnackBarBehavior.floating,
        margin: const EdgeInsets.all(AppSpace.lg),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
        ),
      ),
    );

    await Navigator.of(
      context,
    ).pushNamed(AppRoutes.customerLedger, arguments: customer);
  }

  /// فتح قيد دين أو سداد بعد اختيار العميل من القائمة دائماً.
  Future<void> _openCreateEntry({required String type}) async {
    final dashboard = ref.read(merchantControllerProvider);
    if (dashboard.totalCustomerCount == 0) {
      TopNotice.of(context).showSnackBar(
        SnackBar(
          content: const Row(
            children: [
              Icon(Icons.info_outline, color: AppColors.white, size: 18),
              SizedBox(width: 8),
              Expanded(
                child: Text('يرجى إضافة أول عميل قبل تسجيل العمليات المالية'),
              ),
            ],
          ),
          backgroundColor: AppColors.primary,
          behavior: SnackBarBehavior.floating,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
          ),
          action: SnackBarAction(
            label: 'إضافة عميل',
            textColor: AppColors.accentGold,
            onPressed: _openAddCustomer,
          ),
        ),
      );
      _openAddCustomer();
      return;
    }

    // إظهار قائمة العملاء حتى عند وجود عميل واحد يجعل مسار العمليات ثابتاً
    // ويمنع تسجيل القيد على عميل غير مقصود.
    final selected = await CustomerPickerScreen.open(
      context,
      businessId: dashboard.businessId,
      isDebt: type == 'debt',
      initialCustomers: dashboard.dashboardCustomers,
      defaultCurrency: dashboard.currencyCode,
    );
    if (!mounted || selected == null) return;
    final saved = await CreateLedgerEntrySheet.open(
      context,
      customer: selected,
      initialType: type,
    );
    if (mounted && saved == true) {
      ref.read(merchantControllerProvider.notifier).loadDashboard();
    }
  }

  Future<void> _runManualSync() async {
    // Started first: a refused operation must not keep the others from being
    // sent.
    unawaited(SyncEngine.instance.triggerSync(retryNow: true));
    if ((SyncEngine.instance.latestProgress?.deadLetterCount ?? 0) > 0) {
      await Navigator.pushNamed(context, AppRoutes.rejectedOperations);
      return;
    }
    TopNotice.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(content: Text('جارٍ تحديث البيانات ومزامنة الدفتر...')),
      );
    await ref
        .read(merchantControllerProvider.notifier)
        .loadDashboard(silent: true);
  }

  @override
  Widget build(BuildContext context) {
    // The system back button returns to the home tab before it leaves the
    // app, like the device notebook.
    return PopScope(
      canPop: _currentTab == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _switchTab(0);
      },
      child: Scaffold(
        backgroundColor: AppColors.backgroundLight,
        extendBody: true,
        bottomNavigationBar: MuthbatBottomNav(
          currentIndex: _currentTab,
          onTap: _switchTab,
          items: _navItems,
          action: ref.watch(assistantChannelProvider) == null
              ? null
              : MuthbatNavAction(
                  label: 'المساعد',
                  emblem: const AssistantMark(),
                  badge: ref.watch(assistantProvider.select((s) => s.unread)),
                  onTap: () => Navigator.pushNamed(
                    context,
                    AppRoutes.assistant,
                    arguments: AssistantAudience.merchant,
                  ),
                ),
        ),
        body: IndexedStack(
          index: _currentTab,
          children: [
            _buildHomeTab(),
            _buildCustomersTab(),
            _currentTab == 2 ? _buildReportsTab() : const SizedBox.shrink(),
            _buildProfileTab(),
          ],
        ),
      ),
    );
  }

  // =============================================
  //  شريط التنقل السفلي (Bottom Navigation Bar)
  // =============================================
  static const _navItems = [
    MuthbatNavItem(
      icon: Icons.home_outlined,
      selectedIcon: AppIcons.home,
      label: 'الرئيسية',
    ),
    MuthbatNavItem(
      icon: AppIcons.customers,
      selectedIcon: Icons.people_alt_rounded,
      label: 'العملاء',
    ),
    MuthbatNavItem(
      icon: Icons.insert_chart_outlined_rounded,
      selectedIcon: Icons.insert_chart_rounded,
      label: 'التقارير',
    ),
    MuthbatNavItem(
      icon: AppIcons.settings,
      selectedIcon: Icons.settings_rounded,
      label: 'الإعدادات',
    ),
  ];

  // =============================================
  //  تبويب الرئيسية (Home Tab) — التصميم المبتكر الفاخر
  // =============================================
  Widget _buildHomeTab() {
    final state = ref.watch(merchantControllerProvider);
    final authState = ref.watch(authControllerProvider);
    final userName = authState.displayName ?? 'التاجر';

    // Keep scrolled content out from under the status bar.
    return SafeArea(
      bottom: false,
      child: RefreshIndicator(
        onRefresh: () =>
            ref.read(merchantControllerProvider.notifier).syncNow(),
        color: AppColors.primary,
        child: SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // --- 1. الترويسة العلوية الأنيقة ---
              SafeArea(
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 10, 12, 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: WorkspaceSwitcherButton(
                          currentKind: 'merchant',
                          name: userName,
                        ),
                      ),

                      // زر المزامنة الذكية
                      StreamBuilder<SyncProgress>(
                        stream: SyncEngine.instance.progressStream,
                        initialData: SyncEngine.instance.latestProgress,
                        builder: (context, snapshot) {
                          final progress = snapshot.data;
                          final blocked = progress?.deadLetterCount ?? 0;

                          return Stack(
                            children: [
                              IconButton(
                                tooltip: blocked > 0
                                    ? '$blocked عملية تحتاج مراجعة'
                                    : 'مزامنة الدفتر الآن',
                                onPressed: _runManualSync,
                                style: accountActionStyle,
                                icon: const Icon(Icons.sync_rounded),
                              ),
                              if (blocked > 0)
                                Positioned(
                                  right: 0,
                                  top: 0,
                                  child: IgnorePointer(
                                    child: Container(
                                      padding: const EdgeInsets.all(3),
                                      decoration: BoxDecoration(
                                        color: blocked > 0
                                            ? AppColors.debtRed
                                            : AppColors.secondary,
                                        shape: BoxShape.circle,
                                      ),
                                      constraints: const BoxConstraints(
                                        minWidth: 15,
                                        minHeight: 15,
                                      ),
                                      child: Text(
                                        '$blocked',
                                        style: const TextStyle(
                                          color: AppColors.white,
                                          fontSize: AppTypeSize.caption,
                                          fontWeight: FontWeight.bold,
                                        ),
                                        textAlign: TextAlign.center,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          );
                        },
                      ),
                      const SizedBox(width: 8),

                      // زر الإشعارات / النزاعات
                      const NotificationBell(workspace: 'merchant'),
                    ],
                  ),
                ),
              ).animate().fadeIn(duration: 300.ms),

              const SizedBox(height: 10),
              if (_suspension != null)
                StoreSuspendedBanner(
                  message: _suspension!,
                  onSupport: () =>
                      AccountServicesScreen.open(context, kind: 'support'),
                ),

              // --- 2. كاروسيل الأرصدة متعددة العملات الفاخر (3 كروت: يمني، سعودي، دولار مع التمرير) ---
              _buildMultiCurrencyHeroCarousel(state)
                  .animate()
                  .fadeIn(delay: 100.ms, duration: 400.ms)
                  .slideY(begin: 0.06, end: 0),

              const SizedBox(height: 12),

              // --- 3. كاروسيل الإعلانات المدمج (خلفية بيضاء مع تدرج ناعم بالأخير) ---
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 18),
                child: Column(
                  children: [
                    SizedBox(
                      height: 68,
                      child: PageView(
                        controller: _bannerController,
                        onPageChanged: (index) =>
                            setState(() => _currentBannerPage = index),
                        children: [
                          _buildLuxeBannerSlide(
                            accentColor: AppColors.secondary,
                            icon: AppIcons.whatsapp,
                            title: 'توثيق السندات عبر واتساب',
                            subtitle:
                                'إرسال فوري لكشوفات الحساب وإشعارات السندات بروابط رسمية.',
                            badge: 'جديد 📲',
                            onTap: _openAddCustomer,
                          ),
                          _buildLuxeBannerSlide(
                            accentColor: AppColors.primary,
                            icon: AppIcons.shieldCheck,
                            title: 'سندات موثقة وغير قابلة للإنكار',
                            subtitle:
                                'حماية كاملة لحقوقك المالية مع توثيق إلكتروني معتمد بالوقت.',
                            badge: 'أمان 🛡️',
                            onTap: () => _switchTab(1),
                          ),
                          _buildLuxeBannerSlide(
                            accentColor: AppColors.accentGoldDark,
                            icon: AppIcons.reports,
                            title: 'تقارير التحصيل والديون الفورية',
                            subtitle:
                                'تابع أداء السيولة ونسب السداد ببيانات ورسوم بيانية ذكية.',
                            badge: 'تقارير 📊',
                            onTap: () => _switchTab(2),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 6),
                    // مؤشرات الكاروسيل الناعمة
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: List.generate(3, (i) {
                        final isActive = _currentBannerPage == i;
                        return AnimatedContainer(
                          duration: const Duration(milliseconds: 280),
                          margin: const EdgeInsets.symmetric(horizontal: 2.5),
                          width: isActive ? 16 : 5,
                          height: 4,
                          decoration: BoxDecoration(
                            color: isActive
                                ? AppColors.primary
                                : AppColors.borderLight,
                            borderRadius: BorderRadius.circular(
                              AppDecorations.radiusLine,
                            ),
                          ),
                        );
                      }),
                    ),
                  ],
                ),
              ).animate().fadeIn(delay: 150.ms, duration: 400.ms),

              const SizedBox(height: 18),

              // --- 4. شبكة الخدمات (3 أعمدة) ---
              _buildSectionTitle('الخدمات', AppColors.primary),
              const SizedBox(height: 10),
              _buildServicesGrid(
                state,
              ).animate().fadeIn(delay: 200.ms, duration: 400.ms),

              const SizedBox(height: 22),

              // --- 7. آخر القيود المالية الفعلية ---
              Padding(
                padding: const EdgeInsets.only(left: 12),
                child: Row(
                  children: [
                    Expanded(
                      child: _buildSectionTitle(
                        'العمليات الأخيرة',
                        AppColors.secondary,
                      ),
                    ),
                    TextButton(
                      onPressed: () => _switchTab(1),
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        minimumSize: const Size(48, 48),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            'كل العملاء (${state.totalCustomerCount})',
                            style: AppTypography.bodySmall(
                              color: AppColors.secondary,
                            ).copyWith(fontWeight: FontWeight.w500),
                          ),
                          const Icon(
                            AppIcons.chevronEnd,
                            size: 16,
                            color: AppColors.secondary,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 6),

              // قائمة القيود: دين، سداد، خصم، عكس...
              _buildRecentOperationsList(),

              SizedBox(height: MuthbatBottomNav.clearanceOf(context) + 8),
            ],
          ),
        ),
      ),
    );
  }

  /// One swipeable card per currency (no currency buttons).
  Widget _buildMultiCurrencyHeroCarousel(MerchantDashboardState state) {
    final amounts = state.currencyBreakdown;
    final codes = {
      state.currencyCode,
      ...state.supportedCurrencies,
      ...amounts.keys,
    }.where((s) => s.isNotEmpty).toList();
    return BalanceHeroCarousel(
      title: state.businessName.isEmpty ? 'ملخص المتجر' : state.businessName,
      icon: Icons.storefront_outlined,
      pages: [
        for (final code in codes)
          BalanceHeroPage(
            currencyCode: code,
            label: 'إجمالي المستحق لك',
            amount: amounts[code]?['receivables'] ?? 0,
            stats: [
              (
                'أرصدة للعملاء',
                formatMoneyAmount(amounts[code]?['payables'] ?? 0, code),
              ),
              ('العملاء', '${(amounts[code]?['customers'] ?? 0).toInt()}'),
            ],
          ),
      ],
    );
  }

  /// شريحة إعلانية مدمجة — خلفية بيضاء مع تدرج لوني ناعم بالأخير
  Widget _buildLuxeBannerSlide({
    required Color accentColor,
    required IconData icon,
    required String title,
    required String subtitle,
    required String badge,
    required VoidCallback onTap,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.white,
        borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
        border: Border.all(color: AppColors.borderLight),
      ),
      child: Material(
        color: AppColors.transparent,
        borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
        child: InkWell(
          borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
          onTap: onTap,
          splashColor: accentColor.withValues(alpha: 0.08),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                // أيقونة البنر
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: accentColor.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(
                      AppDecorations.radiusControl,
                    ),
                  ),
                  child: Icon(icon, color: accentColor, size: 19),
                ),
                const SizedBox(width: 10),

                // نصوص الإعلان
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              title,
                              style: const TextStyle(
                                fontSize: AppTypeSize.detail,
                                fontWeight: FontWeight.w700,
                                color: AppColors.textPrimary,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 5,
                              vertical: 1.5,
                            ),
                            decoration: BoxDecoration(
                              color: accentColor.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(
                                AppDecorations.radiusTiny,
                              ),
                            ),
                            child: Text(
                              badge,
                              style: TextStyle(
                                color: accentColor,
                                fontSize: AppTypeSize.caption,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        style: const TextStyle(
                          fontSize: AppTypeSize.caption,
                          color: AppColors.textSecondary,
                          height: 1.2,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                Icon(
                  Icons.arrow_forward_ios_rounded,
                  size: 12,
                  color: accentColor.withValues(alpha: 0.7),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSectionTitle(String title, Color accent) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 20),
    child: Row(
      children: [
        Container(
          width: 3,
          height: 14,
          decoration: BoxDecoration(
            color: accent,
            borderRadius: BorderRadius.circular(AppDecorations.radiusLine),
          ),
        ),
        const SizedBox(width: 8),
        Text(
          title,
          style: AppTypography.titleMedium(
            color: AppColors.textPrimary,
          ).copyWith(fontSize: AppTypeSize.body),
        ),
      ],
    ),
  );

  /// شبكة خدمات مدمجة: أيقونة ونص قصير لكل خدمة، ثلاثة في كل صف.
  Widget _buildServicesGrid(MerchantDashboardState state) {
    final items = [
      ServiceItem(
        label: 'تسجيل دين',
        icon: AppIcons.debt,
        accent: AppColors.debtRed,
        onTap: () => _openCreateEntry(type: 'debt'),
      ),
      ServiceItem(
        label: 'تسجيل سداد',
        icon: AppIcons.payment,
        accent: AppColors.paymentGreen,
        onTap: () => _openCreateEntry(type: 'payment'),
      ),
      ServiceItem(
        label: 'بلاغات السداد',
        icon: AppIcons.receipt,
        accent: AppColors.paymentGreen,
        badge: _waitingNoticesCount > 0 ? '$_waitingNoticesCount' : null,
        onTap: _openPaymentNotices,
      ),
      ServiceItem(
        label: 'عميل جديد',
        icon: AppIcons.customers,
        accent: AppColors.secondary,
        onTap: _openAddCustomer,
      ),
      // The server makes statements for keepers of the books only.
      if (_keepsBooks)
        ServiceItem(
          label: 'كشف حساب',
          icon: AppIcons.statement,
          accent: AppColors.primary,
          onTap: () => _switchTab(1),
        ),
      if (_recordsCash)
        ServiceItem(
          label: 'المصروفات',
          icon: Icons.trending_down_rounded,
          accent: AppColors.warning,
          onTap: _openCashEntries,
        ),
      ServiceItem(
        label: 'النزاعات',
        icon: AppIcons.dispute,
        accent: AppColors.warning,
        badge: state.openDisputesCount > 0
            ? '${state.openDisputesCount}'
            : null,
        onTap: () => Navigator.pushNamed(context, AppRoutes.disputesList),
      ),
      if (_managesStore)
        ServiceItem(
          label: 'طلبات العملاء',
          icon: Icons.forum_outlined,
          accent: AppColors.secondary,
          badge: _openShopRequestsCount > 0 ? '$_openShopRequestsCount' : null,
          onTap: _openShopRequestsInbox,
        ),
    ];
    // Three in a row, or four when that leaves no nearly empty last row.
    return ServiceGrid(columns: items.length > 6 ? 4 : 3, items: items);
  }

  Widget _buildRecentOperationsList() {
    final state = ref.watch(merchantControllerProvider);
    final entries = state.recentEntries;
    final customersById = {
      for (final customer in state.dashboardCustomers) customer.id: customer,
    };

    if (entries.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.all(22),
          decoration: BoxDecoration(
            color: AppColors.white,
            borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
            border: Border.all(color: AppColors.borderLight),
          ),
          child: const Column(
            children: [
              Icon(
                Icons.receipt_long_outlined,
                color: AppColors.textMuted,
                size: 30,
              ),
              SizedBox(height: 8),
              Text(
                'لا توجد عمليات مالية بعد',
                style: TextStyle(
                  color: AppColors.textPrimary,
                  fontWeight: FontWeight.w500,
                ),
              ),
              SizedBox(height: 4),
              Text(
                'ستظهر هنا عمليات الدين والسداد والخصم فور تسجيلها.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: AppColors.textMuted,
                  fontSize: AppTypeSize.caption,
                ),
              ),
            ],
          ),
        ),
      );
    }

    final rows = <Widget>[];
    for (final entry in entries) {
      final customer = customersById[entry.businessCustomerId];
      final isCredit = entry.direction == 'credit';
      final color = AppColors.transactionColor(entry.entryType);
      final symbol = CurrencyCatalog.forCode(entry.currencyCode).symbol;
      final amount = NumberFormat('#,##0.##', 'ar').format(entry.amount);
      final occurred = DateTime.tryParse(entry.occurredAt)?.toLocal();
      final date = occurred == null
          ? entry.occurredAt
          : DateFormat('d MMM، hh:mm a', 'ar').format(occurred);
      final typeLabel = switch (entry.entryType) {
        'debt' => 'دين',
        'payment' => 'سداد',
        'discount' => 'خصم',
        'fee' => 'رسوم',
        'reversal' => 'عكس عملية',
        'opening_balance' => 'رصيد افتتاحي',
        _ => 'عملية مالية',
      };
      final pending = entry.syncStatus != 'synced';
      final details = [
        typeLabel,
        if (entry.description.isNotEmpty) entry.description,
        date,
      ].join(' • ');
      if (rows.isNotEmpty) {
        rows.add(
          const Divider(height: 1, indent: 64, color: AppColors.borderLight),
        );
      }
      rows.add(
        InkWell(
          onTap: customer == null
              ? null
              : () => Navigator.pushNamed(
                  context,
                  AppRoutes.customerLedger,
                  arguments: customer,
                ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            child: Row(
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
                        customer?.localDisplayName ?? 'عميل غير متاح',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTypography.bodyMedium(
                          color: AppColors.textPrimary,
                        ).copyWith(fontWeight: FontWeight.w500, height: 1.3),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        details,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppTypography.bodySmall(
                          color: AppColors.textMuted,
                        ).copyWith(fontSize: AppTypeSize.caption),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      '\u2066${isCredit ? '-' : '+'}$amount\u2069 $symbol',
                      style: AppTypography.financialAmount(
                        color: color,
                        fontSize: AppTypeSize.body,
                      ),
                    ),
                    if (pending) ...[
                      const SizedBox(height: 2),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.cloud_upload_outlined,
                            size: 13,
                            color: AppColors.warning,
                          ),
                          const SizedBox(width: 3),
                          Text(
                            'على الجهاز',
                            style: AppTypography.bodySmall(
                              color: AppColors.warning,
                            ).copyWith(fontSize: AppTypeSize.caption - 1),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: AppColors.white,
        borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
        border: Border.all(color: AppColors.borderLight),
      ),
      child: Material(
        color: AppColors.transparent,
        child: Column(children: rows),
      ),
    );
  }

  // محفوظة لتصميم الشاشة التالي؛ لا تدخل المسار الحالي.
  // ignore: unused_element
  Widget _buildRecentCustomersList() {
    final state = ref.watch(merchantControllerProvider);
    final recentCustomers = state.dashboardCustomers
        .where((c) => !c.isArchived)
        .take(4)
        .toList();

    if (recentCustomers.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
        child: Container(
          padding: const EdgeInsets.all(AppSpace.xl),
          decoration: BoxDecoration(
            color: AppColors.white,
            borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
            border: Border.all(color: AppColors.borderLight),
          ),
          child: Column(
            children: [
              Container(
                padding: const EdgeInsets.all(AppSpace.md),
                decoration: BoxDecoration(
                  color: AppColors.primaryContainer,
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.people_outline_rounded,
                  size: 28,
                  color: AppColors.primary,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                'لا يوجد عملاء مسجلين بعد',
                style: AppTypography.titleSmall(
                  color: AppColors.textPrimary,
                ).copyWith(fontWeight: FontWeight.w500),
              ),
              const SizedBox(height: 4),
              Text(
                'اضغط على «عميل جديد» لبدء توثيق الديون والدفعات فوراً',
                style: AppTypography.bodySmall(color: AppColors.textSecondary),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18),
      child: Column(
        children: recentCustomers.map((customer) {
          final hasDebt = customer.currentBalance > 0;
          final isZero = customer.currentBalance == 0;

          return Container(
            margin: const EdgeInsets.only(bottom: 8),
            decoration: BoxDecoration(
              color: AppColors.white,
              borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
              border: Border.all(color: AppColors.borderLight),
              boxShadow: [
                BoxShadow(
                  color: AppColors.primary.withValues(alpha: 0.02),
                  blurRadius: 6,
                  offset: const Offset(0, 2),
                ),
              ],
            ),
            child: Material(
              color: AppColors.transparent,
              borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
              child: InkWell(
                borderRadius: BorderRadius.circular(
                  AppDecorations.radiusMedium,
                ),
                onTap: () => Navigator.pushNamed(
                  context,
                  AppRoutes.customerLedger,
                  arguments: customer,
                ),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 12,
                  ),
                  child: Row(
                    children: [
                      CircleAvatar(
                        radius: 20,
                        backgroundColor: hasDebt
                            ? AppColors.receivable.withValues(alpha: 0.1)
                            : (isZero
                                  ? AppColors.borderSubtle
                                  : AppColors.payable.withValues(alpha: 0.1)),
                        child: Text(
                          customer.localDisplayName.isNotEmpty
                              ? customer.localDisplayName[0]
                              : 'ع',
                          style: TextStyle(
                            fontSize: AppTypeSize.body,
                            fontWeight: FontWeight.bold,
                            color: hasDebt
                                ? AppColors.receivable
                                : (isZero
                                      ? AppColors.textMuted
                                      : AppColors.payable),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    customer.localDisplayName,
                                    style:
                                        AppTypography.titleSmall(
                                          color: AppColors.textPrimary,
                                        ).copyWith(
                                          fontWeight: FontWeight.w500,
                                          fontSize: AppTypeSize.detail,
                                        ),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                if (customer.linkStatus == 'linked') ...[
                                  const SizedBox(width: 4),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 5,
                                      vertical: 1,
                                    ),
                                    decoration: BoxDecoration(
                                      color: AppColors.primaryLight.withValues(
                                        alpha: 0.1,
                                      ),
                                      borderRadius: BorderRadius.circular(
                                        AppDecorations.radiusTiny,
                                      ),
                                    ),
                                    child: const Text(
                                      'مربوط',
                                      style: TextStyle(
                                        fontSize: AppTypeSize.caption,
                                        color: AppColors.primary,
                                        fontWeight: FontWeight.w500,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            const SizedBox(height: 2),
                            Text(
                              customer.phone != null
                                  ? '\u2066${customer.phone}\u2069'
                                  : 'بدون رقم هاتف',
                              style: AppTypography.bodySmall(
                                color: AppColors.textMuted,
                              ).copyWith(fontSize: AppTypeSize.caption),
                            ),
                          ],
                        ),
                      ),
                      _buildCustomerBalanceBlock(customer, state.currency),
                    ],
                  ),
                ),
              ),
            ),
          ).animate().fadeIn(duration: 200.ms);
        }).toList(),
      ),
    );
  }

  /// ويدجت احترافي لعرض رصيد العميل حسب كل عملة
  Widget _buildCustomerBalanceBlock(
    BusinessCustomerModel customer,
    String defaultCurrency,
  ) {
    final currencyFormatter = NumberFormat('#,##0.##', 'ar');
    final bals = customer.currencyBalances;

    if (bals.isEmpty) {
      final bal = customer.currentBalance;
      final isZero = bal == 0;
      final hasDebt = bal > 0;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Text(
            isZero
                ? 'خالص (0.00)'
                : (hasDebt
                      ? formatMoneyAmount(bal, defaultCurrency)
                      : formatMoneyAmount(bal.abs(), defaultCurrency)),
            style: TextStyle(
              fontSize: AppTypeSize.detail,
              fontWeight: FontWeight.w700,
              color: isZero
                  ? AppColors.settled
                  : (hasDebt ? AppColors.receivable : AppColors.payable),
            ),
          ),
          const SizedBox(height: 2),
          Text(
            isZero
                ? 'لا توجد ذمم'
                : (hasDebt ? 'عليه للتاجر' : 'له دفعة مقدمة'),
            style: TextStyle(
              fontSize: AppTypeSize.caption,
              fontWeight: FontWeight.w500,
              color: isZero
                  ? AppColors.settled
                  : (hasDebt ? AppColors.receivable : AppColors.payable),
            ),
          ),
        ],
      );
    }

    final nonZeroEntries = bals.entries.where((e) => e.value != 0).toList();
    if (nonZeroEntries.isEmpty) {
      return const Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Text(
            'خالص (0.00)',
            style: TextStyle(
              fontSize: AppTypeSize.caption,
              fontWeight: FontWeight.w500,
              color: AppColors.textMuted,
            ),
          ),
          SizedBox(height: 2),
          Text(
            'لا توجد ذمم',
            style: TextStyle(
              fontSize: AppTypeSize.caption,
              color: AppColors.textMuted,
            ),
          ),
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: nonZeroEntries.map((entry) {
        final symbol = CurrencyCatalog.forCode(entry.key).symbol;
        final hasDebt = entry.value > 0;
        return Padding(
          padding: const EdgeInsets.only(bottom: 2),
          child: Text(
            '${hasDebt ? "عليه" : "له"} \u2066${currencyFormatter.format(entry.value.abs())}\u2069 $symbol',
            style: TextStyle(
              fontSize: AppTypeSize.caption,
              fontWeight: FontWeight.w500,
              color: hasDebt ? AppColors.receivable : AppColors.payable,
            ),
          ),
        );
      }).toList(),
    );
  }

  // =============================================
  //  تبويب العملاء (Customers Tab)
  // =============================================
  Widget _buildCustomersTab() {
    final state = ref.watch(merchantControllerProvider);
    final count = state.customers.length;
    return SafeArea(
      bottom: false,
      child: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(top: 14),
              child: HomeSectionTitle(
                'سجل العملاء',
                action: Padding(
                  padding: const EdgeInsetsDirectional.only(end: 8),
                  child: FilledButton.tonalIcon(
                    onPressed: _openAddCustomer,
                    icon: const Icon(Icons.person_add_alt_1_rounded, size: 17),
                    label: const Text('عميل جديد'),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 36),
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      visualDensity: VisualDensity.compact,
                      textStyle: AppTypography.caption().copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
              child: TextField(
                controller: _searchController,
                onChanged: (val) {
                  setState(() {});
                  _searchDebounce?.cancel();
                  _searchDebounce = Timer(
                    const Duration(milliseconds: 300),
                    () {
                      if (mounted) {
                        ref
                            .read(merchantControllerProvider.notifier)
                            .search(val);
                      }
                    },
                  );
                },
                decoration: InputDecoration(
                  hintText: 'ابحث بالاسم أو رقم الجوال',
                  prefixIcon: const Icon(
                    Icons.search_rounded,
                    size: 20,
                    color: AppColors.textSecondary,
                  ),
                  suffixIcon: _searchController.text.isNotEmpty
                      ? IconButton(
                          icon: const Icon(Icons.close_rounded, size: 18),
                          onPressed: () {
                            _searchController.clear();
                            setState(() {});
                            ref
                                .read(merchantControllerProvider.notifier)
                                .search('');
                          },
                        )
                      : null,
                  filled: true,
                  fillColor: AppColors.white,
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(vertical: 11),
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
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsetsDirectional.only(start: 20, end: 12),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      count == 0
                          ? ''
                          : _searchController.text.trim().isEmpty
                          ? '$count${state.hasMoreCustomers ? '+' : ''} عميل'
                          : '$count نتيجة',
                      style: AppTypography.caption(),
                    ),
                  ),
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      textStyle: AppTypography.caption(),
                    ),
                    onPressed: () => ArchivedCustomersScreen.open(context),
                    icon: const Icon(Icons.archive_outlined, size: 16),
                    label: const Text('العملاء المؤرشفون'),
                  ),
                ],
              ),
            ),
          ),
          if (state.customers.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(AppSpace.section),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Container(
                        width: 72,
                        height: 72,
                        decoration: const BoxDecoration(
                          color: AppColors.primaryContainer,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          _searchController.text.trim().isEmpty
                              ? Icons.people_outline_rounded
                              : Icons.search_off_rounded,
                          size: 34,
                          color: AppColors.primary,
                        ),
                      ),
                      const SizedBox(height: 14),
                      Text(
                        _searchController.text.trim().isEmpty
                            ? 'لا يوجد عملاء بعد'
                            : 'لا يوجد عميل مطابق',
                        style: AppTypography.titleSmall(
                          color: AppColors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        _searchController.text.trim().isEmpty
                            ? 'أضف أول عميل لتبدأ تسجيل الديون والدفعات.'
                            : 'جرّب اسمًا آخر أو جزءًا من رقم الجوال.',
                        style: AppTypography.caption(),
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ),
                ),
              ),
            )
          else
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                16,
                6,
                16,
                MuthbatBottomNav.clearanceOf(context) + 8,
              ),
              sliver: SliverList(
                delegate: SliverChildBuilderDelegate(
                  (context, index) {
                    if (index == state.customers.length) {
                      return Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: OutlinedButton(
                          onPressed: () => ref
                              .read(merchantControllerProvider.notifier)
                              .loadMoreCustomers(),
                          child: const Text('تحميل المزيد من العملاء'),
                        ),
                      );
                    }
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: _customerRow(
                        state.customers[index],
                        state.currency,
                      ),
                    );
                  },
                  childCount:
                      state.customers.length + (state.hasMoreCustomers ? 1 : 0),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _customerRow(BusinessCustomerModel customer, String defaultCurrency) {
    void open(String type) => CreateLedgerEntrySheet.open(
      context,
      customer: customer,
      initialType: type,
    );
    return CustomerBalanceRow(
      name: customer.localDisplayName,
      phone: customer.phone,
      balances: customer.currencyBalances.isEmpty
          ? {defaultCurrency: customer.currentBalance}
          : customer.currencyBalances,
      onTap: () => Navigator.pushNamed(
        context,
        AppRoutes.customerLedger,
        arguments: customer,
      ),
      onDebt: () => open('debt'),
      onPayment: () => open('payment'),
      footer: CustomerSyncNotice(customer: customer, compact: true),
    );
  }

  Widget _buildReportsTab() {
    if (_reportsLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_reportsError != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_reportsError!),
            TextButton(
              onPressed: _refreshReports,
              child: const Text('إعادة المحاولة'),
            ),
          ],
        ),
      );
    }
    final state = ref.watch(merchantControllerProvider);
    final currencies = {
      state.currencyCode,
      ...state.supportedCurrencies,
      ...state.ledgerEntries.map((e) => e.currencyCode),
      if (_keepsBooks) ..._cashEntries.map((e) => e.currency),
    }.map((s) => s.toUpperCase()).toSet();
    final currency = currencies.contains(_analyticsCurrency)
        ? _analyticsCurrency!
        : currencies.first;
    final now = DateTime.now();
    final report = PeriodActivity.calculate(
      state.ledgerEntries,
      currency: currency,
      days: _analyticsDays,
      now: now,
    );
    final formatter = NumberFormat('#,##0.##', 'ar');
    // Same money and date style as the ledger: symbol after an isolated number.
    final symbol = CurrencyCatalog.forCode(currency).symbol;
    String amount(int minor) =>
        '\u2066${formatter.format(Money.fromMinorUnits(minor).toDouble())}\u2069 $symbol';
    final date = DateFormat('yyyy/MM/dd', 'ar');
    final ratio = report.paymentRatio;
    final profit = StoreProfit.calculate(
      ledger: state.ledgerEntries,
      cash: _cashEntries,
      currency: currency,
      start: report.start,
      now: now,
      periods: [for (final b in report.buckets) (b.start, b.end)],
    );
    (String, String) bucketLabel(DateTime start, DateTime end) => (
      _analyticsDays == 7
          ? DateFormat('EEEE d/M', 'ar').format(start)
          : _analyticsDays == 365
          ? DateFormat('MMMM yyyy', 'ar').format(start)
          : '${date.format(start)} – ${date.format(end.subtract(const Duration(microseconds: 1)))}',
      _analyticsDays == 7
          ? DateFormat('EEE', 'ar').format(start)
          : _analyticsDays == 365
          ? DateFormat('MMM', 'ar').format(start)
          : DateFormat('d/M').format(start),
    );

    final customerDebts = <BusinessCustomerModel, double>{};
    for (final customer in state.dashboardCustomers.where(
      (c) => !c.isArchived,
    )) {
      final balance = customer.balanceIn(
        currency,
        baseCurrency: state.currencyCode,
      );
      if (balance > 0) customerDebts[customer] = balance;
    }
    final topDebtors = customerDebts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    // The dashboard keeps only a few customers; a report needs all of them.
    Future<void> exportReport() async {
      try {
        final repository = ref.read(merchantRepositoryProvider);
        await repository.requireWholeLedger(state.businessId);
        final customers = await repository.getReportCustomers(
          state.businessId,
          currency: currency,
          baseCurrency: state.currencyCode,
        );
        if (!mounted) return;
        await ReportExportSheet.show(
          context,
          ReportExportData(
            businessName: state.businessName.isEmpty
                ? 'متجري'
                : state.businessName,
            currency: currency,
            days: _analyticsDays,
            now: now,
            ledgerEntries: state.ledgerEntries,
            balances: customers.balances,
            customerNames: customers.names,
            profit: _keepsBooks && !profit.isEmpty ? profit : null,
          ),
        );
      } catch (error) {
        debugPrint('[MerchantHomeScreen] Report export failed: $error');
        if (!mounted) return;
        TopNotice.of(context).showSnackBar(
          SnackBar(
            content: Text(
              error is MerchantApiException
                  ? error.message
                  : 'تعذر تحميل أرصدة العملاء للتقرير. حاول مرة أخرى.',
            ),
            backgroundColor: AppColors.error,
          ),
        );
      }
    }

    return SafeArea(
      bottom: false,
      child: RefreshIndicator(
        onRefresh: _refreshReports,
        child: ListView(
          padding: EdgeInsets.fromLTRB(
            16,
            12,
            16,
            MuthbatBottomNav.clearanceOf(context) + 8,
          ),
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'التحليلات المالية',
                    style: AppTypography.titleLarge(),
                  ),
                ),
                IconButton(
                  tooltip: 'تحديث',
                  style: accountActionStyle,
                  onPressed: _refreshReports,
                  icon: const Icon(Icons.refresh_rounded),
                ),
                const SizedBox(width: 8),
                FilledButton.icon(
                  onPressed: exportReport,
                  style: FilledButton.styleFrom(
                    minimumSize: const Size(0, 42),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                  ),
                  icon: const Icon(Icons.ios_share_rounded, size: 18),
                  label: const Text('تصدير'),
                ),
              ],
            ),
            PartialLedgerNote(businessId: state.businessId),
            const SizedBox(height: 14),
            // Filters: one card, each row labelled.
            Container(
              padding: const EdgeInsets.all(AppSpace.md),
              decoration: BoxDecoration(
                color: AppColors.white,
                borderRadius: AppDecorations.roundedMedium,
                border: Border.all(color: AppColors.borderLight),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('الفترة', style: AppTypography.caption()),
                  const SizedBox(height: 6),
                  SegmentedPills<int>(
                    options: const [(7, 'أسبوع'), (30, 'شهر'), (365, 'سنة')],
                    selected: _analyticsDays,
                    onSelected: (d) => setState(() => _analyticsDays = d),
                  ),
                  if (currencies.length > 1) ...[
                    const SizedBox(height: 12),
                    Text('العملة', style: AppTypography.caption()),
                    const SizedBox(height: 6),
                    SegmentedPills<String>(
                      options: [
                        for (final code in currencies)
                          (code, CurrencyCatalog.forCode(code).name),
                      ],
                      selected: currency,
                      onSelected: (code) =>
                          setState(() => _analyticsCurrency = code),
                    ),
                  ],
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      const Icon(
                        Icons.date_range_outlined,
                        size: 16,
                        color: AppColors.textMuted,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '${date.format(report.start)} – ${date.format(now)}',
                        style: AppTypography.caption(),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            BalanceHeroCarousel(
              key: ValueKey('report-$currency-$_analyticsDays'),
              inset: false,
              title: 'صافي حركة الفترة',
              icon: Icons.insights_outlined,
              pages: [
                BalanceHeroPage(
                  currencyCode: currency,
                  label: 'المدين ناقص الدائن، بما فيه قيود العكس',
                  amount: Money.fromMinorUnits(report.net).toDouble(),
                  stats: [
                    ('القيود', '${report.count}'),
                    (
                      'التحصيل',
                      ratio == null
                          ? '—'
                          : '${NumberFormat('0.#', 'ar').format(ratio)}%',
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 12),
            ReportMetrics([
              (
                'ديون مسجلة',
                amount(report.issued),
                AppIcons.debt,
                AppColors.debtRed,
              ),
              (
                'دفعات مستلمة',
                amount(report.paid),
                AppIcons.payment,
                AppColors.paymentGreen,
              ),
              (
                'خصومات ممنوحة',
                amount(report.discounts),
                Icons.discount_outlined,
                AppColors.warning,
              ),
              (
                'الدفعات مقابل الديون الجديدة',
                ratio == null
                    ? 'لا ديون جديدة'
                    : '${NumberFormat('0.#', 'ar').format(ratio)}%',
                Icons.percent_rounded,
                AppColors.primary,
              ),
            ]),
            const SizedBox(height: 10),
            Text(
              'تستبعد المؤشرات القيود المعكوسة. قد تتجاوز النسبة 100٪ إذا شملت الدفعات ديونًا سابقة.',
              style: AppTypography.caption(),
            ),
            const SizedBox(height: 14),
            // What the store earns and spends is for those who keep its books.
            if (_keepsBooks) ...[
              ProfitSection(
                key: ValueKey('profit-$currency-$_analyticsDays'),
                profit: profit,
                money: amount,
                plain: (v) => formatter.format(v / Money.factor),
                labels: [
                  for (final b in profit.buckets) bucketLabel(b.start, b.end),
                ],
                onOpenEntries: _openCashEntries,
              ),
              const SizedBox(height: 14),
            ],
            AnalyticsCard(
              title: 'حركة المدين والدائن',
              subtitle:
                  'بعملة ${CurrencyCatalog.forCode(currency).name} • تشمل التسويات والعكس',
              child: MovementColumnsChart(
                key: ValueKey('chart-$currency-$_analyticsDays'),
                format: (v) => formatter.format(v / Money.factor),
                rows: [
                  for (final b in report.buckets)
                    (
                      bucketLabel(b.start, b.end).$1,
                      bucketLabel(b.start, b.end).$2,
                      b.debit,
                      b.credit,
                    ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            AnalyticsCard(
              title: 'أعلى العملاء مديونية',
              subtitle: 'الرصيد الحالي مستقل عن نطاق الفترة',
              child: TopDebtorsList(
                items: [
                  for (final item in topDebtors)
                    (
                      item.key.localDisplayName,
                      '\u2066${formatter.format(item.value)}\u2069 $symbol',
                      item.value,
                      () => Navigator.pushNamed(
                        context,
                        AppRoutes.customerLedger,
                        arguments: item.key,
                      ),
                    ),
                ],
              ),
            ),
            if (_keepsBooks) const SizedBox(height: 12),
            if (_keepsBooks)
              AccountOption(
                icon: Icons.account_balance_outlined,
                title: 'المحاسبة المتقدمة وميزان المراجعة',
                subtitle:
                    'ميزان المراجعة، القيود اليومية، القيد اليدوي وإقفال الفترات',
                badge: _planLock(PlanFeature.advancedAccounting),
                onTap: _openAdvancedAccounting,
              ),
          ],
        ),
      ),
    );
  }

  void _openAdvancedAccounting() => openGated(
    context,
    businessId: ref.read(merchantControllerProvider).businessId,
    feature: PlanFeature.advancedAccounting,
    canUpgrade:
        (ref.read(authControllerProvider).businessRole ??
            (ref.read(merchantControllerProvider).isBusinessOwner
                ? 'owner'
                : null)) ==
        'owner',
    onOpen: () => Navigator.pushNamed(context, AppRoutes.advancedAccounting),
  );

  /// The signed-in member's role in this store, as the server grants it.
  String? get _role {
    final role = ref.watch(authControllerProvider).businessRole;
    return role ??
        (ref.watch(merchantControllerProvider).isBusinessOwner
            ? 'owner'
            : null);
  }

  /// Store details, currencies and customer requests: owner or admin.
  bool get _managesStore => const {'owner', 'admin'}.contains(_role);

  /// Advanced accounting and the trial balance: also the accountant.
  bool get _keepsBooks =>
      const {'owner', 'admin', 'accountant'}.contains(_role);

  /// Expenses and cash income: also the cashier, for their own entries.
  bool get _recordsCash => StoreCashRepository.roles.contains(_role);

  static const _roleLabels = {
    'owner': 'المالك',
    'admin': 'مدير',
    'accountant': 'محاسب',
    'cashier': 'أمين صندوق',
    'collector': 'محصّل',
    'viewer': 'مشاهد',
  };

  Widget _buildProfileTab() {
    final state = ref.watch(merchantControllerProvider);
    final auth = ref.watch(authControllerProvider);
    final missing = missingStoreFields(state);
    final manages = _managesStore;
    return SafeArea(
      bottom: false,
      child: ListView(
        padding: EdgeInsets.fromLTRB(
          16,
          14,
          16,
          MuthbatBottomNav.clearanceOf(context) + 8,
        ),
        children: [
          Text('الإعدادات', style: AppTypography.titleLarge()),
          const SizedBox(height: 12),
          AccountIdentity(
            heading: 'حساب التاجر',
            icon: Icons.storefront_outlined,
            badge: _roleLabels[_role] ?? 'عضو فريق',
            title: state.businessName.isEmpty ? 'متجري' : state.businessName,
            // Skip the person's name when it just repeats the store name.
            subtitle: auth.displayName?.trim() == state.businessName.trim()
                ? null
                : auth.displayName,
            phone: auth.phoneNumber,
            avatar: BusinessLogoAvatar(
              name: state.businessName,
              path: state.businessLogoPath,
              preview: state.businessLogoPreview,
            ),
            stats: [
              ('العملاء', '${state.totalCustomerCount}'),
              if (state.supportedCurrencies.isNotEmpty)
                ('العملات', '${state.supportedCurrencies.length}'),
              if (state.businessCity.trim().isNotEmpty)
                ('المدينة', state.businessCity.trim()),
            ],
            editTooltip: 'تعديل بيانات المتجر',
            onEdit: manages
                ? () => Navigator.pushNamed(
                    context,
                    AppRoutes.businessProfileEdit,
                  )
                : null,
          ),
          MyStoreRatingCard(
            businessId: state.businessId,
            shown: _currentTab == 3,
          ),
          const SizedBox(height: 20),
          AccountOptionGroup(
            title: 'المتجر',
            children: [
              if (manages)
                _profileSettingsTile(
                  icon: Icons.store_mall_directory_outlined,
                  title: 'بيانات المتجر',
                  subtitle: missing.isEmpty
                      ? 'الاسم، الموقع، التواصل والشعار'
                      : 'أكمل بيانات متجرك ليراها زبائنك: ${missing.join('، ')}',
                  onTap: () => Navigator.pushNamed(
                    context,
                    AppRoutes.businessProfileEdit,
                  ),
                ),
              if (manages)
                _profileSettingsTile(
                  icon: Icons.currency_exchange_rounded,
                  title: 'العملات',
                  subtitle: state.supportedCurrencies.isEmpty
                      ? 'إعداد العملة المستخدمة في الدفتر'
                      : '${state.supportedCurrencies.length} عملات مفعّلة',
                  onTap: () =>
                      Navigator.pushNamed(context, AppRoutes.currencySettings),
                ),
              if (_role == 'owner')
                _profileSettingsTile(
                  icon: Icons.groups_outlined,
                  title: 'الموظفون',
                  subtitle: 'ادعُ من يعمل معك وحدد دوره وصلاحياته',
                  note: 'الدعوة والتعديل يحتاجان إنترنت',
                  onTap: () => StoreTeamScreen.open(context, state.businessId),
                ),
              if (_recordsCash)
                _profileSettingsTile(
                  icon: Icons.receipt_long_outlined,
                  title: 'المصروفات والدخل',
                  subtitle: _keepsBooks
                      ? 'ما يصرفه المتجر وما يقبضه نقدًا'
                      : 'تسجيل ما صرفته أو قبضته نقدًا',
                  onTap: _openCashEntries,
                ),
              if (_keepsBooks)
                _profileSettingsTile(
                  icon: Icons.account_balance_outlined,
                  title: 'المحاسبة المتقدمة وميزان المراجعة',
                  subtitle: 'دليل الحسابات والقيود وإقفال الفترات',
                  note: AccountOption.opensSaved,
                  badge: _planLock(PlanFeature.advancedAccounting),
                  onTap: _openAdvancedAccounting,
                ),
              // The plan belongs to the owner's account; an admin would only
              // see, and could pay for, a plan of their own.
              if (_role == 'owner')
                _profileSettingsTile(
                  icon: Icons.workspace_premium_outlined,
                  title: 'خطتي',
                  subtitle: 'خطة الاشتراك واستخدام المتجر',
                  note: 'التفعيل والدفع يحتاجان إنترنت',
                  onTap: () => MyPlanScreen.open(
                    context,
                  ).then((_) => _refreshPlanAccess(refresh: true)),
                ),
            ],
          ),
          AccountOptionGroup(
            title: 'العملاء والتنبيهات',
            children: [
              _profileSettingsTile(
                icon: AppIcons.receipt,
                title: 'بلاغات السداد',
                subtitle: 'مراجعة ما أبلغ العملاء عن دفعه',
                note: AccountOption.sendingNeedsInternet,
                onTap: _openPaymentNotices,
              ),
              if (manages)
                _profileSettingsTile(
                  icon: Icons.forum_outlined,
                  title: 'طلبات العملاء والمراسلة',
                  subtitle: 'استعراض طلبات العملاء والرد عليها',
                  note: AccountOption.sendingNeedsInternet,
                  onTap: _openShopRequestsInbox,
                ),
              _profileSettingsTile(
                icon: Icons.schedule_send_outlined,
                title: 'التذكير التلقائي والمواعيد',
                subtitle: 'مواعيد التذكير ومهلة الاعتراضات',
                // Opens even when locked: the screen explains the lock, and
                // dispute alerts there work on every plan.
                badge: _planLock(PlanFeature.automation),
                onTap: () =>
                    Navigator.pushNamed(context, AppRoutes.automationSettings),
              ),
              _profileSettingsTile(
                icon: Icons.notifications_active_outlined,
                title: 'الإشعارات والتنبيهات',
                subtitle: 'اختيار التنبيهات التي تصلك',
                onTap: () => Navigator.of(context).push(
                  AppRoutes.accountPage(
                    builder: (_) =>
                        const NotificationSettingsScreen(workspace: 'merchant'),
                  ),
                ),
              ),
            ],
          ),
          AccountOptionGroup(
            title: 'حسابي والحماية',
            children: [
              _profileSettingsTile(
                icon: Icons.badge_outlined,
                leading: UserAvatarWidget(
                  userId: auth.userId,
                  avatarPath: auth.avatarPath,
                  radius: 19,
                ),
                title: 'الملف الشخصي والصورة',
                subtitle: 'الاسم والمدينة والصورة',
                onTap: () => PersonalProfileSheet.open(
                  context,
                  customerWorkspace: false,
                ),
              ),
              _profileSettingsTile(
                icon: Icons.swap_horiz_rounded,
                title: 'مساحات العمل',
                subtitle: 'التبديل بين حساب التاجر والعميل ودفاترك',
                onTap: () => Navigator.pushNamed(context, AppRoutes.workspaces),
              ),
              _profileSettingsTile(
                icon: Icons.phonelink_lock_outlined,
                title: 'قفل التطبيق والبصمة',
                subtitle: 'إدارة وسائل حماية التطبيق',
                onTap: () =>
                    Navigator.pushNamed(context, AppRoutes.appLockSettings),
              ),
              _profileSettingsTile(
                icon: Icons.lock_reset_rounded,
                title: 'تغيير كلمة المرور',
                subtitle: 'تحديث كلمة مرور حسابك',
                note: AccountOption.needsInternet,
                onTap: () =>
                    Navigator.pushNamed(context, AppRoutes.changePassword),
              ),
            ],
          ),
          AccountOptionGroup(
            title: 'المساعدة',
            children: [
              _profileSettingsTile(
                icon: Icons.support_agent_rounded,
                title: 'التواصل مع الدعم',
                subtitle: 'المساعدة الفنية والاستفسارات',
                onTap: () => openSupportSheet(context),
              ),
              _profileSettingsTile(
                icon: Icons.confirmation_number_outlined,
                title: 'طلبات الدعم وتصدير البيانات',
                subtitle: 'متابعة الردود وتنزيل نسخة من بياناتك',
                note: AccountOption.needsInternet,
                onTap: () => AccountServicesScreen.open(context),
              ),
              _profileSettingsTile(
                icon: Icons.privacy_tip_outlined,
                title: 'سياسة الخصوصية وشروط الاستخدام',
                subtitle: 'حماية البيانات وضوابط استخدام المنصة',
                onTap: () => openLegalAndPrivacySheet(context),
              ),
            ],
          ),
          AccountOptionGroup(
            children: [
              _profileSettingsTile(
                icon: Icons.logout_rounded,
                title: 'تسجيل الخروج',
                subtitle: 'الخروج الآمن من الحساب الحالي',
                onTap: () => confirmAccountSignOut(context, ref),
              ),
              _profileSettingsTile(
                icon: Icons.delete_forever_outlined,
                title: 'حذف الحساب',
                subtitle: 'حذف حسابك وبياناتك نهائيًا',
                note: AccountOption.needsInternet,
                destructive: true,
                onTap: () => confirmAccountDeletion(context, ref),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _profileSettingsTile({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
    bool destructive = false,
    Widget? leading,
    Widget? badge,
    String? note,
  }) => AccountOption(
    icon: icon,
    title: title,
    subtitle: subtitle,
    onTap: onTap,
    destructive: destructive,
    leading: leading,
    badge: badge,
    note: note,
  );
}
