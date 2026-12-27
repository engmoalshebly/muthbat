import 'package:muthbat/shared/widgets/account_components.dart';
import 'package:muthbat/shared/widgets/top_notice.dart';
import 'package:muthbat/core/formatting/date_display.dart';
import 'package:muthbat/core/finance/currency_info.dart';
import 'package:muthbat/app/theme/app_scale.dart';
import 'package:muthbat/app/theme/app_colors.dart';
import 'package:muthbat/app/theme/app_icons.dart';
import 'package:muthbat/app/theme/app_decorations.dart';
import 'package:muthbat/shared/widgets/home_components.dart';
import 'dart:async';
import '../../core/database/app_database.dart';
import '../../core/sync/sync_engine.dart';
import 'notification_repository.dart';
import 'notification_targets.dart';
import '../customer/data/customer_local_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../app/router/app_routes.dart';
import '../../core/config/supabase_config.dart';
import '../../core/services/push_notification_service.dart';
import '../customer/presentation/screens/customer_account_ledger_screen.dart';
import '../customer/presentation/screens/customer_entry_details_screen.dart';
import '../customer/presentation/screens/customer_disputes_screen.dart';
import '../auth/presentation/controllers/auth_controller.dart';
import '../auth/presentation/customer_entry_mode.dart';
import '../auth/presentation/workspace_preference.dart';
import '../store_team/presentation/store_invites_screen.dart';
import '../store_team/presentation/store_team_screen.dart';
import '../merchant/data/models/dispute_model.dart';
import '../merchant/data/models/business_customer_model.dart';
import '../payment_notices/payment_notice_review_screen.dart';
import '../shop_requests/presentation/shop_request_chat_screen.dart';
import '../support/presentation/account_services_screen.dart';
import '../support/presentation/support_inbox_screen.dart';

/// Server texts carry raw amounts such as "SAR 200.0000"; show them the way
/// the rest of the app does: "200 ر.س".
String readableNotificationText(
  Object? text,
) => '${text ?? ''}'.replaceAllMapped(
  RegExp(
    r'\b(?:([A-Z]{3}) (\d[\d,]*(?:\.\d+)?)|(\d[\d,]*(?:\.\d+)?) ([A-Z]{3}))\b',
  ),
  (m) => m[1] != null
      ? formatMoneyAmount(num.parse(m[2]!.replaceAll(',', '')), m[1]!)
      : formatMoneyAmount(num.parse(m[3]!.replaceAll(',', '')), m[4]!),
);

class NotificationBell extends StatefulWidget {
  const NotificationBell({super.key, required this.workspace});
  final String workspace;
  @override
  State<NotificationBell> createState() => _NotificationBellState();
}

class _NotificationBellState extends State<NotificationBell>
    with WidgetsBindingObserver {
  int _count = 0;
  RealtimeChannel? _channel;
  late final String? _owner = AppDatabase.instance.accountId;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    PushNotificationService.instance.changes.addListener(_refresh);
    NotificationRepository.changes.addListener(_refresh);
    if (SupabaseConfig.cloudReady) {
      final client = Supabase.instance.client;
      final user = client.auth.currentUser;
      if (user != null) {
        _channel = client
            .channel('notice-bell-${identityHashCode(this)}')
            .onPostgresChanges(
              event: PostgresChangeEvent.all,
              schema: 'public',
              table: 'notifications',
              filter: PostgresChangeFilter(
                type: PostgresChangeFilterType.eq,
                column: 'user_id',
                value: user.id,
              ),
              callback: (_) => PushNotificationService.instance.changes.value++,
            )
            .subscribe();
      }
    }
    _refresh();
  }

  Future<void> _refresh() async {
    final user = _owner;
    if (user == null) return;
    try {
      final result = await NotificationRepository().unread(
        user,
        widget.workspace,
      );
      if (mounted && AppDatabase.instance.accountId == user) {
        setState(() => _count = result);
      }
    } catch (_) {
      /* The inbox exposes connection errors with a retry action. */
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    PushNotificationService.instance.changes.removeListener(_refresh);
    NotificationRepository.changes.removeListener(_refresh);
    if (_channel != null) Supabase.instance.client.removeChannel(_channel!);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => IconButton(
    style: accountActionStyle,
    tooltip: 'الإشعارات',
    icon: Badge(
      isLabelVisible: _count > 0,
      label: Text(_count > 99 ? '99+' : '$_count'),
      child: const Icon(Icons.notifications_outlined),
    ),
    onPressed: () async {
      await Navigator.pushNamed(
        context,
        AppRoutes.notifications,
        arguments: {'workspace': widget.workspace},
      );
      _refresh();
    },
  );
}

class NotificationsScreen extends ConsumerStatefulWidget {
  const NotificationsScreen({
    super.key,
    this.initialId,
    this.workspace = 'auto',
  });
  final String? initialId;
  final String workspace;
  @override
  ConsumerState<NotificationsScreen> createState() =>
      _NotificationsScreenState();
}

class _NotificationsScreenState extends ConsumerState<NotificationsScreen>
    with WidgetsBindingObserver {
  final _client = Supabase.instance.client;
  late final String? _owner = AppDatabase.instance.accountId;
  final _repository = NotificationRepository();
  String get _workspace =>
      widget.workspace == 'auto' ? 'merchant' : widget.workspace;
  bool get _current =>
      mounted && _owner != null && AppDatabase.instance.accountId == _owner;
  int _loadVersion = 0;
  List<Map<String, dynamic>> _rows = [];
  String? _error;
  bool _loading = true, _more = true;
  RealtimeChannel? _channel;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    PushNotificationService.instance.changes.addListener(_reload);
    NotificationRepository.changes.addListener(_reload);
    _channel = _client
        .channel('notice-inbox-${identityHashCode(this)}')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'notifications',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'user_id',
            value: _owner ?? '',
          ),
          callback: (_) => PushNotificationService.instance.changes.value++,
        )
        .subscribe();
    _load().then((_) {
      if (widget.initialId != null && mounted) _openId(widget.initialId!);
    });
  }

  void _reload() {
    unawaited(_load());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _reload();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    PushNotificationService.instance.changes.removeListener(_reload);
    NotificationRepository.changes.removeListener(_reload);
    if (_channel != null) _client.removeChannel(_channel!);
    super.dispose();
  }

  Future<void> _load({bool more = false}) async {
    if (!_current) return;
    final version = ++_loadVersion;
    final offset = more ? _rows.length : 0;
    final limit = more ? 40 : (_rows.length > 40 ? _rows.length : 40);
    try {
      final result = await _repository.list(
        _owner!,
        _workspace,
        offset: offset,
        limit: limit + 1,
      );
      if (!_current || version != _loadVersion) return;
      setState(() {
        final page = result.take(limit).toList();
        final unique = (more ? _rows : <Map<String, dynamic>>[])
            .map((n) => n['id'])
            .toSet();
        _rows = [
          ...(more ? _rows : <Map<String, dynamic>>[]),
          ...page.where((n) => unique.add(n['id'])),
        ];
        _more = result.length > limit;
        _loading = false;
        _error = null;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _error = 'تعذر تحميل الإشعارات. تحقق من الاتصال وأعد المحاولة.';
          _loading = false;
        });
      }
    }
  }

  Future<void> _openId(String id) async {
    try {
      var row = await _repository.find(_owner!, id);
      if (!_current) return;
      if (row == null) {
        row = await _client
            .from('notifications')
            .select()
            .eq('id', id)
            .eq('user_id', _owner)
            .maybeSingle()
            .timeout(const Duration(seconds: 12));
        if (!_current) return;
        if (row != null) await _repository.merge(_owner, [row]);
      }
      if (row != null && _current) await _open(row);
    } catch (_) {
      if (mounted) {
        TopNotice.of(context).showSnackBar(
          const SnackBar(content: Text('تعذر فتح الإشعار. أعد المحاولة.')),
        );
      }
    }
  }

  Map<String, dynamic> _notificationData(Map<String, dynamic> row) =>
      notificationData(row);

  /// Resolves the account again through RLS instead of trusting a push payload.
  Future<bool> _openCustomerAccount(
    Map<String, dynamic> row, {
    Map<String, dynamic>? entry,
  }) async {
    final data = _notificationData(row);
    if (data['workspace'] != 'customer') return false;

    final businessCustomerId =
        notificationRelationshipId(row) ??
        entry?['business_customer_id']?.toString();
    if (businessCustomerId == null || businessCustomerId.isEmpty) return false;
    final currency =
        data['currency']?.toString() ?? entry?['currency_code']?.toString();
    try {
      final summary = await CustomerLocalStore().summary(
        _owner!,
        businessCustomerId,
        currency,
      );
      if (summary == null || !mounted || !_current) {
        return false;
      }
      await Navigator.of(context).push(
        AppRoutes.accountPage(
          builder: (_) => CustomerAccountLedgerScreen(
            summary: summary,
            focusEntryId:
                entry?['id']?.toString() ??
                (row['entity_type'] == 'ledger_entry'
                    ? row['entity_id']?.toString()
                    : null),
          ),
        ),
      );
      return true;
    } catch (_) {
      // The notification can still be opened if this relationship changed.
      return false;
    }
  }

  /// Opens the store's ledger for the customer this notification is about,
  /// when that customer belongs to the active store on this device.
  Future<bool> _openMerchantCustomer(Map<String, dynamic> row) async {
    if (_notificationData(row)['workspace'] != 'merchant') return false;
    final business = ref.read(authControllerProvider).activeBusinessId;
    final relationship = notificationRelationshipId(row);
    if (business == null || relationship == null) return false;
    final db = await AppDatabase.instance.database;

    Future<List<Map<String, Object?>>> findLocalCustomer() async {
      var customers = await db.query(
        'local_business_customers',
        where: 'id=? AND business_id=?',
        whereArgs: [relationship, business],
        limit: 1,
      );
      if (customers.isEmpty) {
        final mapped = await db.query(
          'local_id_map',
          columns: ['local_id'],
          where: 'server_id=?',
          whereArgs: [relationship],
          limit: 1,
        );
        if (mapped.isNotEmpty) {
          customers = await db.query(
            'local_business_customers',
            where: 'id=? AND business_id=?',
            whereArgs: [mapped.first['local_id'], business],
            limit: 1,
          );
        }
      }
      return customers;
    }

    var customers = await findLocalCustomer();
    if (customers.isEmpty) {
      await SyncEngine.instance.triggerSync();
      if (!mounted || !_current) return false;
      customers = await findLocalCustomer();
    }
    if (!mounted || !_current || customers.isEmpty) return false;
    await Navigator.pushNamed(
      context,
      AppRoutes.customerLedger,
      arguments: BusinessCustomerModel.fromMap(customers.single),
    );
    return true;
  }

  Future<bool> _openRelatedAccount(Map<String, dynamic> row) async {
    if (await _openCustomerAccount(row)) return true;
    if (!_current) return false;
    return _openMerchantCustomer(row);
  }

  Future<void> _open(Map<String, dynamic> row) async {
    final owner = _owner;
    if (owner == null || !_current) return;
    try {
      final targetWorkspace = _notificationData(row)['workspace']?.toString();
      if (targetWorkspace != null &&
          targetWorkspace != widget.workspace &&
          targetWorkspace != 'auto' &&
          (targetWorkspace == 'customer' || targetWorkspace == 'merchant')) {
        await CustomerEntryMode.remember(owner, targetWorkspace == 'customer');
        await WorkspacePreference.save(owner, targetWorkspace);
        if (targetWorkspace == 'customer') {
          await ref
              .read(authControllerProvider.notifier)
              .prepareCustomerWorkspace();
        } else {
          await ref
              .read(authControllerProvider.notifier)
              .refreshLocalBusinessAccess();
        }
        if (!mounted || !_current) return;
        final destination = targetWorkspace == 'customer'
            ? AppRoutes.customerHome
            : AppRoutes.merchantHome;
        Navigator.pushNamedAndRemoveUntil(context, destination, (_) => false);
        Navigator.pushNamed(
          context,
          AppRoutes.notifications,
          arguments: {
            'workspace': targetWorkspace,
            'notificationId': row['id'],
          },
        );
        return;
      }
      await _repository.markRead(owner, _workspace, id: row['id'] as String);
      PushNotificationService.instance.changes.value++;
      if (!_current) return;
      if (row['entity_type'] == 'support_request') {
        if (mounted) await AccountServicesScreen.open(context);
        return;
      }
      if (row['entity_type'] == 'support_inbox') {
        if (mounted) await SupportInboxScreen.open(context);
        return;
      }
      if (row['entity_type'] == 'store_invite') {
        if (mounted) await StoreInvitesScreen.open(context);
        return;
      }
      if (row['entity_type'] == 'store_team') {
        final auth = ref.read(authControllerProvider);
        final businessId = auth.activeBusinessId;
        if (mounted && businessId != null && auth.businessRole == 'owner') {
          await StoreTeamScreen.open(context, businessId);
          return;
        }
      }
      final paymentNoticeId = notificationPaymentNoticeId(row);
      if (paymentNoticeId != null) {
        if (mounted) {
          await PaymentNoticeReviewScreen.open(
            context,
            noticeId: paymentNoticeId,
          );
        }
        return;
      }
      final shopRequestId = notificationShopRequestId(row);
      if (shopRequestId != null) {
        if (!mounted) return;
        final target =
            targetWorkspace == 'customer' || targetWorkspace == 'merchant'
            ? targetWorkspace!
            : _workspace;
        await Navigator.of(context).push(
          AppRoutes.accountPage(
            builder: (_) => ShopRequestChatScreen(
              requestId: shopRequestId,
              workspace: target,
            ),
          ),
        );
        return;
      }
      if (isShopRequestNotification(row)) {
        if (await _openRelatedAccount(row)) return;
      }
      if (row['entity_type'] == 'dispute' &&
          _notificationData(row)['workspace'] == 'customer') {
        if (!mounted) return;
        await Navigator.of(context).push(
          AppRoutes.accountPage(
            builder: (_) =>
                CustomerDisputesScreen(disputeId: row['entity_id']?.toString()),
          ),
        );
        return;
      }
      if (await _openCustomerAccount(row)) return;
      if (!_current) return;
      if (_notificationData(row)['workspace'] == 'merchant') {
        final business = ref.read(authControllerProvider).activeBusinessId;
        final db = await AppDatabase.instance.database;
        if (!_current) return;
        if (business != null && row['entity_type'] == 'dispute') {
          var disputes = await db.query(
            'local_disputes',
            where: 'id=? AND business_id=?',
            whereArgs: [row['entity_id'], business],
            limit: 1,
          );
          if (disputes.isEmpty) {
            await SyncEngine.instance.triggerSync();
            if (!mounted || !_current) return;
            disputes = await db.query(
              'local_disputes',
              where: 'id=? AND business_id=?',
              whereArgs: [row['entity_id'], business],
              limit: 1,
            );
          }
          if (!mounted || !_current) return;
          if (disputes.isNotEmpty) {
            await Navigator.pushNamed(
              context,
              AppRoutes.disputeDetail,
              arguments: DisputeModel.fromMap(disputes.single),
            );
            return;
          }
          if (!mounted || !_current) return;
          await Navigator.pushNamed(context, AppRoutes.disputesList);
          return;
        }
        if (row['entity_type'] == 'dispute') {
          if (!mounted || !_current) return;
          await Navigator.pushNamed(context, AppRoutes.disputesList);
          return;
        }
        if (await _openMerchantCustomer(row)) return;
        if (!mounted || !_current) return;
      }
      final localEntry = row['entity_type'] == 'ledger_entry'
          ? await CustomerLocalStore().entry(owner, row['entity_id'].toString())
          : null;
      if (!mounted || !_current) return;
      if (localEntry != null) {
        await Navigator.of(context).push(
          AppRoutes.accountPage(
            builder: (_) => CustomerEntryDetailsScreen(
              businessName: localEntry['business_name']?.toString() ?? 'المحل',
              entry: localEntry,
              ownerId: owner,
            ),
          ),
        );
        return;
      }
      // The notification itself always opens locally. Cloud-only dispute
      // details remain available through the destination account after sync.
      if (!mounted || !_current) return;
      if (row['entity_type'] == 'link_request') {
        await Navigator.pushNamed(context, AppRoutes.customerHome);
        return;
      }
      await _showNotice(row);
    } catch (_) {
      if (mounted) {
        TopNotice.of(context).showSnackBar(
          const SnackBar(
            content: Text('تعذر فتح الإشعار المحفوظ. أعد المحاولة.'),
          ),
        );
      }
    }
  }

  Future<void> _showNotice(
    Map<String, dynamic> row, {
    String? note,
    Future<bool> Function()? onOpen,
  }) async {
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: _kind(row).$2.withValues(alpha: .10),
                      borderRadius: BorderRadius.circular(
                        AppDecorations.radiusControl,
                      ),
                    ),
                    child: Icon(_kind(row).$1, color: _kind(row).$2, size: 20),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      row['title'] as String,
                      style: const TextStyle(
                        fontSize: AppTypeSize.body,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Text(
                readableNotificationText(row['body']),
                style: const TextStyle(
                  fontSize: AppTypeSize.label,
                  height: 1.6,
                  color: AppColors.textPrimary,
                ),
              ),
              if (DateTime.tryParse('${row['created_at'] ?? ''}')
                  case final created?) ...[
                const SizedBox(height: 6),
                Text(
                  formatDateTime(created),
                  style: const TextStyle(
                    fontSize: AppTypeSize.caption,
                    color: AppColors.textMuted,
                  ),
                ),
              ],
              if (note != null) ...[
                const SizedBox(height: 12),
                Text(
                  note,
                  style: const TextStyle(
                    fontSize: AppTypeSize.caption,
                    color: AppColors.textSecondary,
                  ),
                ),
              ],
              const SizedBox(height: 20),
              FilledButton(
                onPressed: () async {
                  Navigator.pop(sheet);
                  if (onOpen != null && await onOpen()) return;
                  if (!mounted) return;
                  Navigator.pushNamed(
                    context,
                    _notificationData(row)['workspace'] == 'merchant'
                        ? AppRoutes.merchantHome
                        : AppRoutes.customerHome,
                  );
                },
                child: const Text('فتح الحساب'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  bool _unreadOnly = false;

  Future<void> _markAllRead() async {
    try {
      await _repository.markRead(_owner!, _workspace);
      _reload();
      PushNotificationService.instance.changes.value++;
    } catch (_) {
      if (mounted) {
        TopNotice.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('تعذر حفظ حالة القراءة.')));
      }
    }
  }

  static (IconData, Color) _kind(Map<String, dynamic> row) {
    final title = '${row['title'] ?? ''}';
    return switch (row['entity_type']) {
      'dispute' => (Icons.flag_outlined, AppColors.warningStrong),
      'shop_request' => (Icons.forum_outlined, AppColors.secondary),
      'payment_notice' => (AppIcons.payment, AppColors.paymentGreen),
      'link_request' => (Icons.link_rounded, AppColors.primary),
      'support_request' ||
      'support_inbox' => (Icons.support_agent_rounded, AppColors.primary),
      'store_suspension' => (
        Icons.pause_circle_outline_rounded,
        AppColors.warningStrong,
      ),
      'store_invite' ||
      'store_team' => (Icons.groups_outlined, AppColors.primary),
      'store_access' => (Icons.visibility_outlined, AppColors.primary),
      'admin_alert' => (Icons.monitor_heart_outlined, AppColors.warningStrong),
      'business_customer' => (Icons.speed_rounded, AppColors.warningStrong),
      'ledger_entry' when title.contains('خصم') => (
        Icons.percent_rounded,
        AppColors.warningStrong,
      ),
      'ledger_entry' when title.contains('تصحيح') || title.contains('عكس') => (
        Icons.undo_rounded,
        AppColors.textSecondary,
      ),
      'ledger_entry' when title.contains('دفع') || title.contains('سداد') => (
        Icons.south_west_rounded,
        AppColors.paymentGreen,
      ),
      'ledger_entry' => (Icons.north_east_rounded, AppColors.debtRed),
      _ => (Icons.notifications_none_rounded, AppColors.primary),
    };
  }

  Widget _tile(Map<String, dynamic> row) {
    final unread = row['read_at'] == null;
    final (icon, color) = _kind(row);
    final when = DateTime.tryParse('${row['created_at'] ?? ''}');
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: unread ? AppColors.primaryContainer : AppColors.white,
        borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
        child: InkWell(
          key: ValueKey('notice-${row['id']}'),
          borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
          onTap: () => _open(row),
          child: Container(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
              border: Border.all(
                color: unread
                    ? AppColors.primary.withValues(alpha: .25)
                    : AppColors.borderLight,
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: unread
                        ? AppColors.white
                        : color.withValues(alpha: .10),
                    borderRadius: BorderRadius.circular(
                      AppDecorations.radiusControl,
                    ),
                  ),
                  child: Icon(icon, size: 19, color: color),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              '${row['title'] ?? ''}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: AppTypeSize.label,
                                fontWeight: unread
                                    ? FontWeight.w700
                                    : FontWeight.w500,
                                color: AppColors.textPrimary,
                              ),
                            ),
                          ),
                          if (when != null) ...[
                            const SizedBox(width: 8),
                            Text(
                              formatTimeOfDay(when),
                              style: const TextStyle(
                                fontSize: AppTypeSize.caption - 1,
                                color: AppColors.textMuted,
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        readableNotificationText(row['body']),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: AppTypeSize.caption,
                          height: 1.45,
                          color: AppColors.textSecondary,
                        ),
                      ),
                      if (notificationPaymentNoticeId(row) != null) ...[
                        const SizedBox(height: 6),
                        const Row(
                          children: [
                            Text(
                              'مراجعة البلاغ',
                              style: TextStyle(
                                fontSize: AppTypeSize.caption,
                                fontWeight: FontWeight.w700,
                                color: AppColors.paymentGreen,
                              ),
                            ),
                            Icon(
                              Icons.chevron_right_rounded,
                              size: 16,
                              color: AppColors.paymentGreen,
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
                if (unread)
                  Container(
                    key: const ValueKey('unread-dot'),
                    margin: const EdgeInsetsDirectional.only(start: 8, top: 4),
                    width: 8,
                    height: 8,
                    decoration: const BoxDecoration(
                      color: AppColors.primary,
                      shape: BoxShape.circle,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final unreadCount = _rows.where((r) => r['read_at'] == null).length;
    final visible = _unreadOnly
        ? _rows.where((r) => r['read_at'] == null).toList()
        : _rows;
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final row in visible) {
      final when = DateTime.tryParse('${row['created_at'] ?? ''}');
      groups
          .putIfAbsent(when == null ? '—' : formatDayHeading(when), () => [])
          .add(row);
    }
    return Scaffold(
      backgroundColor: AppColors.backgroundLight,
      appBar: AppBar(
        backgroundColor: AppColors.backgroundLight,
        elevation: 0,
        title: const Text(
          'الإشعارات',
          style: TextStyle(
            fontSize: AppTypeSize.action,
            fontWeight: FontWeight.w700,
          ),
        ),
        actions: [
          IconButton(
            style: pageActionStyle,
            tooltip: 'تحديد الكل كمقروء',
            icon: const Icon(Icons.done_all_rounded),
            onPressed: unreadCount == 0 ? null : _markAllRead,
          ),
          const SizedBox(width: 8),
          IconButton(
            style: pageActionStyle,
            tooltip: 'إعدادات الإشعارات',
            icon: const Icon(Icons.tune_rounded),
            onPressed: () => Navigator.of(context).push(
              AppRoutes.accountPage(
                builder: (_) =>
                    NotificationSettingsScreen(workspace: _workspace),
              ),
            ),
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: () async {
                PushNotificationService.instance.changes.value++;
                await _load();
              },
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                children: [
                  if (_rows.isNotEmpty)
                    SegmentedPills<bool>(
                      options: [
                        (false, 'الكل'),
                        (
                          true,
                          unreadCount == 0
                              ? 'غير المقروءة'
                              : 'غير المقروءة ($unreadCount)',
                        ),
                      ],
                      selected: _unreadOnly,
                      onSelected: (value) =>
                          setState(() => _unreadOnly = value),
                    ),
                  if (_error != null)
                    Container(
                      margin: const EdgeInsets.only(top: 10),
                      padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
                      decoration: BoxDecoration(
                        color: AppColors.error.withValues(alpha: .06),
                        borderRadius: BorderRadius.circular(
                          AppDecorations.radiusControl,
                        ),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              _error!,
                              style: const TextStyle(
                                fontSize: AppTypeSize.caption,
                                color: AppColors.error,
                              ),
                            ),
                          ),
                          TextButton(
                            onPressed: _reload,
                            child: const Text('إعادة'),
                          ),
                        ],
                      ),
                    ),
                  if (visible.isEmpty && _error == null)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 64),
                      child: Column(
                        children: [
                          Container(
                            width: 64,
                            height: 64,
                            decoration: const BoxDecoration(
                              color: AppColors.primaryContainer,
                              shape: BoxShape.circle,
                            ),
                            child: Icon(
                              _unreadOnly
                                  ? Icons.mark_email_read_outlined
                                  : Icons.notifications_none_rounded,
                              size: 30,
                              color: AppColors.primary,
                            ),
                          ),
                          const SizedBox(height: 14),
                          Text(
                            _unreadOnly
                                ? 'قرأت كل الإشعارات'
                                : 'لا توجد إشعارات بعد',
                            style: const TextStyle(
                              fontSize: AppTypeSize.body,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 4),
                          const Text(
                            'ستظهر هنا الحركات والاعتراضات والرسائل الجديدة.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: AppTypeSize.caption,
                              color: AppColors.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  for (final group in groups.entries) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(4, 14, 4, 8),
                      child: Text(
                        group.key,
                        style: const TextStyle(
                          fontSize: AppTypeSize.caption,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textSecondary,
                        ),
                      ),
                    ),
                    for (final row in group.value) _tile(row),
                  ],
                  if (_more)
                    TextButton(
                      onPressed: () => _load(more: true),
                      child: const Text('عرض المزيد'),
                    ),
                ],
              ),
            ),
    );
  }
}

class NotificationSettingsScreen extends StatefulWidget {
  const NotificationSettingsScreen({super.key, this.workspace});

  /// 'customer' or 'merchant': the switches apply to that workspace only.
  final String? workspace;
  @override
  State<NotificationSettingsScreen> createState() =>
      _NotificationSettingsScreenState();
}

class _NotificationSettingsScreenState
    extends State<NotificationSettingsScreen> {
  late final String? _owner = AppDatabase.instance.accountId;
  final _repository = NotificationRepository();
  Map<String, dynamic>? _prefs;
  bool _saving = false;
  String? _error;
  bool? _phoneAllows;
  String? get _workspace =>
      NotificationRepository.workspaces.contains(widget.workspace)
      ? widget.workspace
      : null;
  static const _customerLabels = {
    'push_enabled': 'إشعارات الهاتف',
    'financial_enabled': 'الديون والسداد والقيود',
    'disputes_enabled': 'الاعتراضات والردود',
    'reminders_enabled': 'تذكيرات الاستحقاق',
  };

  /// Merchants get no due reminders; the server sends their customer
  /// requests, link answers and invites under the fourth switch instead.
  static const _merchantLabels = {
    'push_enabled': 'إشعارات الهاتف',
    'financial_enabled': 'تأكيد القيود وتجاوز حد الائتمان',
    'disputes_enabled': 'الاعتراضات والردود',
    'reminders_enabled': 'طلبات العملاء والربط والدعوات',
  };
  Map<String, String> get _labels =>
      _workspace == 'merchant' ? _merchantLabels : _customerLabels;
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _checkPermission() async {
    final allowed = await PushNotificationService.instance
        .notificationsAllowed();
    if (mounted) setState(() => _phoneAllows = allowed);
  }

  Future<void> _askPermission() async {
    final allowed = await PushNotificationService.instance
        .requestNotificationPermission();
    if (mounted) setState(() => _phoneAllows = allowed ?? _phoneAllows);
  }

  Future<void> _load() async {
    unawaited(_checkPermission());
    try {
      final row = await _repository.preferences(_owner!, workspace: _workspace);
      if (mounted && AppDatabase.instance.accountId == _owner) {
        setState(() => _prefs = row);
      }
    } catch (_) {
      if (mounted) setState(() => _error = 'تعذر تحميل الإعدادات.');
    }
  }

  Future<void> _save(String key, bool value) async {
    if (_saving || AppDatabase.instance.accountId != _owner) return;
    setState(() => _saving = true);
    try {
      await _repository.savePreference(
        _owner!,
        key,
        value,
        workspace: _workspace,
      );
      if (mounted && AppDatabase.instance.accountId == _owner) {
        setState(() => _prefs![key] = value);
      }
      PushNotificationService.instance.changes.value++;
    } catch (_) {
      if (mounted) {
        TopNotice.of(context).showSnackBar(
          const SnackBar(content: Text('تعذر حفظ الإعداد. أعد المحاولة.')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('إعدادات الإشعارات')),
    body: _prefs == null
        ? Center(
            child: _error == null
                ? const CircularProgressIndicator()
                : TextButton(
                    onPressed: _load,
                    child: Text('$_error إعادة المحاولة'),
                  ),
          )
        : ListView(
            children: [
              Padding(
                padding: const EdgeInsets.all(AppSpace.xl),
                child: Text(
                  'تبقى جميع الإشعارات محفوظة داخل حسابك. تتحكم الخيارات التالية بتنبيهات الهاتف${switch (_workspace) {
                    'customer' => ' لحساب العميل فقط',
                    'merchant' => ' لحساب التاجر فقط',
                    _ => '',
                  }}. يمكنك إدارة الصوت والإذن من إعدادات أندرويد.',
                ),
              ),
              if (_phoneAllows == false)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: Material(
                    color: AppColors.warningLight,
                    borderRadius: BorderRadius.circular(12),
                    child: ListTile(
                      leading: const Icon(
                        Icons.notifications_off_outlined,
                        color: AppColors.warningStrong,
                      ),
                      title: const Text('الهاتف يمنع إشعارات التطبيق'),
                      subtitle: const Text(
                        'لن تصلك أي تنبيهات مهما كانت الخيارات أدناه. اسمح بها، أو افتح إعدادات الهاتف ← التطبيقات ← مُثبَت ← الإشعارات.',
                      ),
                      trailing: TextButton(
                        onPressed: _askPermission,
                        child: const Text('السماح'),
                      ),
                    ),
                  ),
                ),
              for (final item in _labels.entries)
                SwitchListTile(
                  title: Text(item.value),
                  value: _prefs![item.key] as bool,
                  onChanged:
                      _saving ||
                          (item.key != 'push_enabled' &&
                              _prefs!['push_enabled'] == false)
                      ? null
                      : (value) => _save(item.key, value),
                ),
            ],
          ),
  );
}
