import 'package:muthbat/shared/widgets/account_components.dart';
import 'package:muthbat/shared/widgets/legal_support_sheets.dart';
import 'package:muthbat/shared/widgets/summary_card.dart';
import 'package:muthbat/app/theme/app_decorations.dart';
import 'package:muthbat/app/theme/app_scale.dart';
import '../../../notifications/notifications_screen.dart';
import '../../../auth/presentation/widgets/workspace_switcher.dart';
import '../../data/merchant_repository.dart';
import '../../../auth/presentation/delete_account_flow.dart';
import '../../../auth/presentation/sign_out_flow.dart';
import '../widgets/customer_sync_notice.dart';
import 'package:muthbat/shared/widgets/top_notice.dart';
import 'dart:async';
import 'package:flutter/material.dart';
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
import '../../data/period_activity.dart';
import '../../../../shared/widgets/muthbat_bottom_nav.dart';
import '../../../../shared/widgets/legal_consent_gate.dart';
import '../../../auth/presentation/controllers/auth_controller.dart';
import '../../../auth/presentation/widgets/personal_profile_sheet.dart';
import '../../../support/presentation/account_services_screen.dart';
import '../../../shop_requests/data/shop_request_repository.dart';
import '../../../shop_requests/presentation/shop_requests_screen.dart';
import '../../data/models/business_customer_model.dart';
import '../controllers/merchant_controller.dart';
import '../widgets/create_ledger_entry_sheet.dart';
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
  int _currentCurrencyPage = 0;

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

  @override
  void initState() {
    super.initState();
    _currentTab = widget.initialTab.clamp(0, 3).toInt();
    _bannerController = PageController();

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
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_currentTab == 2) {
        _refreshReports();
      }
      _refreshShopRequestsCount();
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
      final serverBizId = await AppDatabase.instance.getServerId(bizId) ?? bizId;
      final count = await repo.merchantOpenCount(serverBizId);
      if (mounted) setState(() => _openShopRequestsCount = count);
    } catch (_) {
      // Best-effort badge count; offline mode leaves it hidden.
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
      if (mounted && _reportsError != null)
        setState(() => _reportsError = null);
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
  }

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
    final selected = await Navigator.of(context).push<BusinessCustomerModel>(
      MaterialPageRoute<BusinessCustomerModel>(
        builder: (pickerContext) => _CustomerPickerSheet(
          businessId: dashboard.businessId,
          actionTitle: type == 'debt'
              ? 'اختر العميل لتسجيل دين'
              : 'اختر العميل لتسجيل سداد',
          onSelected: (customer) => Navigator.pop(pickerContext, customer),
        ),
      ),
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
    if ((SyncEngine.instance.latestProgress?.deadLetterCount ?? 0) > 0) {
      await Navigator.pushNamed(context, AppRoutes.rejectedOperations);
      return;
    }
    TopNotice.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(content: Text('جارٍ تحديث البيانات ومزامنة الدفتر...')),
      );
    unawaited(SyncEngine.instance.triggerSync());
    await ref
        .read(merchantControllerProvider.notifier)
        .loadDashboard(silent: true);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.backgroundLight,
      body: IndexedStack(
        index: _currentTab,
        children: [
          _buildHomeTab(),
          _buildCustomersTab(),
          _currentTab == 2 ? _buildReportsTab() : const SizedBox.shrink(),
          _buildProfileTab(),
        ],
      ),
      bottomNavigationBar: _buildBottomNav(),
    );
  }

  // =============================================
  //  شريط التنقل السفلي (Bottom Navigation Bar)
  // =============================================
  Widget _buildBottomNav() {
    return MuthbatBottomNav(
      currentIndex: _currentTab,
      items: const [
        MuthbatNavItem(icon: AppIcons.home, label: 'الرئيسية'),
        MuthbatNavItem(icon: AppIcons.customers, label: 'العملاء'),
        MuthbatNavItem(icon: AppIcons.reports, label: 'التقارير'),
        MuthbatNavItem(icon: Icons.settings_outlined, label: 'الإعدادات'),
      ],
      onTap: (index) {
        _switchTab(index);
      },
    );
  }

  // =============================================
  //  تبويب الرئيسية (Home Tab) — التصميم المبتكر الفاخر
  // =============================================
  Widget _buildHomeTab() {
    final state = ref.watch(merchantControllerProvider);
    final authState = ref.watch(authControllerProvider);
    final userName = authState.displayName ?? 'التاجر';

    return RefreshIndicator(
      onRefresh: () => ref.read(merchantControllerProvider.notifier).syncNow(),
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
                            IconButton.filledTonal(
                              tooltip: blocked > 0
                                  ? '$blocked عملية تحتاج مراجعة'
                                  : 'مزامنة الدفتر الآن',
                              onPressed: _runManualSync,
                              style: accountActionStyle,
                              icon: const Icon(
                                Icons.sync_rounded,
                                size: 22,
                                color: AppColors.textSecondary,
                              ),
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

            // --- 4. عنوان قسم العمليات السريعة ---
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(
                children: [
                  Container(
                    width: 4,
                    height: 16,
                    decoration: BoxDecoration(
                      color: AppColors.primary,
                      borderRadius: BorderRadius.circular(
                        AppDecorations.radiusLine,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'العمليات والخدمات',
                    style:
                        AppTypography.titleMedium(
                          color: AppColors.textPrimary,
                        ).copyWith(
                          fontWeight: FontWeight.w700,
                          fontSize: AppTypeSize.body,
                        ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 10),

            // --- 5. الإجراءات المالية الرئيسية (بطاقتي تسجيل دين وتسجيل سداد البارزة) ---
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: Row(
                children: [
                  // بطاقة تسجيل دَين الكبيرة
                  Expanded(
                    child: _buildPrimaryActionCard(
                      title: 'تسجيل دَين',
                      subtitle: 'إضافة قيد ذمة',
                      icon: AppIcons.debt,
                      bgGradient: LinearGradient(
                        begin: Alignment.topRight,
                        colors: [
                          AppColors.debtRed.withValues(alpha: 0.06),
                          AppColors.debtRed.withValues(alpha: 0.04),
                        ],
                      ),
                      borderColor: AppColors.debtRed.withValues(alpha: 0.2),
                      accentColor: AppColors.debtRed,
                      onTap: () => _openCreateEntry(type: 'debt'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  // بطاقة تسجيل سداد الكبيرة
                  Expanded(
                    child: _buildPrimaryActionCard(
                      title: 'تسجيل سداد',
                      subtitle: 'توثيق دفعة مالية',
                      icon: AppIcons.payment,
                      bgGradient: LinearGradient(
                        begin: Alignment.topRight,
                        end: Alignment.bottomLeft,
                        colors: [
                          AppColors.paymentGreen.withValues(alpha: 0.06),
                          AppColors.paymentGreen.withValues(alpha: 0.04),
                        ],
                      ),
                      borderColor: AppColors.paymentGreen.withValues(
                        alpha: 0.2,
                      ),
                      accentColor: AppColors.paymentGreen,
                      onTap: () => _openCreateEntry(type: 'payment'),
                    ),
                  ),
                ],
              ),
            ).animate().fadeIn(delay: 200.ms, duration: 400.ms),

            const SizedBox(height: 10),

            // --- 6. شبكة الأدوات الإدارية الذكية (4 بطاقات 2×2 عصرية) ---
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: Row(
                children: [
                  Expanded(
                    child: _buildSecondaryToolCard(
                      title: 'عميل جديد',
                      subtitle: 'فتح حساب زبون',
                      icon: AppIcons.customers,
                      accentColor: AppColors.secondary,
                      bgColor: AppColors.secondary.withValues(alpha: 0.08),
                      borderColor: AppColors.secondary.withValues(alpha: 0.2),
                      onTap: _openAddCustomer,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _buildSecondaryToolCard(
                      title: 'كشف حساب',
                      subtitle: 'تصدير ومشاركة',
                      icon: AppIcons.statement,
                      accentColor: AppColors.primary,
                      bgColor: AppColors.primary.withValues(alpha: 0.08),
                      borderColor: AppColors.primary.withValues(alpha: 0.2),
                      onTap: () => _switchTab(1),
                    ),
                  ),
                ],
              ),
            ).animate().fadeIn(delay: 250.ms, duration: 400.ms),

            const SizedBox(height: 10),

            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: Row(
                children: [
                  Expanded(
                    child: _buildSecondaryToolCard(
                      title: 'النزاعات والطلبات',
                      subtitle: 'الاعتراضات المباشرة',
                      icon: AppIcons.dispute,
                      accentColor: AppColors.warning,
                      bgColor: AppColors.warningLight,
                      borderColor: AppColors.warning.withValues(alpha: 0.2),
                      badge: state.openDisputesCount > 0
                          ? '${state.openDisputesCount}'
                          : null,
                      onTap: () =>
                          Navigator.pushNamed(context, AppRoutes.disputesList),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _buildSecondaryToolCard(
                      title: 'طلبات العملاء',
                      subtitle: 'الطلبات والمراسلة',
                      icon: Icons.forum_outlined,
                      accentColor: AppColors.secondary,
                      bgColor: AppColors.secondary.withValues(alpha: 0.08),
                      borderColor: AppColors.secondary.withValues(alpha: 0.2),
                      badge: _openShopRequestsCount > 0
                          ? '$_openShopRequestsCount'
                          : null,
                      onTap: _openShopRequestsInbox,
                    ),
                  ),
                ],
              ),
            ).animate().fadeIn(delay: 300.ms, duration: 400.ms),

            const SizedBox(height: 22),

            // --- 7. آخر القيود المالية الفعلية ---
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(
                children: [
                  Container(
                    width: 4,
                    height: 16,
                    decoration: BoxDecoration(
                      color: AppColors.secondary,
                      borderRadius: BorderRadius.circular(
                        AppDecorations.radiusLine,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'العمليات الأخيرة',
                    style:
                        AppTypography.titleMedium(
                          color: AppColors.textPrimary,
                        ).copyWith(
                          fontWeight: FontWeight.w700,
                          fontSize: AppTypeSize.body,
                        ),
                  ),
                  const Spacer(),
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
                          style:
                              AppTypography.bodySmall(
                                color: AppColors.secondary,
                              ).copyWith(
                                fontWeight: FontWeight.w700,
                                fontSize: AppTypeSize.caption,
                              ),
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

            const SizedBox(height: 28),
          ],
        ),
      ),
    );
  }

  /// Select a currency by chip or horizontal swipe.
  Widget _buildMultiCurrencyHeroCarousel(MerchantDashboardState state) {
    final amounts = state.currencyBreakdown;
    final codes = {
      state.currencyCode,
      ...state.supportedCurrencies,
      ...amounts.keys,
    }.where((s) => s.isNotEmpty).toList();
    if (codes.isEmpty) return const SizedBox.shrink();
    final index = _currentCurrencyPage.clamp(0, codes.length - 1).toInt();
    final code = codes[index];
    final balance = amounts[code];
    final format = NumberFormat('#,##0.####', 'ar');
    return SummaryCard(
      margin: const EdgeInsets.symmetric(horizontal: 16),
      child: GestureDetector(
        onHorizontalDragEnd: codes.length < 2
            ? null
            : (details) {
                final speed = details.primaryVelocity ?? 0;
                if (speed.abs() < 100) return;
                setState(
                  () => _currentCurrencyPage = (index + (speed > 0 ? 1 : -1))
                      .clamp(0, codes.length - 1)
                      .toInt(),
                );
              },
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.storefront_outlined,
                  color: AppColors.white,
                  size: 20,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    state.businessName.isEmpty
                        ? 'ملخص المتجر'
                        : state.businessName,
                    style: AppTypography.titleSmall(color: AppColors.white),
                  ),
                ),
                Text(
                  code,
                  style: AppTypography.bodyMedium(color: AppColors.white),
                ),
              ],
            ),
            if (codes.length > 1)
              Wrap(
                spacing: 6,
                children: [
                  for (final c in codes)
                    ChoiceChip(
                      label: Text(c),
                      selected: c == code,
                      onSelected: (_) => setState(
                        () => _currentCurrencyPage = codes.indexOf(c),
                      ),
                    ),
                ],
              ),
            const SizedBox(height: 12),
            Text(
              'إجمالي المستحق لك',
              style: AppTypography.bodySmall(
                color: AppColors.textWhiteSecondary,
              ),
            ),
            Text(
              '${format.format(balance?['receivables'] ?? 0)} $code',
              style: AppTypography.financialAmount(color: AppColors.white),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 16,
              runSpacing: 6,
              children: [
                Text(
                  'أرصدة للعملاء: ${format.format(balance?['payables'] ?? 0)} $code',
                  style: AppTypography.bodySmall(color: AppColors.white),
                ),
                Text(
                  '${(balance?['customers'] ?? 0).toInt()} عميل',
                  style: AppTypography.bodySmall(color: AppColors.white),
                ),
              ],
            ),
          ],
        ),
      ),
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
        gradient: LinearGradient(
          begin: Alignment.centerRight,
          end: Alignment.centerLeft,
          colors: [
            AppColors.white,
            AppColors.white,
            accentColor.withValues(alpha: 0.14),
          ],
        ),
        borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
        border: Border.all(color: AppColors.borderLight, width: 1.1),
        boxShadow: [
          BoxShadow(
            color: AppColors.black.withValues(alpha: 0.025),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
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
                                fontWeight: FontWeight.w700,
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
                  Icons.arrow_back_ios_new_rounded,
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

  /// بطاقة الإجراء المالي الرئيسي البارز (تسجيل دين / سداد)
  Widget _buildPrimaryActionCard({
    required String title,
    required String subtitle,
    required IconData icon,
    required Gradient bgGradient,
    required Color borderColor,
    required Color accentColor,
    required VoidCallback onTap,
  }) {
    return Container(
      decoration: BoxDecoration(
        gradient: bgGradient,
        borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
        border: Border.all(color: borderColor, width: 1.2),
        boxShadow: [
          BoxShadow(
            color: accentColor.withValues(alpha: 0.08),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Material(
        color: AppColors.transparent,
        borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
        child: InkWell(
          borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
          onTap: onTap,
          splashColor: accentColor.withValues(alpha: 0.12),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(7),
                  decoration: BoxDecoration(
                    color: accentColor,
                    borderRadius: BorderRadius.circular(
                      AppDecorations.radiusSmall,
                    ),
                  ),
                  child: Icon(icon, color: AppColors.white, size: 17),
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: AppTypeSize.detail,
                          fontWeight: FontWeight.w700,
                          color: accentColor,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: AppTypeSize.caption,
                          fontWeight: FontWeight.w700,
                          color: accentColor.withValues(alpha: 0.7),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// بطاقة الأداة الإدارية الذكية (عميل، كشف حساب، نزاعات، فريق)
  Widget _buildSecondaryToolCard({
    required String title,
    required String subtitle,
    required IconData icon,
    required Color accentColor,
    required Color bgColor,
    required Color borderColor,
    required VoidCallback onTap,
    String? badge,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.white,
        borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
        border: Border.all(color: AppColors.borderLight, width: 1.1),
        boxShadow: [
          BoxShadow(
            color: AppColors.black.withValues(alpha: 0.02),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Material(
        color: AppColors.transparent,
        borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
        child: InkWell(
          borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
          onTap: onTap,
          splashColor: accentColor.withValues(alpha: 0.08),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            child: Row(
              children: [
                Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(9),
                      decoration: BoxDecoration(
                        color: bgColor,
                        borderRadius: BorderRadius.circular(
                          AppDecorations.radiusControl,
                        ),
                        border: Border.all(color: borderColor),
                      ),
                      child: Icon(icon, color: accentColor, size: 20),
                    ),
                    if (badge != null)
                      Positioned(
                        top: -4,
                        left: -4,
                        child: Container(
                          padding: const EdgeInsets.all(AppSpace.xs),
                          decoration: const BoxDecoration(
                            color: AppColors.debtRed,
                            shape: BoxShape.circle,
                          ),
                          constraints: const BoxConstraints(
                            minWidth: 14,
                            minHeight: 14,
                          ),
                          child: Text(
                            badge,
                            style: const TextStyle(
                              color: AppColors.white,
                              fontSize: AppTypeSize.caption,
                              fontWeight: FontWeight.bold,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        title,
                        style: const TextStyle(
                          fontSize: AppTypeSize.caption,
                          fontWeight: FontWeight.w700,
                          color: AppColors.textPrimary,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        style: const TextStyle(
                          fontSize: AppTypeSize.caption,
                          fontWeight: FontWeight.w400,
                          color: AppColors.textSecondary,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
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
                  fontWeight: FontWeight.w700,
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

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18),
      child: Column(
        children: entries.map((entry) {
          final customer = customersById[entry.businessCustomerId];
          final isCredit = entry.direction == 'credit';
          final color = AppColors.transactionColor(entry.entryType);
          final symbol = CurrencyCatalog.forCode(entry.currencyCode).symbol;
          final amount = NumberFormat('#,##0.##', 'ar').format(entry.amount);
          final occurred = DateTime.tryParse(entry.occurredAt)?.toLocal();
          final date = occurred == null
              ? entry.occurredAt
              : DateFormat('yyyy/MM/dd - HH:mm', 'ar').format(occurred);
          final typeLabel = switch (entry.entryType) {
            'debt' => 'إضافة دين',
            'payment' => 'تسجيل سداد',
            'discount' => 'خصم للعميل',
            'fee' => 'إضافة رسوم',
            'reversal' => 'عكس عملية',
            'opening_balance' => 'رصيد افتتاحي',
            _ => 'عملية مالية',
          };
          final icon = AppIcons.transaction(entry.entryType);
          final pending = entry.syncStatus != 'synced';

          return Container(
            margin: const EdgeInsets.only(bottom: 8),
            decoration: BoxDecoration(
              color: AppColors.white,
              borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
              border: Border.all(color: AppColors.borderLight),
            ),
            child: Material(
              color: AppColors.transparent,
              borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
              child: InkWell(
                borderRadius: BorderRadius.circular(
                  AppDecorations.radiusMedium,
                ),
                onTap: customer == null
                    ? null
                    : () => Navigator.pushNamed(
                        context,
                        AppRoutes.customerLedger,
                        arguments: customer,
                      ),
                child: Padding(
                  padding: const EdgeInsets.all(13),
                  child: Row(
                    children: [
                      Container(
                        width: 42,
                        height: 42,
                        decoration: BoxDecoration(
                          color: color.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(
                            AppDecorations.radiusControl,
                          ),
                        ),
                        child: Icon(icon, color: color, size: 20),
                      ),
                      const SizedBox(width: 11),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    typeLabel,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w700,
                                      color: AppColors.textPrimary,
                                      fontSize: AppTypeSize.detail,
                                    ),
                                  ),
                                ),
                                if (pending)
                                  const Icon(
                                    Icons.cloud_upload_outlined,
                                    size: 15,
                                    color: AppColors.warning,
                                  ),
                              ],
                            ),
                            const SizedBox(height: 3),
                            Text(
                              customer?.localDisplayName ?? 'عميل غير متاح',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: AppColors.textSecondary,
                                fontSize: AppTypeSize.caption,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '${entry.description.isEmpty ? 'بدون تفاصيل' : entry.description} • $date',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: AppColors.textMuted,
                                fontSize: AppTypeSize.caption,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            '${isCredit ? '-' : '+'}$amount $symbol',
                            style: TextStyle(
                              color: color,
                              fontWeight: FontWeight.w700,
                              fontSize: AppTypeSize.detail,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            pending ? 'محفوظة على الجهاز' : 'محفوظة',
                            style: TextStyle(
                              color: AppColors.textMuted,
                              fontSize: AppTypeSize.caption,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        }).toList(),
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
                ).copyWith(fontWeight: FontWeight.w700),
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
                                          fontWeight: FontWeight.w700,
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
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            const SizedBox(height: 2),
                            Text(
                              customer.phone ?? 'بدون رقم هاتف',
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
    final currencyFormatter = NumberFormat('#,##0', 'ar');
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
                      ? '${currencyFormatter.format(bal)} $defaultCurrency'
                      : '${currencyFormatter.format(bal.abs())} $defaultCurrency'),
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
              fontWeight: FontWeight.w700,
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
              fontWeight: FontWeight.w700,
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
            '${hasDebt ? "عليه" : "له"} ${currencyFormatter.format(entry.value.abs())} $symbol',
            style: TextStyle(
              fontSize: AppTypeSize.caption,
              fontWeight: FontWeight.w700,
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

    return SafeArea(
      child: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
              child: Column(
                children: [
                  Row(
                    children: [
                      Text(
                        'سجل العملاء',
                        style: AppTypography.titleMedium(
                          color: AppColors.textPrimary,
                        ).copyWith(fontWeight: FontWeight.w700),
                      ),
                      const Spacer(),
                      FilledButton.icon(
                        onPressed: _openAddCustomer,
                        icon: const Icon(Icons.person_add_rounded, size: 18),
                        label: const Text('عميل جديد'),
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          textStyle: AppTypography.bodySmall().copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    height: 48,
                    child: TextField(
                      controller: _searchController,
                      onChanged: (val) {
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
                        hintText: 'ابحث باسم العميل أو رقم الهاتف...',
                        prefixIcon: const Icon(
                          Icons.search_rounded,
                          color: AppColors.textSecondary,
                        ),
                        suffixIcon: _searchController.text.isNotEmpty
                            ? IconButton(
                                icon: const Icon(Icons.clear_rounded),
                                onPressed: () {
                                  _searchController.clear();
                                  ref
                                      .read(merchantControllerProvider.notifier)
                                      .search('');
                                },
                              )
                            : null,
                        filled: true,
                        fillColor: AppColors.white,
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          vertical: 10,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(
                            AppDecorations.radiusMedium,
                          ),
                          borderSide: const BorderSide(
                            color: AppColors.borderLight,
                          ),
                        ),
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(
                            AppDecorations.radiusMedium,
                          ),
                          borderSide: const BorderSide(
                            color: AppColors.borderLight,
                          ),
                        ),
                      ),
                    ),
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
                        padding: const EdgeInsets.all(AppSpace.xl),
                        decoration: BoxDecoration(
                          color: AppColors.primaryContainer,
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(
                          Icons.people_outline_rounded,
                          size: 48,
                          color: AppColors.primary,
                        ),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        'لا يوجد عملاء مسجلين بعد',
                        style: AppTypography.titleMedium(
                          color: AppColors.textPrimary,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'اضغط على زر «عميل جديد» لبدء التسجيل',
                        style: AppTypography.bodySmall(
                          color: AppColors.textSecondary,
                        ),
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ),
                ),
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(14, 8, 14, 80),
              sliver: SliverList(
                delegate: SliverChildBuilderDelegate(
                  (context, index) {
                    if (index == state.customers.length) {
                      return Padding(
                        padding: const EdgeInsets.all(AppSpace.lg),
                        child: OutlinedButton(
                          onPressed: () => ref
                              .read(merchantControllerProvider.notifier)
                              .loadMoreCustomers(),
                          child: const Text('تحميل المزيد من العملاء'),
                        ),
                      );
                    }
                    final customer = state.customers[index];
                    final hasDebt = customer.currentBalance > 0;
                    final isZero = customer.currentBalance == 0;

                    return Container(
                      margin: const EdgeInsets.only(bottom: 9),
                      decoration: BoxDecoration(
                        color: AppColors.surfaceLight,
                        borderRadius: BorderRadius.circular(
                          AppDecorations.radiusMedium,
                        ),
                        border: Border.all(
                          color: hasDebt
                              ? AppColors.receivable.withValues(alpha: 0.18)
                              : AppColors.borderLight,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: AppColors.black.withValues(alpha: 0.025),
                            blurRadius: 8,
                            offset: const Offset(0, 2),
                          ),
                        ],
                      ),
                      child: Material(
                        color: AppColors.transparent,
                        borderRadius: BorderRadius.circular(
                          AppDecorations.radiusMedium,
                        ),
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
                            padding: const EdgeInsets.fromLTRB(11, 10, 10, 10),
                            child: Row(
                              children: [
                                CircleAvatar(
                                  radius: 21,
                                  backgroundColor: hasDebt
                                      ? AppColors.receivable.withValues(
                                          alpha: 0.1,
                                        )
                                      : (isZero
                                            ? AppColors.borderSubtle
                                            : AppColors.payable.withValues(
                                                alpha: 0.1,
                                              )),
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
                                                ? AppColors.textSecondary
                                                : AppColors.payable),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        customer.localDisplayName,
                                        style:
                                            AppTypography.titleSmall(
                                              color: AppColors.textPrimary,
                                            ).copyWith(
                                              fontSize: AppTypeSize.detail,
                                              fontWeight: FontWeight.w700,
                                            ),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      CustomerSyncNotice(
                                        customer: customer,
                                        compact: true,
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        customer.phone ?? 'بدون رقم هاتف',
                                        style:
                                            AppTypography.bodySmall(
                                              color: AppColors.textSecondary,
                                            ).copyWith(
                                              fontSize: AppTypeSize.caption,
                                            ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Column(
                                  crossAxisAlignment: CrossAxisAlignment.end,
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 5,
                                      ),
                                      decoration: BoxDecoration(
                                        color: hasDebt
                                            ? AppColors.receivable.withValues(
                                                alpha: 0.06,
                                              )
                                            : (isZero
                                                  ? AppColors.backgroundLight
                                                  : AppColors.payable
                                                        .withValues(
                                                          alpha: 0.06,
                                                        )),
                                        borderRadius: BorderRadius.circular(
                                          AppDecorations.radiusControl,
                                        ),
                                      ),
                                      child: _buildCustomerBalanceBlock(
                                        customer,
                                        state.currency,
                                      ),
                                    ),
                                    const SizedBox(height: 5),
                                    Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        GestureDetector(
                                          onTap: () {
                                            CreateLedgerEntrySheet.open(
                                              context,
                                              customer: customer,
                                              initialType: 'debt',
                                            );
                                          },
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 8,
                                              vertical: 4,
                                            ),
                                            decoration: BoxDecoration(
                                              color: AppColors.debtRed
                                                  .withValues(alpha: 0.08),
                                              borderRadius:
                                                  BorderRadius.circular(
                                                    AppDecorations.radiusSmall,
                                                  ),
                                            ),
                                            child: const Text(
                                              'دين +',
                                              style: TextStyle(
                                                fontSize: AppTypeSize.caption,
                                                color: AppColors.debtRed,
                                                fontWeight: FontWeight.bold,
                                              ),
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 4),
                                        GestureDetector(
                                          onTap: () {
                                            CreateLedgerEntrySheet.open(
                                              context,
                                              customer: customer,
                                              initialType: 'payment',
                                            );
                                          },
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 8,
                                              vertical: 4,
                                            ),
                                            decoration: BoxDecoration(
                                              color: AppColors.paymentGreen
                                                  .withValues(alpha: 0.08),
                                              borderRadius:
                                                  BorderRadius.circular(
                                                    AppDecorations.radiusSmall,
                                                  ),
                                            ),
                                            child: const Text(
                                              'سداد -',
                                              style: TextStyle(
                                                fontSize: AppTypeSize.caption,
                                                color: AppColors.paymentGreen,
                                                fontWeight: FontWeight.bold,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                                const SizedBox(width: 2),
                                const Icon(
                                  Icons.chevron_left_rounded,
                                  size: 18,
                                  color: AppColors.textMuted,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ).animate().fadeIn(duration: 200.ms);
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
    final formatter = NumberFormat('#,##0.####', 'ar');
    String amount(int minor) =>
        '${formatter.format(Money.fromMinorUnits(minor).toDouble())} $currency';
    final date = DateFormat('dd/MM/yyyy', 'ar');
    final ratio = report.paymentRatio;

    final symbol = currency;
    final customerDebts = <BusinessCustomerModel, double>{};
    for (final customer in state.dashboardCustomers.where(
      (c) => !c.isArchived,
    )) {
      final balance =
          customer.currencyBalances[currency] ??
          (currency == state.currencyCode ? customer.currentBalance : 0.0);
      if (balance > 0) customerDebts[customer] = balance;
    }
    final topDebtors = customerDebts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    return SafeArea(
      child: RefreshIndicator(
        onRefresh: _refreshReports,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 90),
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'التحليلات المالية',
                        style: AppTypography.titleLarge(),
                      ),
                      Text(
                        '${date.format(report.start)} – ${date.format(now)}',
                        style: AppTypography.bodySmall(),
                      ),
                    ],
                  ),
                ),
                IconButton.filledTonal(
                  tooltip: 'تحديث',
                  onPressed: _refreshReports,
                  icon: const Icon(Icons.refresh_rounded),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final d in [7, 30, 365])
                  ChoiceChip(
                    showCheckmark: false,
                    label: Text(
                      d == 7
                          ? '7 أيام'
                          : d == 30
                          ? '30 يومًا'
                          : '365 يومًا',
                    ),
                    selected: _analyticsDays == d,
                    onSelected: (_) => setState(() => _analyticsDays = d),
                  ),
              ],
            ),
            if (currencies.length > 1)
              Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  for (final code in currencies)
                    ChoiceChip(
                      label: Text(code),
                      selected: currency == code,
                      onSelected: (_) =>
                          setState(() => _analyticsCurrency = code),
                    ),
                ],
              ),
            const SizedBox(height: 12),
            SummaryCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'صافي حركة الفترة',
                    style: AppTypography.bodyMedium(
                      color: AppColors.textWhiteSecondary,
                    ),
                  ),
                  Text(
                    amount(report.net),
                    style: AppTypography.financialAmount(
                      color: AppColors.white,
                    ),
                  ),
                  Text(
                    '${report.count} قيدًا • المدين ناقص الدائن، بما فيه قيود العكس',
                    style: AppTypography.bodySmall(
                      color: AppColors.textWhiteSecondary,
                    ),
                  ),
                ],
              ),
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
            _analyticsCard(
              title: 'حركة المدين والدائن',
              subtitle: 'المبالغ بالعملة $currency • تشمل التسويات والعكس',
              child: MovementChart(
                labels: ('مدين', 'دائن'),
                format: (v) => formatter.format(v / Money.factor),
                rows: [
                  for (final b in report.buckets)
                    (
                      _analyticsDays == 7
                          ? DateFormat('EEE d/M', 'ar').format(b.start)
                          : '${date.format(b.start)} – ${date.format(b.end.subtract(const Duration(microseconds: 1)))}',
                      b.debit,
                      b.credit,
                    ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            _analyticsCard(
              title: 'أعلى العملاء مديونية',
              subtitle: 'الرصيد الحالي مستقل عن نطاق الفترة',
              child: topDebtors.isEmpty
                  ? const Padding(
                      padding: EdgeInsets.symmetric(vertical: 18),
                      child: Center(
                        child: Text('لا توجد أرصدة مدينة بهذه العملة'),
                      ),
                    )
                  : Column(
                      children: topDebtors.take(5).map((item) {
                        final maxDebt = topDebtors.first.value;
                        return InkWell(
                          onTap: () => Navigator.pushNamed(
                            context,
                            AppRoutes.customerLedger,
                            arguments: item.key,
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Column(
                              children: [
                                Align(
                                  alignment: AlignmentDirectional.centerStart,
                                  child: Wrap(
                                    spacing: 12,
                                    runSpacing: 4,
                                    children: [
                                      Text(
                                        item.key.localDisplayName,
                                        style: AppTypography.titleSmall(),
                                      ),
                                      Text(
                                        '${formatter.format(item.value)} $symbol',
                                        style: AppTypography.titleSmall(
                                          color: AppColors.debtRed,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(height: 5),
                                LinearProgressIndicator(
                                  value: maxDebt == 0
                                      ? 0
                                      : item.value / maxDebt,
                                  minHeight: 5,
                                  color: AppColors.debtRed,
                                  backgroundColor: AppColors.debtRed.withValues(
                                    alpha: 0.08,
                                  ),
                                  borderRadius: BorderRadius.circular(
                                    AppDecorations.radiusTiny,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      }).toList(),
                    ),
            ),
            const SizedBox(height: 12),
            AccountOption(
              icon: Icons.account_balance_outlined,
              title: 'المحاسبة المتقدمة وميزان المراجعة',
              subtitle: 'ميزان المراجعة، القيود اليومية، القيد اليدوي وإقفال الفترات',
              onTap: () =>
                  Navigator.pushNamed(context, AppRoutes.advancedAccounting),
            ),
          ],
        ),
      ),
    );
  }

  Widget _analyticsCard({
    required String title,
    required String subtitle,
    required Widget child,
  }) => Container(
    padding: const EdgeInsets.all(AppSpace.lg),
    decoration: BoxDecoration(
      color: AppColors.white,
      borderRadius: AppDecorations.roundedMedium,
      border: Border.all(color: AppColors.borderLight),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(
            color: AppColors.textPrimary,
            fontWeight: FontWeight.w700,
            fontSize: AppTypeSize.label,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          subtitle,
          style: const TextStyle(
            color: AppColors.textMuted,
            fontSize: AppTypeSize.caption,
          ),
        ),
        const SizedBox(height: 14),
        child,
      ],
    ),
  );

  Widget _buildProfileTab() {
    final state = ref.watch(merchantControllerProvider);
    final auth = ref.watch(authControllerProvider);
    final isOwner = state.isBusinessOwner;
    return SafeArea(
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 28),
        children: [
          Text('الإعدادات', style: AppTypography.titleLarge()),
          const SizedBox(height: 12),
          AccountIdentity(
            title: state.businessName.isEmpty ? 'متجري' : state.businessName,
            role:
                '${auth.displayName ?? 'التاجر'} • ${isOwner ? 'المالك' : 'عضو فريق'}',
            phone: auth.phoneNumber,
            avatar: BusinessLogoAvatar(
              name: state.businessName,
              path: state.businessLogoPath,
              preview: state.businessLogoPreview,
              size: 46,
            ),
          ),
          const SizedBox(height: 16),
          _profileSettingsGroup(
            title: 'إدارة المتجر',
            children: [
              if (isOwner)
                _profileSettingsTile(
                  icon: Icons.store_mall_directory_outlined,
                  title: 'بيانات المتجر',
                  subtitle: 'الاسم، الموقع، التواصل والشعار',
                  onTap: () => Navigator.pushNamed(
                    context,
                    AppRoutes.businessProfileEdit,
                  ),
                ),
              if (isOwner)
                _profileSettingsTile(
                  icon: Icons.currency_exchange_rounded,
                  title: 'العملات',
                  subtitle: state.supportedCurrencies.isEmpty
                      ? 'إعداد العملة المستخدمة في الدفتر'
                      : '${state.supportedCurrencies.length} عملات مفعّلة',
                  onTap: () =>
                      Navigator.pushNamed(context, AppRoutes.currencySettings),
                ),
              _profileSettingsTile(
                icon: Icons.forum_outlined,
                title: 'طلبات العملاء والمراسلة',
                subtitle: 'استعراض طلبات العملاء والرد عليها',
                onTap: _openShopRequestsInbox,
              ),
              _profileSettingsTile(
                icon: Icons.schedule_send_outlined,
                title: 'التذكير التلقائي والمواعيد',
                subtitle: 'تذكيرات الاستحقاق والتأخير ومهلة الاعتراضات',
                onTap: () =>
                    Navigator.pushNamed(context, AppRoutes.automationSettings),
              ),
              _profileSettingsTile(
                icon: Icons.account_balance_outlined,
                title: 'المحاسبة المتقدمة وميزان المراجعة',
                subtitle: 'دليل الحسابات، القيود اليومية، وإقفال الفترات',
                onTap: () =>
                    Navigator.pushNamed(context, AppRoutes.advancedAccounting),
              ),
              _profileSettingsTile(
                icon: Icons.notifications_active_outlined,
                title: 'الإشعارات والتنبيهات',
                subtitle: 'اختيار التنبيهات التي تصلك',
                onTap: () => Navigator.of(context).push(
                  AppRoutes.accountPage(
                    builder: (_) => const NotificationSettingsScreen(),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _profileSettingsGroup(
            title: 'الحساب والحماية',
            children: [
              _profileSettingsTile(
                icon: Icons.badge_outlined,
                title: 'الملف الشخصي والصورة',
                subtitle: 'تعديل اسمك الشخصي والمدينة والصورة الرمزية',
                onTap: () =>
                    PersonalProfileSheet.open(context, customerWorkspace: false),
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
                subtitle: 'تحديث بيانات الدخول للحساب',
                onTap: () =>
                    Navigator.pushNamed(context, AppRoutes.resetPassword),
              ),
              _profileSettingsTile(
                icon: Icons.swap_horiz_rounded,
                title: 'مساحات العمل',
                subtitle: 'التبديل بين حساب التاجر والعميل ودفاترك',
                onTap: () => Navigator.pushNamed(context, AppRoutes.workspaces),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _profileSettingsGroup(
            title: 'الدعم والمعلومات القانونية',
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
                subtitle: 'إرسال تذكرة دعم أو طلب تصدير بياناتك ومتابعة الرد',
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
          const SizedBox(height: 12),
          _profileSettingsGroup(
            title: 'الحساب',
            children: [
              _profileSettingsTile(
                icon: Icons.logout_rounded,
                title: 'تسجيل الخروج',
                subtitle: 'الخروج الآمن من الحساب الحالي',
                destructive: true,
                onTap: () => confirmAccountSignOut(context, ref),
              ),
              _profileSettingsTile(
                icon: Icons.delete_forever_outlined,
                title: 'حذف الحساب',
                subtitle: 'حذف حسابك وبياناتك نهائيًا',
                destructive: true,
                onTap: () => confirmAccountDeletion(context, ref),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _profileSettingsGroup({
    required String title,
    required List<Widget> children,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(4, 0, 4, 8),
          child: Row(
            children: [
              Container(
                width: 4,
                height: 16,
                decoration: BoxDecoration(
                  color: AppColors.primary,
                  borderRadius: BorderRadius.circular(
                    AppDecorations.radiusTiny,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                title,
                style: AppTypography.titleSmall(
                  color: AppColors.textPrimary,
                ).copyWith(fontWeight: FontWeight.w700),
              ),
            ],
          ),
        ),
        ...children,
      ],
    );
  }

  Widget _profileSettingsTile({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
    bool destructive = false,
  }) => AccountOption(
    icon: icon,
    title: title,
    subtitle: subtitle,
    onTap: onTap,
    destructive: destructive,
  );
}

/// ورقة اختيار العميل التفاعلية عند تسجيل دين أو سداد
class _CustomerPickerSheet extends StatefulWidget {
  final String businessId;
  final String actionTitle;
  final ValueChanged<BusinessCustomerModel> onSelected;

  const _CustomerPickerSheet({
    required this.businessId,
    required this.actionTitle,
    required this.onSelected,
  });

  @override
  State<_CustomerPickerSheet> createState() => _CustomerPickerSheetState();
}

class _CustomerPickerSheetState extends State<_CustomerPickerSheet> {
  String _filter = '';
  List<BusinessCustomerModel> _customers = [];
  bool _more = false, _loading = false;
  String? _error;
  Timer? _debounce;
  int _generation = 0;
  @override
  void initState() {
    super.initState();
    _load(reset: true);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  Future<void> _load({bool reset = false}) async {
    if (_loading && !reset) return;
    final generation = reset ? ++_generation : _generation;
    setState(() {
      _loading = true;
      _error = null;
      if (reset) _customers = [];
    });
    try {
      final page = await MerchantRepository().getCustomers(
        widget.businessId,
        searchQuery: _filter,
        limit: 51,
        offset: reset ? 0 : _customers.length,
      );
      if (!mounted || generation != _generation) return;
      setState(() {
        _customers = reset
            ? page.take(50).toList()
            : [..._customers, ...page.take(50)];
        _more = page.length > 50;
        _loading = false;
      });
    } catch (e) {
      if (mounted && generation == _generation) {
        setState(() {
          _loading = false;
          _error = 'تعذر تحميل العملاء. اضغط لإعادة المحاولة';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _customers;
    return Scaffold(
      backgroundColor: AppColors.backgroundLight,
      appBar: AppBar(
        title: const Text('اختيار العميل'),
        backgroundColor: AppColors.backgroundLight,
        foregroundColor: AppColors.textPrimary,
        elevation: 0,
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    widget.actionTitle,
                    style: AppTypography.titleMedium(
                      color: AppColors.textPrimary,
                    ).copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close_rounded),
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 10),
            child: TextField(
              onChanged: (val) {
                _filter = val;
                _debounce?.cancel();
                _debounce = Timer(
                  const Duration(milliseconds: 300),
                  () => _load(reset: true),
                );
              },
              decoration: InputDecoration(
                hintText: 'ابحث باسم العميل...',
                prefixIcon: const Icon(Icons.search_rounded, size: 20),
                filled: true,
                fillColor: AppColors.backgroundLight,
                contentPadding: const EdgeInsets.symmetric(vertical: 10),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(
                    AppDecorations.radiusControl,
                  ),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              itemCount:
                  filtered.length +
                  (_more || _loading || _error != null ? 1 : 0),
              separatorBuilder: (_, _) => const Divider(height: 1, indent: 60),
              itemBuilder: (ctx, idx) {
                if (idx == filtered.length) {
                  return _loading
                      ? const Center(child: CircularProgressIndicator())
                      : TextButton(
                          onPressed: () => _load(),
                          child: Text(_error ?? 'تحميل المزيد'),
                        );
                }
                final customer = filtered[idx];
                return ListTile(
                  leading: CircleAvatar(
                    backgroundColor: AppColors.primaryContainer,
                    child: Text(
                      customer.localDisplayName.isNotEmpty
                          ? customer.localDisplayName[0]
                          : 'ع',
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        color: AppColors.primary,
                      ),
                    ),
                  ),
                  title: Text(
                    customer.localDisplayName,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: Text(
                    customer.phone ?? 'بدون رقم',
                    style: const TextStyle(
                      fontSize: AppTypeSize.caption,
                      color: AppColors.textMuted,
                    ),
                  ),
                  trailing: const Icon(
                    Icons.arrow_forward_ios_rounded,
                    size: 14,
                    color: AppColors.textMuted,
                  ),
                  onTap: () => widget.onSelected(customer),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
