import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/theme/app_colors.dart';
import '../../../core/finance/currency_info.dart';
import '../../../core/formatting/date_display.dart';
import '../../../core/services/contact_launcher.dart';
import '../../customer/data/models/customer_summary_model.dart';
import '../../customer/presentation/controllers/customer_controller.dart';
import '../../merchant/presentation/controllers/merchant_controller.dart';
import '../../merchant/presentation/widgets/business_logo_avatar.dart';
import '../../platform_review/platform_review_widgets.dart';
import '../../shop_requests/presentation/shop_requests_screen.dart';
import '../../ratings/rating_widgets.dart';
import '../../ratings/ratings_repository.dart';
import '../data/profiles_repository.dart';
import 'profile_parts.dart';

/// What customers look for on the store's page and the store has not filled.
/// Empty until the store itself is loaded.
List<String> missingStoreFields(MerchantDashboardState store) => [
  if (store.businessId.isNotEmpty) ...[
    if (store.businessCity.trim().isEmpty) 'المدينة',
    if (store.businessAddress.trim().isEmpty) 'العنوان',
    if (store.businessContactPhone.trim().isEmpty) 'رقم التواصل',
    if (store.businessLogoPath.trim().isEmpty &&
        store.businessLogoPreview == null)
      'الشعار',
  ],
];

/// A store as its linked customer sees it.
class StoreProfileScreen extends ConsumerStatefulWidget {
  const StoreProfileScreen({super.key, required this.summary});

  final CustomerBusinessSummary summary;

  @override
  ConsumerState<StoreProfileScreen> createState() => _StoreProfileScreenState();
}

class _StoreProfileScreenState extends ConsumerState<StoreProfileScreen> {
  StoreProfile? _store;
  int _refreshes = 0;

  String get _relation => widget.summary.businessCustomerId;

  @override
  void initState() {
    super.initState();
    unawaited(_open());
  }

  Future<void> _open() async {
    await _showSaved();
    await _refresh();
  }

  Future<void> _showSaved() async {
    try {
      final saved = await ref
          .read(profilesRepositoryProvider)
          .savedStore(_relation);
      if (mounted) setState(() => _store = saved);
    } catch (e) {
      debugPrint('[StoreProfile] saved: ${e.runtimeType}');
    }
  }

  Future<void> _refresh() async {
    if (!mounted) return;
    try {
      final store = await ref
          .read(profilesRepositoryProvider)
          .fetchStore(_relation);
      if (mounted) setState(() => _store = store);
    } catch (e) {
      debugPrint('[StoreProfile] refresh: ${e.runtimeType}');
      // Offline keeps the saved copy; a link that ended has erased it.
      await _showSaved();
    }
  }

  @override
  Widget build(BuildContext context) {
    final summaries = ref
        .watch(customerControllerProvider.select((state) => state.summaries))
        .where((summary) => summary.businessCustomerId == _relation)
        .toList();
    // Opened from a notification before the home page has loaded.
    if (summaries.isEmpty) summaries.add(widget.summary);
    final store = _store;
    final name = store?.name ?? widget.summary.businessName;
    final phone = ContactLauncher.dialable(store?.contactPhone);
    final type = store?.businessType ?? widget.summary.businessType?.trim();
    final place = [?store?.city, ?store?.address].join('، ');
    final line = [
      if (type != null && type.isNotEmpty) type,
      if (place.isNotEmpty) place,
    ].join(' • ');
    return Scaffold(
      backgroundColor: AppColors.backgroundLight,
      appBar: AppBar(
        elevation: 0,
        backgroundColor: AppColors.backgroundLight,
        title: const Text('بروفايل المتجر'),
      ),
      body: RefreshIndicator(
        onRefresh: () {
          setState(() => _refreshes++);
          return _refresh();
        },
        color: AppColors.primary,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
          children: [
            ProfileHeader(
              avatar: BusinessLogoAvatar(
                name: name,
                path: store?.logoPath ?? '',
                size: 88,
              ),
              name: name,
              line: line.isEmpty ? null : line,
              actions: [
                if (phone != null)
                  ProfileAction(
                    Icons.phone_outlined,
                    'اتصال',
                    () => openContact(
                      context,
                      ContactLauncher.call(phone),
                      'تعذر فتح تطبيق الاتصال.',
                    ),
                  ),
                ProfileAction(
                  Icons.forum_outlined,
                  'مراسلة',
                  () => ShopRequestsScreen.openCustomer(
                    context,
                    targets: [
                      ShopRequestTarget(
                        businessCustomerId: _relation,
                        name: name,
                      ),
                    ],
                    businessCustomerId: _relation,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (store != null && store.hasRatings)
              Center(child: StoreAverage(store.rating)),
            ProfileFacts(_money(summaries)),
            ProfileFacts(_history(summaries)),
            RatingCard(
              businessCustomerId: _relation,
              side: RatingSide.customer,
              name: name,
              refreshes: _refreshes,
            ),
            const SizedBox(height: 16),
            TextButton.icon(
              onPressed: () => showAbuseReportSheet(
                context,
                businessCustomerId: _relation,
                workspace: 'customer',
                name: name,
              ),
              style: TextButton.styleFrom(foregroundColor: AppColors.debtRed),
              icon: const Icon(Icons.flag_outlined, size: 18),
              label: const Text('الإبلاغ عن المتجر'),
            ),
          ],
        ),
      ),
    );
  }

  List<(String, String)> _money(List<CustomerBusinessSummary> summaries) {
    final open = summaries.where((s) => s.currentBalance.abs() >= 0.005);
    return [
      if (open.isEmpty)
        ('الحساب خالص', formatMoneyAmount(0, widget.summary.currencyCode)),
      for (final summary in open)
        (
          summary.currentBalance > 0 ? 'المستحق عليك' : 'رصيدك لدى المتجر',
          formatMoneyAmount(summary.currentBalance.abs(), summary.currencyCode),
        ),
    ];
  }

  List<(String, String)> _history(List<CustomerBusinessSummary> summaries) {
    final since = _store?.since;
    DateTime? last;
    for (final summary in summaries) {
      final at = DateTime.tryParse(summary.lastEntryAt ?? '');
      if (at != null && (last == null || at.isAfter(last))) last = at;
    }
    final store = _store?.disputesWaitingStore ?? 0;
    final me = _store?.disputesWaitingMe ?? 0;
    return [
      if (since != null) ('تتعامل معه منذ', formatMonth(since)),
      if (last != null) ('آخر حركة', formatDayHeading(last)),
      if (store + me > 0)
        (
          'اعتراضاتك',
          [
            if (store > 0) '$store بانتظار رد المتجر',
            if (me > 0) '$me بانتظار ردك',
          ].join(' • '),
        ),
    ];
  }
}
