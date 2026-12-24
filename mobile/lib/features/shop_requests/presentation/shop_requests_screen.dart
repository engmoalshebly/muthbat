import 'dart:async';

import 'package:flutter/material.dart';

import '../../../app/router/app_routes.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/database/app_database.dart';
import '../../../core/security/cloud_session.dart';
import '../../../core/services/cloud_error_text.dart';
import '../../../shared/widgets/account_components.dart';
import '../../../shared/widgets/home_components.dart';
import '../../../shared/widgets/thread_components.dart';
import '../../../shared/widgets/top_notice.dart';
import '../../../shared/widgets/offline_note.dart';
import '../../customer/data/customer_outbox.dart';
import '../../customer/data/customer_repository.dart';
import '../data/shop_local_store.dart';
import '../data/shop_request_repository.dart';
import 'shop_request_chat_screen.dart';
import 'shop_request_widgets.dart';

/// A relationship the customer can send a request to.
class ShopRequestTarget {
  const ShopRequestTarget({
    required this.businessCustomerId,
    required this.name,
  });
  final String businessCustomerId, name;
}

/// Customer: own requests to shops. Merchant: incoming request inbox.
class ShopRequestsScreen extends StatefulWidget {
  const ShopRequestsScreen.customer({
    super.key,
    required List<ShopRequestTarget> this.targets,
    this.businessCustomerId,
    this.repository,
  }) : workspace = 'customer',
       businessId = null,
       title = null;

  const ShopRequestsScreen.merchant({
    super.key,
    required String this.businessId,
    this.businessCustomerId,
    this.title,
    this.repository,
  }) : workspace = 'merchant',
       targets = null;

  final String workspace;
  final String? businessId, businessCustomerId, title;
  final List<ShopRequestTarget>? targets;
  final ShopRequestRepository? repository;

  bool get isCustomer => workspace == 'customer';

  static Future<void> openCustomer(
    BuildContext context, {
    required List<ShopRequestTarget> targets,
    String? businessCustomerId,
  }) => Navigator.of(context).push(
    AppRoutes.accountPage(
      builder: (_) => ShopRequestsScreen.customer(
        targets: targets,
        businessCustomerId: businessCustomerId,
      ),
    ),
  );

  static Future<void> openMerchant(
    BuildContext context, {
    required String businessId,
    String? businessCustomerId,
    String? title,
  }) => Navigator.of(context).push(
    AppRoutes.accountPage(
      builder: (_) => ShopRequestsScreen.merchant(
        businessId: businessId,
        businessCustomerId: businessCustomerId,
        title: title,
      ),
    ),
  );

  @override
  State<ShopRequestsScreen> createState() => _ShopRequestsScreenState();
}

class _ShopRequestsScreenState extends State<ShopRequestsScreen> {
  late final _repository = widget.repository ?? ShopRequestRepository();
  List<ShopRequest> _requests = const [];
  Map<String, String> _names = const {};
  String? _error;
  bool _loading = true;
  final _local = ShopLocalStore();
  late final _actions = CustomerRepository();
  late final String? _owner = AppDatabase.instance.accountId;

  /// The saved requests are shown because the server cannot be reached, or
  /// waits for the person to sign in again.
  bool _offline = false, _signIn = false;

  /// The list was read once, now or on an earlier visit.
  bool _known = false;
  int _version = 0;
  String _filter = 'open';
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    if (widget.isCustomer) CustomerOutbox.changes.addListener(_reload);
    _load();
    _poll = Timer.periodic(
      const Duration(seconds: 30),
      (_) => _load(silent: true),
    );
  }

  @override
  void dispose() {
    _poll?.cancel();
    CustomerOutbox.changes.removeListener(_reload);
    super.dispose();
  }

  void _reload() => unawaited(_load(silent: true));

  /// False once a newer load started or another account was opened.
  bool _isCurrent(int version) =>
      mounted &&
      version == _version &&
      AppDatabase.instance.accountId == _owner;

  /// Shows [rows] together with the requests still waiting to be sent.
  Future<void> _showCustomer(List<ShopRequest> rows, int version) async {
    if (!_isCurrent(version)) return;
    final known = {for (final r in rows) r.id};
    final waiting = _owner == null
        ? const <ShopRequest>[]
        : ShopLocalStore.newRequests(
            await _local.queued(_owner),
            owner: _owner,
            businessCustomerId: widget.businessCustomerId,
          );
    if (!_isCurrent(version)) return;
    setState(() {
      _requests = [...waiting.where((r) => !known.contains(r.id)), ...rows];
      _names = {for (final t in widget.targets!) t.businessCustomerId: t.name};
      _loading = false;
    });
  }

  /// Opens from this device at once, then refreshes from the server.
  Future<void> _loadCustomer({required bool silent}) async {
    final version = ++_version;
    var saved = const <ShopRequest>[];
    try {
      if (_owner != null) {
        final rows = await _local.requests(
          _owner,
          businessCustomerId: widget.businessCustomerId,
        );
        _known = _known || rows != null;
        saved = rows ?? const [];
        if (rows != null) await _showCustomer(saved, version);
      }
    } catch (_) {
      // Unreadable saved rows are replaced by the next download.
    }
    try {
      if (!silent) {
        await openCloudSession(injected: widget.repository != null);
      }
      if (_repository.userId == null) throw CloudSessionRequired();
      if (_owner != null) await _actions.flushOutbox();
      final rows = await _repository.customerRequests(
        businessCustomerId: widget.businessCustomerId,
      );
      if (!_isCurrent(version)) return;
      _offline = _signIn = false;
      _known = true;
      _error = null;
      await _showCustomer(rows, version);
      if (_owner != null) {
        await _local.saveRequests(
          _owner,
          rows,
          businessCustomerId: widget.businessCustomerId,
        );
      }
    } catch (e) {
      final signIn = await needsSignIn(e);
      if (!_isCurrent(version)) return;
      _offline = isWaitingForConnection(e);
      _signIn = signIn;
      _error = _offline ? null : ShopRequestRepository.errorText(e);
      await _showCustomer(saved, version);
    }
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent && mounted) setState(() => _loading = _requests.isEmpty);
    if (widget.isCustomer) return _loadCustomer(silent: silent);
    if (!_known) {
      final saved = await ShopRequestRepository.savedRequests(
        widget.businessId!,
        businessCustomerId: widget.businessCustomerId,
      );
      if (saved != null) await _show(saved);
    }
    if (!mounted) return;
    try {
      if (!silent) {
        await openCloudSession(injected: widget.repository != null);
      }
      final rows = await _repository.merchantRequests(
        widget.businessId!,
        businessCustomerId: widget.businessCustomerId,
      );
      await _show(rows);
      if (mounted) setState(() => _offline = _signIn = false);
    } catch (e) {
      final signIn = await needsSignIn(e);
      if (!mounted) return;
      setState(() {
        _loading = false;
        _offline = isWaitingForConnection(e);
        _signIn = signIn;
        if (_offline) {
          _error = null;
        } else if (!silent || _requests.isEmpty) {
          _error = ShopRequestRepository.errorText(e);
        }
      });
    }
  }

  /// The store's inbox.
  Future<void> _show(List<ShopRequest> rows) async {
    final names = await _merchantNames(rows.map((r) => r.businessCustomerId));
    if (!mounted) return;
    setState(() {
      _requests = rows;
      _names = names;
      _known = true;
      _error = null;
      _loading = false;
    });
  }

  /// Customer names come from the merchant's own book on this device.
  Future<Map<String, String>> _merchantNames(Iterable<String> ids) async {
    final wanted = ids.toSet().toList();
    if (wanted.isEmpty) return const {};
    try {
      final db = await AppDatabase.instance.database;
      final marks = List.filled(wanted.length, '?').join(',');
      final result = <String, String>{};
      final direct = await db.rawQuery(
        'SELECT id, local_display_name FROM local_business_customers WHERE id IN ($marks)',
        wanted,
      );
      for (final row in direct) {
        result[row['id'] as String] =
            row['local_display_name'] as String? ?? '';
      }
      final missing = wanted.where((id) => !result.containsKey(id)).toList();
      if (missing.isNotEmpty) {
        final m = List.filled(missing.length, '?').join(',');
        final mapped = await db.rawQuery(
          'SELECT m.server_id AS sid, c.local_display_name AS name '
          'FROM local_id_map m JOIN local_business_customers c ON c.id = m.local_id '
          'WHERE m.server_id IN ($m)',
          missing,
        );
        for (final row in mapped) {
          result[row['sid'] as String] = row['name'] as String? ?? '';
        }
      }
      return result;
    } catch (_) {
      return const {};
    }
  }

  List<ShopRequest> get _visible => switch (_filter) {
    'open' =>
      _requests.where((r) => ShopRequestStatus.isOpen(r.status)).toList(),
    'closed' =>
      _requests.where((r) => !ShopRequestStatus.isOpen(r.status)).toList(),
    _ => _requests,
  };

  Future<void> _openRequest(ShopRequest request) async {
    await Navigator.of(context).push(
      AppRoutes.accountPage(
        builder: (_) => ShopRequestChatScreen(
          requestId: request.id,
          workspace: widget.workspace,
          businessId: widget.businessId,
          counterpartName: _names[request.businessCustomerId],
          repository: _repository,
        ),
      ),
    );
    if (mounted) _load(silent: true);
  }

  Future<void> _newRequest() async {
    final targets = widget.targets ?? const [];
    if (targets.isEmpty) {
      TopNotice.of(context).showSnackBar(
        const SnackBar(
          content: Text('لا يوجد محل مرتبط بحسابك لإرسال طلب إليه.'),
        ),
      );
      return;
    }
    final created = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _NewRequestSheet(
        targets: targets,
        initialTarget: widget.businessCustomerId,
        send: _create,
      ),
    );
    if (created == null || !mounted || _owner == null) return;
    final request =
        ShopLocalStore.newRequests(
          await _local.queued(_owner, requestId: created),
          owner: _owner,
        ).firstOrNull ??
        _requests.where((r) => r.id == created).firstOrNull;
    if (request != null && mounted) await _openRequest(request);
  }

  /// Saved on this device first; it is sent now, or when there is internet.
  Future<void> _create(
    String requestId,
    String messageId,
    String businessCustomerId,
    String body,
  ) async {
    if (_owner == null) throw CloudSessionRequired();
    await _local.enqueue(
      _owner,
      requestId: requestId,
      messageId: messageId,
      businessCustomerId: businessCustomerId,
      body: body,
    );
  }

  @override
  Widget build(BuildContext context) {
    final title =
        widget.title ??
        (widget.isCustomer ? 'مراسلة المتاجر' : 'طلبات العملاء');
    final open = _requests.where((r) => ShopRequestStatus.isOpen(r.status));
    final waiting = _requests
        .where((r) => r.status == ShopRequestStatus.pending)
        .length;
    return Scaffold(
      backgroundColor: AppColors.backgroundLight,
      appBar: AppBar(
        elevation: 0,
        scrolledUnderElevation: 0,
        backgroundColor: AppColors.backgroundLight,
        centerTitle: false,
        titleSpacing: 4,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: AppTypography.titleMedium(color: AppColors.textPrimary),
            ),
            Text(
              widget.isCustomer
                  ? 'اطلب بضاعة أو استفسر وتابع رد المحل'
                  : waiting == 0
                  ? 'لا طلبات جديدة تنتظر ردك'
                  : '$waiting طلب بانتظار ردك',
              style: AppTypography.caption(
                color: !widget.isCustomer && waiting > 0
                    ? AppColors.warning
                    : AppColors.textMuted,
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'تحديث',
            style: pageActionStyle,
            onPressed: _loading ? null : () => _load(),
            icon: const Icon(Icons.refresh_rounded),
          ),
          const SizedBox(width: 12),
        ],
      ),
      floatingActionButton: widget.isCustomer
          ? FloatingActionButton.extended(
              onPressed: _newRequest,
              icon: const Icon(Icons.add_comment_outlined),
              label: const Text('طلب جديد'),
            )
          : null,
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
            child: SegmentedPills<String>(
              options: [
                ('open', 'المفتوحة (${open.length})'),
                ('closed', 'المنتهية (${_requests.length - open.length})'),
                ('all', 'الكل'),
              ],
              selected: _filter,
              onSelected: (value) => setState(() => _filter = value),
            ),
          ),
          if (_offline && (_known || _requests.isNotEmpty))
            OfflineNote(
              _signIn
                  ? OfflineNote.signIn
                  : widget.isCustomer
                  ? 'نعرض المحفوظ على جهازك. تُرسل طلباتك وتتحدث الردود تلقائيًا عند الاتصال.'
                  : 'نعرض المحادثات المحفوظة. الإرسال يحتاج إنترنت.',
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            ),
          if (_error != null && _requests.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: ComposerBanner(
                icon: Icons.cloud_off_rounded,
                text: _error!,
                color: AppColors.warning,
              ),
            ),
          Expanded(child: _body()),
        ],
      ),
    );
  }

  Widget _body() {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_error != null && _requests.isEmpty) {
      return ListView(
        children: [
          ThreadEmptyState(
            icon: Icons.cloud_off_rounded,
            color: AppColors.warning,
            title: 'تعذر تحميل الطلبات',
            message: _error!,
            action: FilledButton.icon(
              onPressed: _load,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('إعادة المحاولة'),
            ),
          ),
        ],
      );
    }
    if (!_known && _requests.isEmpty) {
      return OfflinePlaceholder(
        title: 'تظهر المحادثات هنا بعد أول اتصال',
        message: widget.isCustomer
            ? 'يمكنك كتابة طلب جديد الآن، ويُرسل تلقائيًا عند توفر الإنترنت.'
            : 'اتصل بالإنترنت مرة واحدة لتُحفظ على جهازك، ثم تفتح بعدها دون إنترنت.',
        signIn: _signIn,
        onRefresh: _load,
      );
    }
    final rows = _visible;
    if (rows.isEmpty) {
      return RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          children: [
            ThreadEmptyState(
              icon: widget.isCustomer
                  ? Icons.storefront_outlined
                  : Icons.move_to_inbox_outlined,
              title: _requests.isNotEmpty
                  ? 'لا توجد طلبات في هذا القسم'
                  : widget.isCustomer
                  ? 'لا توجد طلبات'
                  : 'لا توجد طلبات واردة',
              message: widget.isCustomer
                  ? 'أرسل طلبًا للمحل، مثل طلب بضاعة أو استفسار عن حسابك، وتابع الرد هنا.'
                  : 'ستظهر هنا طلبات عملائك ومراسلاتهم، ويمكنك قبولها أو رفضها والرد عليها.',
            ),
          ],
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 96),
        children: [
          for (final r in rows)
            ThreadListCard(
              icon: widget.isCustomer
                  ? Icons.storefront_outlined
                  : Icons.person_outline_rounded,
              accent: shopStatusColor(r.status),
              highlight:
                  !widget.isCustomer && r.status == ShopRequestStatus.pending,
              title: _names[r.businessCustomerId]?.isNotEmpty == true
                  ? _names[r.businessCustomerId]!
                  : (widget.isCustomer ? 'المحل' : 'عميل'),
              subtitle: r.subject,
              time: shopTimeLabel(r.updatedAt),
              status: ShopStatusChip(r.status),
              onTap: () => _openRequest(r),
            ),
        ],
      ),
    );
  }
}

class _NewRequestSheet extends StatefulWidget {
  const _NewRequestSheet({
    required this.targets,
    required this.send,
    this.initialTarget,
  });
  final List<ShopRequestTarget> targets;
  final Future<void> Function(
    String requestId,
    String messageId,
    String businessCustomerId,
    String body,
  )
  send;
  final String? initialTarget;

  @override
  State<_NewRequestSheet> createState() => _NewRequestSheetState();
}

class _NewRequestSheetState extends State<_NewRequestSheet> {
  final _body = TextEditingController();
  // Stable across retries so a timed-out send never creates two requests.
  final _requestId = ShopRequestRepository.newId();
  final _messageId = ShopRequestRepository.newId();
  late String? _target =
      widget.targets.any((t) => t.businessCustomerId == widget.initialTarget)
      ? widget.initialTarget
      : (widget.targets.length == 1
            ? widget.targets.single.businessCustomerId
            : null);
  bool _sending = false;
  String? _error;

  @override
  void dispose() {
    _body.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final text = _body.text.trim();
    if (_target == null) {
      setState(() => _error = 'اختر المحل أولًا.');
      return;
    }
    if (text.length < 2) {
      setState(() => _error = 'اكتب تفاصيل الطلب.');
      return;
    }
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await widget.send(_requestId, _messageId, _target!, text);
      if (mounted) Navigator.pop(context, _requestId);
    } catch (e) {
      if (mounted) {
        final waiting = isWaitingForConnection(e);
        setState(() {
          _sending = false;
          _error = waiting ? null : ShopRequestRepository.errorText(e);
        });
        if (waiting) showConnectionWait(context, e);
      }
    }
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(
      20,
      0,
      20,
      20 + MediaQuery.viewInsetsOf(context).bottom,
    ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'طلب جديد للمحل',
          style: AppTypography.titleMedium(color: AppColors.textPrimary),
        ),
        const SizedBox(height: 4),
        Text(
          'يصل الطلب للتاجر مع إشعار، ويمكنكما المراسلة حوله حتى يُكمل. دون إنترنت يُحفظ على جهازك ويُرسل عند الاتصال.',
          style: AppTypography.caption(color: AppColors.textSecondary),
        ),
        const SizedBox(height: 16),
        DropdownButtonFormField<String>(
          initialValue: _target,
          decoration: const InputDecoration(labelText: 'المحل'),
          items: [
            for (final t in widget.targets)
              DropdownMenuItem(
                value: t.businessCustomerId,
                child: Text(t.name),
              ),
          ],
          onChanged: _sending ? null : (v) => setState(() => _target = v),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _body,
          enabled: !_sending,
          minLines: 3,
          maxLines: 6,
          maxLength: 2000,
          decoration: const InputDecoration(
            labelText: 'تفاصيل الطلب',
            hintText: 'مثال: أحتاج كيس أرز 25 كجم وزيت 4 لتر',
            alignLabelWithHint: true,
          ),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              _error!,
              style: AppTypography.bodySmall(color: AppColors.error),
            ),
          ),
        FilledButton.icon(
          onPressed: _sending ? null : _send,
          icon: _sending
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.send_rounded),
          label: const Text('إرسال الطلب'),
        ),
      ],
    ),
  );
}
