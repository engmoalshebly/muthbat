import '../../../../core/formatting/arabic_elapsed.dart';
import 'package:muthbat/shared/widgets/account_components.dart';
import '../../../../shared/widgets/home_components.dart';
import 'package:muthbat/shared/widgets/empty_state.dart';
import 'package:muthbat/core/formatting/date_display.dart';
import 'package:muthbat/shared/widgets/legal_support_sheets.dart';
import 'package:muthbat/app/theme/app_decorations.dart';
import 'package:muthbat/app/theme/app_scale.dart';
import '../../../auth/presentation/delete_account_flow.dart';
import '../../../auth/presentation/sign_out_flow.dart';

import '../../../notifications/notifications_screen.dart';
import 'package:muthbat/shared/widgets/top_notice.dart';
import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:muthbat/core/security/cloud_session.dart';
import 'package:muthbat/shared/widgets/offline_note.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import '../../../../app/router/app_routes.dart';
import '../../../../app/theme/app_colors.dart';
import '../../../../app/theme/app_icons.dart';
import '../../../../app/theme/app_typography.dart';
import '../../../auth/presentation/widgets/workspace_switcher.dart';
import '../../../../shared/widgets/muthbat_bottom_nav.dart';
import '../../../assistant/assistant_controller.dart';
import '../../../assistant/data/assistant_channel.dart';
import '../../../assistant/presentation/assistant_mark.dart';
import '../../../assistant/presentation/assistant_view.dart';
import '../../../../core/finance/currency_info.dart';
import '../../../../core/sync/sync_engine.dart';
import '../../../../core/config/env.dart';
import '../../../../core/config/supabase_config.dart';
import '../../../../core/services/user_avatar_service.dart';
import '../../../../shared/widgets/legal_consent_gate.dart';
import '../../../auth/presentation/controllers/auth_controller.dart';
import '../../../auth/presentation/widgets/personal_profile_sheet.dart';
import '../../../support/presentation/account_services_screen.dart';
import '../../data/models/customer_summary_model.dart';
import '../controllers/customer_controller.dart';
import 'customer_account_ledger_screen.dart';
import 'customer_balance_overview.dart';
import '../widgets/customer_offline_coverage.dart';
import '../widgets/customer_dispute_button.dart';
import 'customer_entry_details_screen.dart';
import 'customer_disputes_screen.dart';
import '../../../shop_requests/presentation/shop_requests_screen.dart';

/// شاشة العميل الرئيسية — بيانات حقيقية من الخادم (customer_business_summary /
/// customer_link_requests / ledger_timeline) بلا أي أرقام وهمية.
class CustomerHomeScreen extends ConsumerStatefulWidget {
  const CustomerHomeScreen({super.key, this.initialTab = 0});

  /// 0 home, 1 shops, 2 entries, 3 settings.
  final int initialTab;

  @override
  ConsumerState<CustomerHomeScreen> createState() => _CustomerHomeScreenState();
}

class _CustomerHomeScreenState extends ConsumerState<CustomerHomeScreen>
    with WidgetsBindingObserver {
  final Set<String> _busyActions = {};
  String _businessSearch = '';
  late int _selectedTab = widget.initialTab;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _prepareAndLoadCustomerWorkspace();
    });
  }

  Future<void> _prepareAndLoadCustomerWorkspace() async {
    try {
      await ref
          .read(authControllerProvider.notifier)
          .prepareCustomerWorkspace();
    } catch (error) {
      debugPrint('[CustomerHomeScreen] workspace preparation failed: ');
    }
    if (!mounted) return;
    await ref.read(customerControllerProvider.notifier).load(force: true);
    if (!mounted || !SupabaseConfig.cloudReady) return;
    final auth = ref.read(authControllerProvider);
    if (auth.status == AuthStatus.authenticated && auth.userId != null) {
      unawaited(checkAndPromptLegalConsent(context, userId: auth.userId!));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted) {
      ref.read(customerControllerProvider.notifier).refreshIfIdle();
    }
  }

  String _relativeTime(String? iso) {
    if (iso == null || iso.isEmpty) return 'لا توجد عمليات بعد';
    final dt = DateTime.tryParse(iso)?.toLocal();
    if (dt == null) return '';
    final diff = DateTime.now().difference(dt);
    if (diff.inDays < 30) return arabicSince(diff);
    return DateFormat('yyyy/MM/dd').format(dt);
  }

  Future<void> _respondLinkRequest(
    CustomerLinkRequestModel request,
    bool accept,
  ) async {
    if (_busyActions.contains(request.id)) return;
    setState(() => _busyActions.add(request.id));

    final success = await ref
        .read(customerControllerProvider.notifier)
        .respondToLinkRequest(request.id, accept);

    if (mounted) {
      setState(() => _busyActions.remove(request.id));
      final error = ref.read(customerControllerProvider).errorMessage;
      TopNotice.of(context).showSnackBar(
        SnackBar(
          content: Text(
            success
                ? 'حُفظ ردك على طلب الربط. راجع حالة الإرسال؛ الحفظ المحلي لا يعني اكتمال الربط.'
                : (error ?? 'تعذر تنفيذ العملية — حاول مرة أخرى'),
          ),
          backgroundColor: success ? AppColors.success : AppColors.error,
          behavior: SnackBarBehavior.floating,
        ),
      );
      if (success || error != null) {
        ref.read(customerControllerProvider.notifier).clearError();
      }
    }
  }

  Future<void> _openDispute(CustomerPendingEntry entry) async {
    if (_busyActions.contains(entry.id)) return;
    setState(() => _busyActions.add(entry.id));
    await presentCustomerDispute(
      context,
      ref,
      entryId: entry.id,
      ownerId: ref.read(authControllerProvider).userId,
      entry: entry.toMap(),
    );
    if (!mounted) return;
    setState(() => _busyActions.remove(entry.id));
    await ref.read(customerControllerProvider.notifier).restoreLocal();
  }

  void _openEntry(CustomerPendingEntry entry) {
    final state = ref.read(customerControllerProvider);
    final owner = ref.read(authControllerProvider).userId;
    final summary = state.summaries
        .where(
          (s) =>
              s.businessCustomerId == entry.businessCustomerId &&
              s.currencyCode == entry.currencyCode,
        )
        .firstOrNull;
    Navigator.of(context).push(
      AppRoutes.accountPage(
        builder: (_) => CustomerEntryDetailsScreen(
          businessName: summary?.businessName ?? 'المحل',
          entry: {...entry.toMap(), 'dispute_status': 'none'},
          ownerId: owner,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final authState = ref.watch(authControllerProvider);
    final state = ref.watch(customerControllerProvider);
    // The customer workspace shows the customer name, which the profile
    // sheet edits; the personal name belongs to the merchant workspace.
    final userName = authState.effectiveCustomerName;

    return Scaffold(
      backgroundColor: AppColors.backgroundLight,
      extendBody: true,
      bottomNavigationBar: MuthbatBottomNav(
        currentIndex: _selectedTab,
        onTap: (tab) => setState(() => _selectedTab = tab),
        items: const [
          MuthbatNavItem(
            icon: Icons.home_outlined,
            selectedIcon: AppIcons.home,
            label: 'الرئيسية',
          ),
          MuthbatNavItem(
            icon: AppIcons.store,
            selectedIcon: Icons.storefront_rounded,
            label: 'بقالاتي',
          ),
          MuthbatNavItem(
            icon: AppIcons.receipt,
            selectedIcon: Icons.receipt_long_rounded,
            label: 'القيود',
          ),
          MuthbatNavItem(
            icon: AppIcons.settings,
            selectedIcon: Icons.settings_rounded,
            label: 'الإعدادات',
          ),
        ],
        action: ref.watch(assistantChannelProvider) == null
            ? null
            : MuthbatNavAction(
                label: 'المساعد',
                emblem: const AssistantMark(),
                badge: ref.watch(assistantProvider.select((s) => s.unread)),
                onTap: () => Navigator.pushNamed(
                  context,
                  AppRoutes.assistant,
                  arguments: AssistantAudience.customer,
                ),
              ),
      ),
      appBar: AppBar(
        automaticallyImplyLeading: false,
        toolbarHeight: 20 + MediaQuery.textScalerOf(context).scale(38),
        backgroundColor: AppColors.backgroundLight,
        foregroundColor: AppColors.textPrimary,
        elevation: 0,
        centerTitle: false,
        titleSpacing: 16,
        title: WorkspaceSwitcherButton(currentKind: 'customer', name: userName),

        actions: [
          const NotificationBell(workspace: 'customer'),
          const SizedBox(width: 6),
          PopupMenuButton<String>(
            style: accountActionStyle,
            tooltip: 'إعدادات الحساب',
            icon: const Icon(Icons.more_vert_rounded),
            onSelected: (value) {
              if (value == 'workspaces') {
                Navigator.pushNamed(context, AppRoutes.workspaces);
              }
              if (value == 'lock') {
                Navigator.pushNamed(context, AppRoutes.appLockSettings);
              }
              if (value == 'logout') {
                confirmAccountSignOut(context, ref);
              }
            },
            itemBuilder: (_) => [
              const PopupMenuItem(
                value: 'workspaces',
                child: Text('مساحات العمل'),
              ),
              PopupMenuItem(
                value: 'lock',
                child: ListTile(
                  leading: Icon(Icons.phonelink_lock_outlined),
                  title: Text('قفل التطبيق'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
              PopupMenuItem(
                value: 'logout',
                child: ListTile(
                  leading: Icon(Icons.logout_rounded),
                  title: Text('تسجيل الخروج'),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
            ],
          ),
          const SizedBox(width: 10),
        ],
      ),
      body: Column(
        children: [
          if (_selectedTab == 0)
            Container(
              // Status chips sit at the start, under the greeting.
              alignment: AlignmentDirectional.centerStart,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  if (!EnvConfig.phoneVerificationEnabled ||
                      state.phoneLinkError != null)
                    _headerMetaChip(
                      icon: Icons.phone_android_outlined,
                      label: state.phoneLinkError != null
                          ? 'تعذر التحقق'
                          : 'التحقق مؤجل',
                      color: state.phoneLinkError != null
                          ? AppColors.error
                          : AppColors.warningStrong,
                      onTap: () => _showAccountStatusDetails(state, null),
                    ),
                  _headerMetaChip(
                    icon: Icons.schedule_rounded,
                    label: state.updatedAt == null
                        ? 'لم يحدّث'
                        : 'تحديث ${formatTimeOfDay(DateTime.parse(state.updatedAt!))}',
                    color: AppColors.textMuted,
                    onTap: () => _showAccountStatusDetails(state, null),
                  ),
                ],
              ),
            ),
          Expanded(
            child: RefreshIndicator(
              onRefresh: () =>
                  ref.read(customerControllerProvider.notifier).load(),
              color: AppColors.primary,
              child: _buildBody(state, authState),
            ),
          ),
        ],
      ),
    );
  }

  Widget _headerMetaChip({
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onTap,
  }) {
    return Material(
      color: color.withValues(alpha: .08),
      borderRadius: BorderRadius.circular(AppDecorations.radiusSmall),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppDecorations.radiusSmall),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 12, color: color),
              const SizedBox(width: 3),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: color,
                  fontSize: AppTypeSize.caption,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _refreshCustomerAccounts() async {
    if (_busyActions.contains('phone-link')) return;
    setState(() => _busyActions.add('phone-link'));
    try {
      await ref.read(customerControllerProvider.notifier).load(force: true);
      if (mounted && ref.read(customerControllerProvider).isOffline) {
        ref.read(customerControllerProvider).needsLogin
            ? showConnectionWait(context, CloudSessionRequired())
            : showNeedsInternet(context);
      }
    } finally {
      if (mounted) setState(() => _busyActions.remove('phone-link'));
    }
  }

  void _showAccountStatusDetails(
    CustomerHomeState state,
    SyncProgress? progress,
  ) {
    final verificationDeferred = !EnvConfig.phoneVerificationEnabled;
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'حالة الحساب',
                style: AppTypography.titleMedium(color: AppColors.textPrimary),
              ),
              const SizedBox(height: 12),
              if (verificationDeferred)
                const ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.phone_android_outlined),
                  title: Text('التحقق من ملكية الهاتف مؤجل'),
                  subtitle: Text(
                    'ربط السجلات السابقة بالرقم وحده غير مفعّل حاليًا.',
                  ),
                ),
              if (state.phoneLinkError != null)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(
                    Icons.warning_amber_rounded,
                    color: AppColors.warningStrong,
                  ),
                  title: const Text('تعذر تحديث ربط الهاتف'),
                  subtitle: Text(state.phoneLinkError!),
                  trailing: state.requiresPhoneVerification
                      ? TextButton(
                          onPressed: () {
                            Navigator.pop(context);
                            Navigator.pushNamed(context, AppRoutes.recovery);
                          },
                          child: const Text('استعادة'),
                        )
                      : null,
                ),
              // Watches the controller so retry/discard update the sheet.
              Consumer(
                builder: (context, ref, _) =>
                    _outboxStatus(ref.watch(customerControllerProvider)),
              ),
              if (state.updatedAt != null)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.schedule_rounded),
                  title: Text(
                    state.isCached
                        ? 'بيانات محفوظة على الجهاز'
                        : 'آخر تحديث للبيانات',
                  ),
                  subtitle: Text(
                    DateFormat(
                      'yyyy/MM/dd  HH:mm',
                    ).format(DateTime.parse(state.updatedAt!).toLocal()),
                  ),
                ),
              if (progress?.state == SyncState.error &&
                  progress?.lastMessage != null)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(
                    Icons.sync_problem_rounded,
                    color: AppColors.error,
                  ),
                  title: const Text('تعذرت المزامنة'),
                  subtitle: Text(progress!.lastMessage!),
                ),
              const SizedBox(height: 8),
              FilledButton.icon(
                onPressed: () {
                  Navigator.pop(context);
                  _refreshCustomerAccounts();
                },
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('تحديث حساباتي المرتبطة'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static String? _actionKind(Map<String, dynamic> action) {
    try {
      return (jsonDecode(action['payload'] as String) as Map)['kind']
          as String?;
    } catch (_) {
      return null;
    }
  }

  /// Queued and refused requests, by where the customer can act on them.
  /// Refused link answers have no other screen, so they are listed here.
  Widget _outboxStatus(CustomerHomeState state) {
    if (state.outbox.isEmpty) return const SizedBox.shrink();
    final pending = state.outbox.where((a) => a['status'] == 'pending').length;
    final failed = state.outbox.where((a) => a['status'] == 'failed').toList();
    final failedLinks = [
      for (final a in failed)
        if (_actionKind(a) == 'link') a,
    ];
    final failedDisputes = failed
        .where((a) => {'dispute', 'dispute_reply'}.contains(_actionKind(a)))
        .length;
    final failedConfirms = failed
        .where((a) => _actionKind(a) == 'confirm')
        .length;
    final failedMessages = failed
        .where((a) => _actionKind(a) == 'shop_message')
        .length;
    final failedNotices = failed
        .where((a) => _actionKind(a) == 'payment_notice')
        .length;
    final controller = ref.read(customerControllerProvider.notifier);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(
            Icons.cloud_upload_outlined,
            color: AppColors.warningStrong,
          ),
          title: Text(
            '$pending بانتظار الإرسال • ${failed.length} تعذّر إرساله',
          ),
          subtitle:
              failedDisputes +
                      failedConfirms +
                      failedMessages +
                      failedNotices ==
                  0
              ? null
              : Text(
                  [
                    if (failedDisputes > 0)
                      'الاعتراضات والردود: افتح «اعتراضاتي وردود المتاجر» لإعادة الإرسال.',
                    if (failedConfirms > 0)
                      'التأكيدات: أعد المحاولة من بطاقة القيد في «القيود».',
                    if (failedMessages > 0)
                      'الرسائل: افتح «مراسلة المتاجر» لإعادة الإرسال.',
                    if (failedNotices > 0)
                      'بلاغات السداد: افتح حساب المتجر لمعرفة السبب.',
                  ].join('\n'),
                ),
        ),
        for (final action in failedLinks)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.link_off_rounded, color: AppColors.error),
            title: Text(
              (jsonDecode(action['payload'] as String) as Map)['accept'] == true
                  ? 'لم يُرسل قبولك لطلب الربط'
                  : 'لم يُرسل رفضك لطلب الربط',
            ),
            subtitle: Text('${action['error'] ?? 'رفض الخادم الطلب'}'),
            trailing: Wrap(
              spacing: 4,
              children: [
                TextButton(
                  onPressed: () =>
                      controller.retryAction(action['id'] as String),
                  child: const Text('إعادة'),
                ),
                TextButton(
                  onPressed: () =>
                      controller.discardAction(action['id'] as String),
                  child: const Text('حذف'),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildBody(CustomerHomeState state, AuthState authState) {
    if (_selectedTab == 3)
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [_buildAccountSection(authState)],
      );
    // 1. التحميل الأول
    if (state.isLoading &&
        state.summaries.isEmpty &&
        state.errorMessage == null) {
      return const Center(
        child: CircularProgressIndicator(color: AppColors.primary),
      );
    }

    // 2. لا بيانات محفوظة بعد: لا نقول «لا ديون» قبل أن نعرف. أما قائمة
    // محفوظة فارغة فهي نتيجة صحيحة وتُعرض كما هي دون إنترنت.
    final neverRead = state.updatedAt == null && state.summaries.isEmpty;
    if (neverRead && state.isOffline) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.only(
          top: 80,
          bottom: MuthbatBottomNav.clearanceOf(context),
        ),
        children: [
          OfflinePlaceholder(
            title: 'تظهر حساباتك هنا بعد أول اتصال',
            signIn: state.needsLogin,
            onRefresh: _refreshCustomerAccounts,
          ),
        ],
      );
    }
    if (neverRead && state.errorMessage != null) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(
          AppSpace.section,
        ).copyWith(bottom: MuthbatBottomNav.clearanceOf(context)),
        children: [
          const SizedBox(height: 20),
          const SizedBox(height: 60),
          const Icon(AppIcons.offline, size: 54, color: AppColors.error),
          const SizedBox(height: 16),
          Text(
            'تعذر تحميل بياناتك',
            style: AppTypography.titleMedium(color: AppColors.textPrimary),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 8),
          Text(
            state.errorMessage!,
            style: AppTypography.bodySmall(color: AppColors.textSecondary),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 20),
          ElevatedButton.icon(
            onPressed: () =>
                ref.read(customerControllerProvider.notifier).load(),
            icon: const Icon(AppIcons.sync, size: 18),
            label: const Text('إعادة المحاولة'),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.primary,
              foregroundColor: AppColors.white,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(
                  AppDecorations.radiusMedium,
                ),
              ),
            ),
          ),
        ],
      );
    }

    // 3. لا حساب عميل مرتبط بهذا المستخدم (حالة مشروعة وليست خطأ)
    if (!state.hasCustomerAccount) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(
          AppSpace.section,
        ).copyWith(bottom: MuthbatBottomNav.clearanceOf(context)),
        children: [
          if (_showsSavedData(state)) _savedDataNote(state),
          const SizedBox(height: 80),
          if (state.phoneLinkError != null) ...[
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AppColors.warningLight,
                borderRadius: BorderRadius.circular(
                  AppDecorations.radiusMedium,
                ),
                border: Border.all(
                  color: AppColors.warning.withValues(alpha: 0.3),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    state.requiresPhoneVerification
                        ? 'يلزم التحقق من رقم الهاتف لربط حساباتك'
                        : 'تعذر تحديث حساباتك المرتبطة',
                    style: AppTypography.titleSmall(
                      color: AppColors.textPrimary,
                    ),
                    textAlign: TextAlign.right,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    state.phoneLinkError!,
                    style: AppTypography.bodySmall(
                      color: AppColors.textSecondary,
                    ),
                    textAlign: TextAlign.right,
                  ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: TextButton.icon(
                      onPressed: state.isLoading
                          ? null
                          : () => ref
                                .read(customerControllerProvider.notifier)
                                .load(force: true),
                      icon: const Icon(Icons.refresh_rounded),
                      label: const Text('إعادة المحاولة'),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),
          ],
          Icon(
            AppIcons.store,
            size: 54,
            color: AppColors.textSecondary.withValues(alpha: 0.6),
          ),
          const SizedBox(height: 16),
          Text(
            'لا يوجد حساب عميل مرتبط بعد',
            style: AppTypography.titleMedium(color: AppColors.textPrimary),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 8),
          Text(
            state.linkRequests.isNotEmpty
                ? 'راجع طلبات الربط أدناه. يظهر حسابك لدى المتجر بعد قبول الطلب، فترى عملياتك المسجلة وتستطيع الاعتراض عليها.'
                : 'عندما يضيفك متجر برقم هاتفك المتحقق منه، يصلك هنا طلب ربط. يظهر حسابك لديه بعد قبوله، فترى عملياتك المسجلة وتستطيع الاعتراض عليها.',
            style: AppTypography.bodySmall(color: AppColors.textSecondary),
            textAlign: TextAlign.center,
          ),
          if (state.linkRequests.isNotEmpty) ...[
            const SizedBox(height: 16),
            _buildLinkRequestsSection(state),
          ],
        ],
      );
    }

    // 4. المحتوى الحقيقي
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.only(
        bottom: MuthbatBottomNav.clearanceOf(context) + 8,
      ),
      children: [
        if (_selectedTab == 0)
          CustomerBalanceOverview(summaries: state.summaries),
        if (_showsSavedData(state))
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: _savedDataNote(state),
          ),
        if (_selectedTab == 0) ...[
          _buildHomeShortcuts(state),
          if (authState.userId != null)
            CustomerOfflineCoverage(owner: authState.userId!),
          if (state.linkRequests.isNotEmpty) _buildLinkRequestsSection(state),
          _buildHomeBusinesses(state),
        ] else if (_selectedTab == 1) ...[
          _buildBusinessesSection(state),
        ] else if (_selectedTab == 2) ...[
          _buildPendingEntriesSection(state),
        ],
      ],
    );
  }

  bool _showsSavedData(CustomerHomeState state) =>
      state.isCached || state.isOffline || state.errorMessage != null;

  /// Working without a connection is normal, so it is said quietly; only a
  /// real failure is shown as a warning.
  Widget _savedDataNote(CustomerHomeState state) {
    if (state.errorMessage == null) {
      return OfflineNote(
        state.needsLogin ? OfflineNote.signIn : OfflineNote.savedCopy,
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      );
    }
    return Material(
      color: AppColors.warningLight,
      borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
      child: ListTile(
        dense: true,
        leading: const Icon(
          Icons.cloud_off_outlined,
          size: 20,
          color: AppColors.warningStrong,
        ),
        title: Text(
          'تعذر التحديث؛ نعرض آخر بيانات محفوظة',
          style: AppTypography.caption(color: AppColors.textPrimary),
        ),
        trailing: IconButton(
          tooltip: 'إعادة المحاولة',
          onPressed: state.isLoading ? null : _refreshCustomerAccounts,
          icon: const Icon(Icons.refresh_rounded),
        ),
      ),
    );
  }

  void _openMyDisputes() => Navigator.of(
    context,
  ).push(AppRoutes.accountPage(builder: (_) => const CustomerDisputesScreen()));

  List<ShopRequestTarget> _shopTargets(CustomerHomeState state) {
    final seen = <String>{};
    return [
      for (final s in state.summaries)
        if (seen.add(s.businessCustomerId))
          ShopRequestTarget(
            businessCustomerId: s.businessCustomerId,
            name: s.businessName,
          ),
    ];
  }

  Widget _buildHomeShortcuts(CustomerHomeState state) {
    final pending = state.pendingEntries.length;
    return Padding(
      padding: const EdgeInsets.only(top: 16, bottom: 4),
      child: ServiceGrid(
        columns: 4,
        items: [
          ServiceItem(
            label: 'بقالاتي',
            icon: Icons.storefront_outlined,
            accent: AppColors.primary,
            onTap: () => setState(() => _selectedTab = 1),
          ),
          ServiceItem(
            label: 'عملياتي',
            icon: Icons.fact_check_outlined,
            accent: AppColors.secondary,
            badge: pending > 0 ? '$pending' : null,
            onTap: () => setState(() => _selectedTab = 2),
          ),
          ServiceItem(
            label: 'مراسلة المحل',
            icon: Icons.forum_outlined,
            accent: AppColors.paymentGreen,
            onTap: () => ShopRequestsScreen.openCustomer(
              context,
              targets: _shopTargets(state),
            ),
          ),
          ServiceItem(
            label: 'اعتراضاتي',
            icon: Icons.report_gmailerrorred_outlined,
            accent: AppColors.warning,
            onTap: _openMyDisputes,
          ),
        ],
      ),
    );
  }

  Widget _buildHomeBusinesses(CustomerHomeState state) {
    final summaries = state.summaries.take(2).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 18, bottom: 8),
          child: HomeSectionTitle(
            'حساباتك المرتبطة',
            action: state.summaries.length > 2
                ? TextButton(
                    onPressed: () => setState(() => _selectedTab = 1),
                    child: const Text('عرض الكل'),
                  )
                : null,
          ),
        ),
        if (summaries.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: _emptyPanel(
              Icons.storefront_outlined,
              'لا توجد بقالات مرتبطة بعد',
              'عند ربط حسابك بمتجر سيظهر ملخصه هنا.',
            ),
          )
        else
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Column(
              children: [
                for (final summary in summaries)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: _buildBusinessCard(state, summary),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildPendingEntriesSection(CustomerHomeState state) {
    final entries = state.pendingEntries;
    final shops = {
      for (final s in state.summaries) s.businessCustomerId: s.businessName,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 16, bottom: 4),
          child: HomeSectionTitle(
            'القيود الجديدة',
            action: entries.isEmpty
                ? null
                : entries.length > 1
                ? TextButton(
                    onPressed: _busyActions.contains('confirm-all')
                        ? null
                        : () => _confirmAll(state),
                    child: Text('تأكيد الكل (${entries.length})'),
                  )
                : Padding(
                    padding: const EdgeInsetsDirectional.only(end: 12),
                    child: Text(
                      '${entries.length}',
                      style: AppTypography.caption(),
                    ),
                  ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
          child: Text(
            'تُسجَّل مباشرة في حسابك. أكّد القيد إن كان صحيحًا، أو اعترض عليه إن وجدت خطأ.',
            style: AppTypography.caption(),
          ),
        ),
        if (entries.isEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
            child: _emptyPanel(
              Icons.verified_outlined,
              'لا توجد قيود جديدة',
              'ستظهر هنا القيود التي يسجلها المحل على حسابك.',
            ),
          )
        else
          for (final entry in entries)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: _pendingEntryCard(
                entry,
                shops[entry.businessCustomerId],
                state.outbox
                    .where((a) => a['target_id'] == entry.id)
                    .firstOrNull,
              ),
            ),
      ],
    );
  }

  Future<void> _confirmEntry(
    CustomerPendingEntry entry,
    Map<String, dynamic>? queued,
  ) async {
    if (_busyActions.contains(entry.id)) return;
    setState(() => _busyActions.add(entry.id));
    final controller = ref.read(customerControllerProvider.notifier);
    final ok = queued != null && queued['status'] == 'failed'
        ? await controller.retryAction(queued['id'] as String)
        : await controller.confirmEntry(entry.id);
    if (!mounted) return;
    setState(() => _busyActions.remove(entry.id));
    final error = ref.read(customerControllerProvider).errorMessage;
    TopNotice.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? 'حُفظ تأكيدك وسيُرسل للمحل. يختفي القيد من القائمة بعد وصوله.'
              : (error ?? 'تعذر حفظ التأكيد — حاول مرة أخرى'),
        ),
        backgroundColor: ok ? AppColors.success : AppColors.error,
        behavior: SnackBarBehavior.floating,
      ),
    );
    if (!ok) controller.clearError();
  }

  Future<void> _confirmAll(CustomerHomeState state) async {
    final targets = [
      for (final entry in state.pendingEntries)
        if (!state.outbox.any((a) => a['target_id'] == entry.id)) entry.id,
    ];
    if (targets.isEmpty) return;
    final agreed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('تأكيد كل القيود؟'),
        content: Text(
          'ستؤكد ${targets.length} قيدًا على أنها صحيحة. راجعها أولًا؛ '
          'يمكنك الاعتراض لاحقًا على أي قيد من كشف الحساب.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('تأكيد الكل'),
          ),
        ],
      ),
    );
    if (agreed != true || !mounted) return;
    setState(() => _busyActions.add('confirm-all'));
    final controller = ref.read(customerControllerProvider.notifier);
    final saved = await controller.confirmEntries(targets);
    if (!mounted) return;
    setState(() => _busyActions.remove('confirm-all'));
    TopNotice.of(context).showSnackBar(
      SnackBar(
        content: Text(
          saved == targets.length
              ? 'حُفظ تأكيد $saved قيدًا وسيُرسل للمحل.'
              : 'حُفظ تأكيد $saved من ${targets.length}. أعد المحاولة للباقي.',
        ),
        backgroundColor: saved == targets.length
            ? AppColors.success
            : AppColors.warningStrong,
        behavior: SnackBarBehavior.floating,
      ),
    );
    controller.clearError();
  }

  Widget _pendingEntryCard(
    CustomerPendingEntry entry,
    String? shop,
    Map<String, dynamic>? queued,
  ) {
    final debit = entry.direction == 'debit';
    final color = debit ? AppColors.debtRed : AppColors.paymentGreen;
    final busy = _busyActions.contains(entry.id);
    String? queuedKind;
    try {
      queuedKind = queued == null
          ? null
          : (jsonDecode(queued['payload'] as String) as Map)['kind'] as String?;
    } catch (_) {
      queuedKind = null;
    }
    final confirmQueued = queuedKind == 'confirm';
    final confirmFailed = confirmQueued && queued!['status'] == 'failed';
    final confirmSending = confirmQueued && !confirmFailed;
    final smallButton = ButtonStyle(
      minimumSize: const WidgetStatePropertyAll(Size(0, 34)),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 14),
      ),
      textStyle: WidgetStatePropertyAll(
        AppTypography.caption().copyWith(fontWeight: FontWeight.w500),
      ),
      visualDensity: VisualDensity.compact,
    );
    return Material(
      color: AppColors.white,
      borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
      child: InkWell(
        onTap: busy ? null : () => _openEntry(entry),
        borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
            border: Border.all(color: AppColors.borderLight),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: .10),
                      borderRadius: BorderRadius.circular(
                        AppDecorations.radiusControl,
                      ),
                    ),
                    child: Icon(
                      debit
                          ? Icons.north_east_rounded
                          : Icons.south_west_rounded,
                      color: color,
                      size: 20,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          entry.description.isEmpty
                              ? (debit ? 'قيد دين' : 'دفعة سداد')
                              : entry.description,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTypography.bodyMedium(
                            color: AppColors.textPrimary,
                          ).copyWith(fontWeight: FontWeight.w500),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          [?shop, _relativeTime(entry.occurredAt)].join(' • '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTypography.caption(),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    formatMoneyAmount(entry.amount, entry.currencyCode),
                    style: AppTypography.bodyMedium(
                      color: color,
                    ).copyWith(fontWeight: FontWeight.w700),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton.icon(
                    style: smallButton.copyWith(
                      foregroundColor: const WidgetStatePropertyAll(
                        AppColors.warningStrong,
                      ),
                    ),
                    onPressed: busy || entry.entryType == 'reversal'
                        ? null
                        : () => _openDispute(entry),
                    icon: const Icon(Icons.flag_outlined, size: 16),
                    label: const Text('اعتراض'),
                  ),
                  const SizedBox(width: 6),
                  FilledButton.tonalIcon(
                    style: smallButton,
                    onPressed: busy ? null : () => _openEntry(entry),
                    icon: busy
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.receipt_long_outlined, size: 16),
                    label: const Text('التفاصيل'),
                  ),
                  const SizedBox(width: 6),
                  FilledButton.icon(
                    style: smallButton,
                    onPressed: busy || confirmSending
                        ? null
                        : () => _confirmEntry(entry, queued),
                    icon: Icon(
                      confirmSending
                          ? Icons.cloud_upload_outlined
                          : Icons.check_rounded,
                      size: 16,
                    ),
                    label: Text(
                      confirmSending
                          ? 'قيد الإرسال'
                          : confirmFailed
                          ? 'إعادة التأكيد'
                          : 'تأكيد',
                    ),
                  ),
                ],
              ),
              if (confirmFailed && queued['error'] != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(
                    'لم يُرسل التأكيد: ${queued['error']}',
                    style: AppTypography.caption(color: AppColors.error),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildAccountSection(AuthState authState) {
    final name = authState.effectiveCustomerName;
    final city = authState.customerCity?.trim();
    // A store has one summary per currency; count it once.
    final shops = {
      for (final account in ref.watch(customerControllerProvider).summaries)
        account.businessId,
    }.length;
    final phone = authState.phoneNumber ?? '';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      child: Column(
        children: [
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: Text('الإعدادات', style: AppTypography.titleLarge()),
          ),
          const SizedBox(height: 12),
          AccountIdentity(
            heading: 'حساب العميل',
            icon: Icons.person_outline_rounded,
            title: name,
            phone: phone,
            stats: [
              ('المتاجر', '$shops'),
              if (city != null && city.isNotEmpty) ('المدينة', city),
            ],
            avatar: UserAvatarWidget(
              radius: 28,
              userId: authState.userId,
              avatarPath: authState.avatarPath,
              onTap: () =>
                  PersonalProfileSheet.open(context, customerWorkspace: true),
            ),
            editTooltip: 'تعديل الملف الشخصي',
            onEdit: () =>
                PersonalProfileSheet.open(context, customerWorkspace: true),
          ),
          const SizedBox(height: 20),
          AccountOptionGroup(
            title: 'المتاجر والتنبيهات',
            children: [
              _accountAction(
                icon: Icons.forum_outlined,
                title: 'مراسلة المتاجر',
                subtitle: 'إرسال طلب أو رسالة لمتجر ومتابعة المحادثة',
                onTap: () => ShopRequestsScreen.openCustomer(
                  context,
                  targets: _shopTargets(ref.read(customerControllerProvider)),
                ),
              ),
              _accountAction(
                icon: Icons.flag_outlined,
                title: 'اعتراضاتي وردود المتاجر',
                subtitle: 'متابعة اعتراضاتك والرد عليها',
                onTap: _openMyDisputes,
              ),
              _accountAction(
                icon: Icons.notifications_active_outlined,
                title: 'الإشعارات والتنبيهات',
                subtitle: 'اختيار التنبيهات التي تصلك',
                onTap: () => Navigator.of(context).push(
                  AppRoutes.accountPage(
                    builder: (_) =>
                        const NotificationSettingsScreen(workspace: 'customer'),
                  ),
                ),
              ),
            ],
          ),
          AccountOptionGroup(
            title: 'حسابي والحماية',
            children: [
              _accountAction(
                icon: Icons.person_outline_rounded,
                title: 'الملف الشخصي للعميل',
                subtitle: 'الاسم والمدينة والصورة',
                onTap: () =>
                    PersonalProfileSheet.open(context, customerWorkspace: true),
              ),
              _accountAction(
                icon: Icons.swap_horiz_rounded,
                title: 'مساحات العمل',
                subtitle: 'التبديل بين حساب العميل والتاجر',
                onTap: () => Navigator.pushNamed(context, AppRoutes.workspaces),
              ),
              _accountAction(
                icon: Icons.phonelink_lock_outlined,
                title: 'قفل التطبيق والبصمة',
                subtitle: 'إدارة حماية التطبيق',
                onTap: () =>
                    Navigator.pushNamed(context, AppRoutes.appLockSettings),
              ),
              _accountAction(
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
              _accountAction(
                icon: Icons.support_agent_rounded,
                title: 'التواصل مع الدعم',
                subtitle: 'المساعدة الفنية والاستفسارات',
                onTap: () => openSupportSheet(
                  context,
                  audience: AssistantAudience.customer,
                ),
              ),
              _accountAction(
                icon: Icons.confirmation_number_outlined,
                title: 'طلبات الدعم وتصدير البيانات',
                subtitle: 'متابعة الردود وتنزيل نسخة من بياناتك',
                note: AccountOption.needsInternet,
                onTap: () => AccountServicesScreen.open(context),
              ),
              _accountAction(
                icon: Icons.privacy_tip_outlined,
                title: 'سياسة الخصوصية وشروط الاستخدام',
                subtitle: 'حماية البيانات وضوابط استخدام المنصة',
                onTap: () => openLegalAndPrivacySheet(context),
              ),
            ],
          ),
          AccountOptionGroup(
            children: [
              _accountAction(
                icon: Icons.logout_rounded,
                title: 'تسجيل الخروج',
                subtitle: 'الخروج من الحساب الحالي',
                onTap: () => confirmAccountSignOut(context, ref),
              ),
              _accountAction(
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

  Widget _accountAction({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
    bool destructive = false,
    String? note,
  }) => AccountOption(
    icon: icon,
    title: title,
    subtitle: subtitle,
    onTap: onTap,
    destructive: destructive,
    note: note,
  );

  Widget _emptyPanel(IconData icon, String title, String subtitle) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(22),
    decoration: BoxDecoration(
      color: AppColors.white,
      borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
      border: Border.all(color: AppColors.borderLight),
    ),
    child: Column(
      children: [
        Icon(icon, size: 34, color: AppColors.primary),
        const SizedBox(height: 10),
        Text(
          title,
          style: AppTypography.titleSmall(color: AppColors.textPrimary),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 4),
        Text(
          subtitle,
          style: AppTypography.caption(color: AppColors.textSecondary),
          textAlign: TextAlign.center,
        ),
      ],
    ),
  );

  /// طلبات الربط الحقيقية مع زري قبول/رفض
  Widget _buildLinkRequestsSection(CustomerHomeState state) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'طلبات ربط بانتظار ردك (${state.linkRequests.length})',
            style: AppTypography.titleMedium(color: AppColors.textPrimary),
          ),
          const SizedBox(height: 10),
          ...state.linkRequests.map((request) {
            final isBusy = _busyActions.contains(request.id);
            return Container(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.all(AppSpace.lg),
              decoration: BoxDecoration(
                color: AppColors.accentGold.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(AppDecorations.radiusSheet),
                border: Border.all(
                  color: AppColors.accentGold.withValues(alpha: 0.3),
                ),
              ),
              child: Column(
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: AppColors.accentGold,
                          borderRadius: BorderRadius.circular(
                            AppDecorations.radiusControl,
                          ),
                        ),
                        child: const Icon(
                          AppIcons.notifications,
                          color: AppColors.primaryDark,
                          size: 20,
                        ),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'طلب ربط حساب جديد',
                              style: AppTypography.titleSmall(
                                color: AppColors.primaryDark,
                              ),
                            ),
                            Text(
                              'ترغب «${request.businessName}»${request.businessCity != null ? ' (${request.businessCity})' : ''} بربط حسابك لعرض الحركات والديون. الربط لا يعني الإقرار بصحة العمليات.',
                              style: AppTypography.caption(
                                color: AppColors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: ElevatedButton.icon(
                          onPressed: isBusy
                              ? null
                              : () => _respondLinkRequest(request, true),
                          icon: const Icon(AppIcons.check, size: 16),
                          label: const Text('قبول الربط'),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.paymentGreen,
                            foregroundColor: AppColors.white,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(
                                AppDecorations.radiusControl,
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: isBusy
                              ? null
                              : () => _respondLinkRequest(request, false),
                          icon: const Icon(AppIcons.close, size: 16),
                          label: const Text('رفض'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: AppColors.debtRed,
                            side: const BorderSide(color: AppColors.debtRed),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(
                                AppDecorations.radiusControl,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ).animate().fadeIn(duration: 200.ms);
          }),
        ],
      ),
    );
  }

  /// قائمة المحلات المرتبطة الحقيقية
  Widget _buildBusinessesSection(CustomerHomeState state) {
    final visible = state.summaries
        .where(
          (s) => s.businessName.toLowerCase().contains(
            _businessSearch.trim().toLowerCase(),
          ),
        )
        .toList();
    final shopCount = state.summaries.map((s) => s.businessId).toSet().length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 16, bottom: 10),
          child: HomeSectionTitle(
            'بقالاتي',
            action: shopCount == 0
                ? null
                : Padding(
                    padding: const EdgeInsetsDirectional.only(end: 12),
                    child: Text(
                      '$shopCount ${shopCount == 1 ? 'متجر' : 'متاجر'}',
                      style: AppTypography.caption(),
                    ),
                  ),
          ),
        ),
        if (state.summaries.length > 3)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            child: TextField(
              decoration: InputDecoration(
                isDense: true,
                hintText: 'ابحث باسم المتجر',
                prefixIcon: const Icon(Icons.search_rounded, size: 20),
                filled: true,
                fillColor: AppColors.white,
                contentPadding: const EdgeInsets.symmetric(vertical: 11),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(
                    AppDecorations.radiusControl,
                  ),
                  borderSide: const BorderSide(color: AppColors.borderLight),
                ),
              ),
              onChanged: (value) => setState(() => _businessSearch = value),
            ),
          ),
        if (state.summaries.isNotEmpty && visible.isEmpty)
          const EmptyState(
            icon: Icons.search_off_rounded,
            title: 'لا يوجد متجر مطابق للبحث',
          ),
        if (state.summaries.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: _emptyPanel(
              Icons.storefront_outlined,
              'لا توجد متاجر مرتبطة بحسابك بعد',
              'اطلب من المتجر إضافتك برقم جوالك ليظهر حسابك هنا.',
            ),
          )
        else
          for (final summary in visible)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: _buildBusinessCard(state, summary),
            ),
      ],
    );
  }

  Widget _buildBusinessCard(
    CustomerHomeState state,
    CustomerBusinessSummary summary,
  ) {
    final balance = summary.currentBalance;
    final pendingCount = state.pendingEntries
        .where(
          (e) =>
              e.businessCustomerId == summary.businessCustomerId &&
              e.currencyCode == summary.currencyCode,
        )
        .length;
    final balanceColor = balance == 0
        ? AppColors.textMuted
        : balance > 0
        ? AppColors.debtRed
        : AppColors.paymentGreen;
    final name = summary.businessName.trim();
    void openLedger() => Navigator.push(
      context,
      AppRoutes.accountPage(
        builder: (_) => CustomerAccountLedgerScreen(summary: summary),
      ),
    );
    return Material(
      color: AppColors.white,
      borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
      child: InkWell(
        onTap: openLedger,
        borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
            border: Border.all(color: AppColors.borderLight),
          ),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: AppColors.primaryContainer,
                  borderRadius: BorderRadius.circular(
                    AppDecorations.radiusControl,
                  ),
                ),
                child: name.isEmpty
                    ? const Icon(AppIcons.store, color: AppColors.primaryDark)
                    : Text(
                        name.characters.first,
                        style: AppTypography.titleMedium(
                          color: AppColors.primaryDark,
                        ),
                      ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      summary.businessName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.bodyMedium(
                        color: AppColors.textPrimary,
                      ).copyWith(fontWeight: FontWeight.w500),
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            _relativeTime(summary.lastEntryAt),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTypography.caption(),
                          ),
                        ),
                        if (pendingCount > 0) ...[
                          const SizedBox(width: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: AppColors.secondary.withValues(alpha: .12),
                              borderRadius: BorderRadius.circular(
                                AppDecorations.radiusPill,
                              ),
                            ),
                            child: Text(
                              '$pendingCount جديدة',
                              style: AppTypography.caption(
                                color: AppColors.secondary,
                              ).copyWith(fontWeight: FontWeight.w500),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    balance == 0
                        ? 'خالص'
                        : formatMoneyAmount(
                            balance.abs(),
                            summary.currencyCode,
                          ),
                    style: AppTypography.bodyMedium(
                      color: balanceColor,
                    ).copyWith(fontWeight: FontWeight.w700),
                  ),
                  if (balance != 0)
                    Text(
                      balance > 0 ? 'عليك' : 'لك',
                      style: AppTypography.caption(),
                    ),
                ],
              ),
              const SizedBox(width: 4),
              const Icon(
                AppIcons.chevronEnd,
                size: 18,
                color: AppColors.textMuted,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
