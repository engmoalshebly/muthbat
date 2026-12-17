import 'dart:async';

import 'package:flutter/material.dart';

import '../../../app/router/app_routes.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_decorations.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/database/app_database.dart';
import '../../../shared/widgets/top_notice.dart';
import '../data/shop_request_repository.dart';
import 'shop_request_chat_screen.dart';
import 'shop_request_widgets.dart';

/// A relationship the customer can send a request to.
class ShopRequestTarget {
  const ShopRequestTarget({required this.businessCustomerId, required this.name});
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
  String _filter = 'open';
  Timer? _poll;

  @override
  void initState() {
    super.initState();
    _load();
    _poll = Timer.periodic(const Duration(seconds: 30), (_) => _load(silent: true));
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent && mounted) setState(() => _loading = _requests.isEmpty);
    try {
      final rows = widget.isCustomer
          ? await _repository.customerRequests(
              businessCustomerId: widget.businessCustomerId,
            )
          : await _repository.merchantRequests(
              widget.businessId!,
              businessCustomerId: widget.businessCustomerId,
            );
      final names = widget.isCustomer
          ? {
              for (final t in widget.targets!) t.businessCustomerId: t.name,
            }
          : await _merchantNames(rows.map((r) => r.businessCustomerId));
      if (!mounted) return;
      setState(() {
        _requests = rows;
        _names = names;
        _error = null;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        if (!silent || _requests.isEmpty) {
          _error = ShopRequestRepository.errorText(e);
        }
      });
    }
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
        result[row['id'] as String] = row['local_display_name'] as String? ?? '';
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
    'open' => _requests.where((r) => ShopRequestStatus.isOpen(r.status)).toList(),
    'closed' => _requests.where((r) => !ShopRequestStatus.isOpen(r.status)).toList(),
    _ => _requests,
  };

  Future<void> _openRequest(ShopRequest request) async {
    await Navigator.of(context).push(
      AppRoutes.accountPage(
        builder: (_) => ShopRequestChatScreen(
          requestId: request.id,
          workspace: widget.workspace,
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
        const SnackBar(content: Text('لا يوجد محل مرتبط بحسابك لإرسال طلب إليه.')),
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
        repository: _repository,
      ),
    );
    if (created == null || !mounted) return;
    await _load(silent: true);
    if (!mounted) return;
    final request = _requests.where((r) => r.id == created).firstOrNull;
    if (request != null) await _openRequest(request);
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.title ??
        (widget.isCustomer ? 'طلباتي للمحلات' : 'طلبات العملاء');
    return Scaffold(
      backgroundColor: AppColors.backgroundLight,
      appBar: AppBar(
        backgroundColor: AppColors.backgroundLight,
        title: Text(title),
        actions: [
          IconButton(
            tooltip: 'تحديث',
            onPressed: () => _load(),
            icon: const Icon(Icons.refresh_rounded),
          ),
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
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: SegmentedButton<String>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: 'open', label: Text('المفتوحة')),
                ButtonSegment(value: 'closed', label: Text('المنتهية')),
                ButtonSegment(value: 'all', label: Text('الكل')),
              ],
              selected: {_filter},
              onSelectionChanged: (s) => setState(() => _filter = s.first),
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
      return _Empty(
        icon: Icons.cloud_off_rounded,
        title: 'تعذر تحميل الطلبات',
        subtitle: _error!,
        action: FilledButton(onPressed: _load, child: const Text('إعادة المحاولة')),
      );
    }
    final rows = _visible;
    if (rows.isEmpty) {
      return RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          children: [
            const SizedBox(height: 60),
            _Empty(
              icon: Icons.storefront_outlined,
              title: widget.isCustomer ? 'لا توجد طلبات' : 'لا توجد طلبات واردة',
              subtitle: widget.isCustomer
                  ? 'أرسل طلبًا للمحل، مثل طلب بضاعة أو استفسار عن حسابك، وتابع الرد هنا.'
                  : 'ستظهر هنا طلبات عملائك ومراسلاتهم، ويمكنك قبولها أو رفضها والرد عليها.',
            ),
          ],
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.separated(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
        itemCount: rows.length,
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (_, i) {
          final r = rows[i];
          final name = _names[r.businessCustomerId];
          return Material(
            color: AppColors.white,
            shape: RoundedRectangleBorder(
              borderRadius: AppDecorations.roundedMedium,
              side: const BorderSide(color: AppColors.borderLight),
            ),
            clipBehavior: Clip.antiAlias,
            child: ListTile(
              onTap: () => _openRequest(r),
              contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              leading: CircleAvatar(
                backgroundColor: shopStatusColor(r.status).withValues(alpha: .12),
                child: Icon(
                  widget.isCustomer ? Icons.storefront_outlined : Icons.person_outline,
                  color: shopStatusColor(r.status),
                ),
              ),
              title: Text(
                name?.isNotEmpty == true
                    ? name!
                    : (widget.isCustomer ? 'المحل' : 'عميل'),
                style: AppTypography.titleSmall(color: AppColors.textPrimary),
              ),
              subtitle: Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Text(
                  r.subject,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: AppTypography.caption(color: AppColors.textSecondary),
                ),
              ),
              trailing: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  ShopStatusChip(r.status),
                  const SizedBox(height: 4),
                  Text(
                    shopTimeLabel(r.updatedAt),
                    style: AppTypography.caption(color: AppColors.textMuted),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.action,
  });
  final IconData icon;
  final String title, subtitle;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(28),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 44, color: AppColors.primary),
          const SizedBox(height: 12),
          Text(title, style: AppTypography.titleMedium(color: AppColors.textPrimary)),
          const SizedBox(height: 6),
          Text(
            subtitle,
            textAlign: TextAlign.center,
            style: AppTypography.bodySmall(color: AppColors.textSecondary),
          ),
          if (action != null) ...[const SizedBox(height: 16), action!],
        ],
      ),
    ),
  );
}

class _NewRequestSheet extends StatefulWidget {
  const _NewRequestSheet({
    required this.targets,
    required this.repository,
    this.initialTarget,
  });
  final List<ShopRequestTarget> targets;
  final ShopRequestRepository repository;
  final String? initialTarget;

  @override
  State<_NewRequestSheet> createState() => _NewRequestSheetState();
}

class _NewRequestSheetState extends State<_NewRequestSheet> {
  final _body = TextEditingController();
  // Stable across retries so a timed-out send never creates two requests.
  final _requestId = ShopRequestRepository.newId();
  final _messageId = ShopRequestRepository.newId();
  late String? _target = widget.targets.any(
    (t) => t.businessCustomerId == widget.initialTarget,
  )
      ? widget.initialTarget
      : (widget.targets.length == 1 ? widget.targets.single.businessCustomerId : null);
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
      await widget.repository.createRequest(
        requestId: _requestId,
        messageId: _messageId,
        businessCustomerId: _target!,
        body: text,
      );
      if (mounted) Navigator.pop(context, _requestId);
    } catch (e) {
      if (mounted) {
        setState(() {
          _sending = false;
          _error = ShopRequestRepository.errorText(e);
        });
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
        Text('طلب جديد للمحل', style: AppTypography.titleMedium(color: AppColors.textPrimary)),
        const SizedBox(height: 4),
        Text(
          'يصل الطلب للتاجر مع إشعار، ويمكنكما المراسلة حوله حتى يُكمل.',
          style: AppTypography.caption(color: AppColors.textSecondary),
        ),
        const SizedBox(height: 16),
        DropdownButtonFormField<String>(
          initialValue: _target,
          decoration: const InputDecoration(labelText: 'المحل'),
          items: [
            for (final t in widget.targets)
              DropdownMenuItem(value: t.businessCustomerId, child: Text(t.name)),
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
            child: Text(_error!, style: AppTypography.bodySmall(color: AppColors.error)),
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
