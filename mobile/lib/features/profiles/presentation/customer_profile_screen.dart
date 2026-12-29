import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_icons.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/database/app_database.dart';
import '../../../core/finance/currency_info.dart';
import '../../../core/formatting/arabic_elapsed.dart';
import '../../../core/formatting/date_display.dart';
import '../../../core/services/contact_launcher.dart';
import '../../../core/sync/sync_engine.dart';
import '../../merchant/data/customer_profile_facts.dart';
import '../../ratings/rating_widgets.dart';
import '../../ratings/ratings_repository.dart';
import '../../merchant/data/models/business_customer_model.dart';
import '../../merchant/presentation/controllers/merchant_controller.dart';
import '../data/profiles_repository.dart';
import 'profile_parts.dart';

/// A customer as their store knows them. The figures come from this device;
/// the photo, city and account name only from a customer who allowed it.
class CustomerProfileScreen extends ConsumerStatefulWidget {
  const CustomerProfileScreen({
    super.key,
    required this.customer,
    required this.onEdit,
    required this.onMessages,
  });

  final BusinessCustomerModel customer;
  final Future<void> Function() onEdit;
  final VoidCallback onMessages;

  @override
  ConsumerState<CustomerProfileScreen> createState() =>
      _CustomerProfileScreenState();
}

class _CustomerProfileScreenState extends ConsumerState<CustomerProfileScreen> {
  late BusinessCustomerModel _customer = widget.customer;
  CustomerProfileFacts? _facts;

  /// Older entries are still being downloaded: what is overdue is not known.
  bool _partial = false;
  SharedCustomerProfile? _shared;
  Uint8List? _photo;
  StreamSubscription<SyncProgress>? _sync;
  int _refreshes = 0;

  /// Only the newest read may change the page.
  int _localRead = 0;
  int _sharedRead = 0;

  bool get _mayShare =>
      _customer.linkStatus == 'linked' && !_customer.isArchived;

  @override
  void initState() {
    super.initState();
    unawaited(_open());
    _sync = SyncEngine.instance.progressStream.listen((progress) {
      if (progress.state == SyncState.synced) {
        setState(() => _refreshes++);
        unawaited(_refresh());
      } else if (progress.state == SyncState.error ||
          progress.state == SyncState.idle) {
        unawaited(_loadLocal());
      }
    });
  }

  @override
  void dispose() {
    _sync?.cancel();
    super.dispose();
  }

  Future<void> _open() async {
    if (_mayShare) {
      final read = _sharedRead;
      try {
        final saved = await ref
            .read(profilesRepositoryProvider)
            .savedCustomer(_customer.id);
        if (mounted && read == _sharedRead) setState(() => _shared = saved);
      } catch (e) {
        debugPrint('[CustomerProfile] saved: ${e.runtimeType}');
      }
    }
    await _refresh();
  }

  Future<void> _refresh() async {
    await _loadLocal();
    await _loadShared();
  }

  Future<void> _loadLocal() async {
    if (!mounted) return;
    final read = ++_localRead;
    try {
      final repository = ref.read(merchantRepositoryProvider);
      final id =
          await AppDatabase.instance.getServerId(_customer.id) ?? _customer.id;
      final customer = await repository.getCustomer(id) ?? _customer;
      final entries = await repository.getLedgerEntries(id);
      final disputes = await repository.getCachedDisputes(customer.businessId);
      final partial = await AppDatabase.instance.isLedgerPartial(
        customer.businessId,
      );
      if (!mounted || read != _localRead) return;
      setState(() {
        _partial = partial;
        _customer = customer;
        _facts = CustomerProfileFacts.from(
          entries: entries,
          disputes: disputes,
          today: DateTime.now(),
        );
      });
    } catch (e) {
      debugPrint('[CustomerProfile] local: ${e.runtimeType}');
    }
  }

  /// Silent when it fails: what was saved stays, and nothing is missing from
  /// the store's own data.
  Future<void> _loadShared() async {
    if (!mounted || !_mayShare) return;
    final read = ++_sharedRead;
    final repository = ref.read(profilesRepositoryProvider);
    try {
      final shared = await repository.fetchCustomer(_customer.id);
      if (!mounted || read != _sharedRead) return;
      setState(() {
        if (shared?.avatarPath != _shared?.avatarPath) _photo = null;
        _shared = shared;
      });
    } catch (e) {
      debugPrint('[CustomerProfile] shared: ${e.runtimeType}');
    }
    final path = _shared?.avatarPath;
    if (path == null || !mounted || read != _sharedRead) return;
    final photo = await repository.customerPhoto(path);
    if (photo != null && mounted && read == _sharedRead) {
      setState(() => _photo = photo);
    }
  }

  Future<void> _edit() async {
    await widget.onEdit();
    await _loadLocal();
  }

  String get _base =>
      ref.read(merchantControllerProvider).currencyCode.toUpperCase();

  /// The store's currency first, then the rest alphabetically.
  List<String> _ordered(Iterable<String> codes) => codes.toList()
    ..sort((a, b) {
      if (a == b) return 0;
      if (a == _base) return -1;
      return b == _base ? 1 : a.compareTo(b);
    });

  List<(String, String)> get _money {
    final stored = _customer.currencyBalances;
    final balances = stored.isEmpty
        ? {_base: _customer.currentBalance}
        : {for (final e in stored.entries) e.key.toUpperCase(): e.value};
    // Sub-cent leftovers count as settled, as in the ledger.
    final owing = _ordered(
      balances.keys.where((code) => balances[code]!.abs() >= 0.005),
    );
    final overdue = {
      if (!_partial)
        for (final e in (_facts?.overdue ?? const {}).entries)
          e.key.toUpperCase(): e.value.toDouble(),
    };
    final limit = _customer.creditLimit;
    return [
      if (owing.isEmpty) ('الحساب مسدد', formatMoneyAmount(0, _base)),
      for (final code in owing)
        (
          balances[code]! > 0 ? 'المستحق لك' : 'رصيد لصالح العميل',
          formatMoneyAmount(balances[code]!.abs(), code),
        ),
      for (final code in _ordered(overdue.keys))
        ('المتأخر', formatMoneyAmount(overdue[code]!, code)),
      if (limit != null)
        (
          'الحد الائتماني',
          // One figure that applies to each currency separately.
          balances.length > 1
              ? '\u2066${formatAmountNumber(limit, _base)}\u2069 لكل عملة'
              : formatMoneyAmount(limit, balances.keys.first),
        ),
    ];
  }

  List<(String, String)> get _history {
    final since = DateTime.tryParse(_customer.createdAt ?? '');
    final paid = DateTime.tryParse(_facts?.lastPayment?.occurredAt ?? '');
    final open = _facts?.openDisputes ?? 0;
    final closed = _facts?.closedDisputes ?? 0;
    return [
      if (since != null) ('زبون منذ', formatMonth(since)),
      if (paid != null)
        ('آخر سداد', arabicSince(DateTime.now().difference(paid))),
      if (open + closed > 0)
        (
          'الاعتراضات',
          [
            if (open > 0) '$open مفتوح',
            if (closed > 0) '$closed مغلق',
          ].join(' • '),
        ),
    ];
  }

  static String _plain(String name) =>
      name.trim().replaceAll(RegExp(r'\s+'), ' ');

  @override
  Widget build(BuildContext context) {
    final owner = ref.watch(
      merchantControllerProvider.select((state) => state.isBusinessOwner),
    );
    final name = _customer.localDisplayName;
    // Decided here as well: a link that ended hides them at once.
    final shared = _mayShare ? _shared : null;
    final accountName = shared?.accountName;
    final phone = ContactLauncher.dialable(_customer.phone);
    final note = _customer.localNote?.trim() ?? '';
    return Scaffold(
      backgroundColor: AppColors.backgroundLight,
      appBar: AppBar(
        elevation: 0,
        backgroundColor: AppColors.backgroundLight,
        title: const Text('بروفايل الزبون'),
      ),
      body: RefreshIndicator(
        onRefresh: () {
          setState(() => _refreshes++);
          return _refresh();
        },
        color: AppColors.primary,
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
              sliver: SliverList.list(
                children: [
                  ProfileHeader(
                    avatar: _Avatar(
                      name: name,
                      photo: shared?.avatarPath == null ? null : _photo,
                    ),
                    name: name,
                    note:
                        accountName == null ||
                            _plain(accountName) == _plain(name)
                        ? null
                        : 'الاسم في حسابه: $accountName',
                    line: [
                      if (_customer.isArchived)
                        'مؤرشف'
                      else
                        switch (_customer.linkStatus) {
                          'linked' => '✓ مربوط',
                          'pending' => 'بانتظار موافقة العميل',
                          _ => 'غير مربوط بحساب',
                        },
                      ?shared?.city,
                    ].join(' • '),
                    actions: [
                      if (phone != null) ...[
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
                          AppIcons.whatsapp,
                          'واتساب',
                          () => openContact(
                            context,
                            ContactLauncher.whatsApp(phone),
                            'تعذر فتح واتساب. تأكد من تثبيته.',
                          ),
                        ),
                      ],
                      ProfileAction(
                        Icons.forum_outlined,
                        'مراسلة',
                        widget.onMessages,
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  ProfileFacts(_money),
                  ProfileFacts(_history),
                  RatingCard(
                    businessCustomerId: _customer.id,
                    side: RatingSide.merchant,
                    name: name,
                    refreshes: _refreshes,
                    awaitsLink: !_customer.isArchived,
                  ),
                  if (note.isNotEmpty)
                    ProfileCard(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'ملاحظة داخلية (لا يراها الزبون)',
                            style: AppTypography.caption(
                              color: AppColors.textSecondary,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            note,
                            style: AppTypography.bodySmall(
                              color: AppColors.textPrimary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (owner) ...[
                    const SizedBox(height: 16),
                    OutlinedButton.icon(
                      onPressed: _edit,
                      icon: const Icon(Icons.edit_outlined, size: 18),
                      label: const Text('تعديل البيانات'),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Avatar extends StatelessWidget {
  const _Avatar({required this.name, required this.photo});

  final String name;
  final Uint8List? photo;
  static const _size = 88.0;

  @override
  Widget build(BuildContext context) {
    final initial = Center(
      child: Text(
        name.trim().isEmpty ? '؟' : name.trim().characters.first,
        textScaler: TextScaler.noScaling,
        style: const TextStyle(
          color: AppColors.primary,
          fontSize: _size * .4,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
    return ClipOval(
      child: Container(
        width: _size,
        height: _size,
        color: AppColors.primaryContainer,
        child: photo == null
            ? initial
            : Image.memory(
                photo!,
                fit: BoxFit.cover,
                semanticLabel: 'صورة الزبون',
                errorBuilder: (_, _, _) => initial,
              ),
      ),
    );
  }
}
