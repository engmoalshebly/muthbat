import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../app/router/app_routes.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_decorations.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/database/saved_pages.dart';
import '../../../core/security/cloud_session.dart';
import '../../../core/services/cloud_error_text.dart';
import '../../../core/services/file_export_service.dart';
import '../../../core/services/network_status.dart';
import '../../../shared/widgets/offline_note.dart';
import '../../../shared/widgets/top_notice.dart';
import '../../platform_review/platform_review_widgets.dart';
import '../data/support_inbox_repository.dart';
import 'support_inbox_screen.dart';

class AccountServiceRequest {
  const AccountServiceRequest({
    required this.id,
    required this.kind,
    required this.status,
    required this.message,
    required this.createdAt,
    this.response,
    this.handledAt,
  });

  factory AccountServiceRequest.fromMap(Map<String, dynamic> map) =>
      AccountServiceRequest(
        id: map['id'] as String,
        kind: map['kind'] as String,
        status: map['status'] as String,
        message: map['message'] as String? ?? '',
        response: map['response'] as String?,
        createdAt: DateTime.parse(map['created_at'] as String).toLocal(),
        handledAt: DateTime.tryParse(
          map['handled_at'] as String? ?? '',
        )?.toLocal(),
      );

  final String id, kind, status, message;
  final String? response;
  final DateTime createdAt;
  final DateTime? handledAt;

  bool get isOpen => status == 'pending' || status == 'in_progress';

  String get kindLabel => switch (kind) {
    'support' => 'دعم فني',
    'data_export' => 'تصدير بياناتي',
    'account_deletion' => 'حذف الحساب',
    _ => kind,
  };

  String get statusLabel => switch (status) {
    'pending' => 'بانتظار المراجعة',
    'in_progress' => 'قيد المعالجة',
    'completed' => 'مكتمل',
    'cancelled' => 'ملغى',
    _ => status,
  };

  Color get statusColor => switch (status) {
    'pending' => AppColors.warning,
    'in_progress' => AppColors.primary,
    'completed' => AppColors.success,
    _ => AppColors.textMuted,
  };
}

class AccountServiceRepository {
  AccountServiceRepository({SupabaseClient? client})
    : _client = client ?? Supabase.instance.client;
  final SupabaseClient _client;
  static const _timeout = Duration(seconds: 15);

  Future<List<AccountServiceRequest>> list() async {
    final user = _client.auth.currentUser?.id;
    if (user == null) return const [];
    final rows = await _client
        .from('account_service_requests')
        .select()
        .eq('user_id', user)
        .order('created_at', ascending: false)
        .limit(50)
        .timeout(_timeout);
    await SavedPages.write(user, 'support_requests', {'rows': rows});
    return rows.map(AccountServiceRequest.fromMap).toList();
  }

  /// The requests as last read on this device, or null.
  static Future<List<AccountServiceRequest>?> saved() async {
    final page = await SavedPages.read('support_requests');
    return page == null
        ? null
        : SavedPages.rows(
            page['rows'],
          ).map(AccountServiceRequest.fromMap).toList();
  }

  /// Returns the id of the open request of [kind]; the server reuses an
  /// existing open request instead of creating a duplicate.
  Future<String> submit(String kind, String message) async {
    final id = await _client
        .rpc(
          'request_account_service',
          params: {'p_kind': kind, 'p_message': message.trim()},
        )
        .timeout(_timeout);
    return id as String;
  }

  /// The caller's own data as JSON, built by the server on request.
  Future<Map<String, dynamic>> exportMyData() async {
    final data = await _client
        .rpc('export_my_data')
        .timeout(const Duration(seconds: 45));
    return Map<String, dynamic>.from(data as Map);
  }

  static String errorText(Object e) => cloudErrorText(
    e,
    known: const {
      'Daily request limit reached':
          'بلغت الحد اليومي للطلبات (10 طلبات). حاول غدًا.',
      'Message exceeds 2000 characters': 'الرسالة أطول من 2000 حرف.',
      'Open request message limit reached':
          'طلبك المفتوح بلغ حده من الرسائل. انتظر رد الفريق ثم أرسل طلبًا جديدًا.',
      'Invalid request kind': 'نوع الطلب غير صالح.',
    },
  );
}

/// «تواصل مع الدعم» و«صدّر بياناتي» مع متابعة حالة الطلب ورد الفريق.
class AccountServicesScreen extends StatefulWidget {
  const AccountServicesScreen({
    super.key,
    this.initialKind,
    this.repository,
    this.inbox,
  });
  final String? initialKind;
  final AccountServiceRepository? repository;
  final SupportInboxRepository? inbox;

  static Future<void> open(BuildContext context, {String? kind}) =>
      Navigator.of(context).push(
        AppRoutes.accountPage(
          builder: (_) => AccountServicesScreen(initialKind: kind),
        ),
      );

  @override
  State<AccountServicesScreen> createState() => _AccountServicesScreenState();
}

class _AccountServicesScreenState extends State<AccountServicesScreen> {
  late final _repository = widget.repository ?? AccountServiceRepository();
  List<AccountServiceRequest> _requests = const [];
  bool _loading = true;
  String? _error;

  /// Members of the support team also get the way into their inbox.
  bool _agent = false;

  Future<void> _loadAgent() async {
    try {
      final agent = await (widget.inbox ?? SupportInboxRepository()).isAgent();
      if (mounted) setState(() => _agent = agent);
    } catch (_) {
      // Not known now: the page works as for everyone else.
    }
  }

  @override
  void initState() {
    super.initState();
    _loadAgent();
    _load().then((_) {
      // Offline the page itself says so; a form that cannot be sent would
      // only lose what the person writes.
      if (!mounted || _offline || widget.initialKind == null) return;
      widget.initialKind == 'data_export'
          ? _exportNow()
          : _compose(widget.initialKind!);
    });
  }

  bool _offline = false, _signIn = false;

  /// The list was read once, now or on an earlier visit.
  bool _known = false;

  Future<bool> _checkOnline() async {
    final online = await NetworkStatus.isOnline();
    if (mounted) setState(() => _offline = !online);
    return online;
  }

  /// For a step the person asked for: says at once that it needs internet.
  Future<bool> _requireOnline() async {
    final online = await _checkOnline();
    if (!online && mounted) showNeedsInternet(context);
    return online && mounted;
  }

  Future<void> _load() async {
    if (_requests.isEmpty) {
      final saved = await AccountServiceRepository.saved();
      if (!mounted) return;
      if (saved != null) {
        setState(() {
          _requests = saved;
          _loading = false;
          _known = true;
        });
      }
    }
    if (!await _checkOnline()) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = null;
        });
      }
      return;
    }
    try {
      await openCloudSession(injected: widget.repository != null);
      final rows = await _repository.list();
      if (mounted) {
        setState(() {
          _requests = rows;
          _known = true;
          _loading = false;
          _error = null;
        });
      }
    } catch (e) {
      final signIn = await needsSignIn(e);
      if (mounted) {
        setState(() {
          _loading = false;
          _offline = isWaitingForConnection(e);
          _signIn = signIn;
          _error = _offline ? null : AccountServiceRepository.errorText(e);
        });
      }
    }
  }

  bool _exporting = false;

  /// Builds the export now and saves it where the user picks (Downloads by
  /// default); nothing waits on the team.
  Future<void> _exportNow() async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      if (!await _requireOnline()) return;
      final data = await _repository.exportMyData();
      final bytes = utf8.encode(
        const JsonEncoder.withIndent('  ').convert(data),
      );
      final stamp = DateFormat('yyyy-MM-dd').format(DateTime.now());
      if (!mounted) return;
      final saved = await FileExportService.saveToDevice(
        bytes: Uint8List.fromList(bytes),
        fileName: 'muthbat-my-data-$stamp.json',
        mimeType: 'application/json',
      );
      if (saved == null || !mounted) return;
      TopNotice.of(context).showSnackBar(
        SnackBar(
          content: Text('تم حفظ نسخة بياناتك: $saved'),
          backgroundColor: AppColors.success,
        ),
      );
    } catch (e) {
      if (mounted && isWaitingForConnection(e)) {
        showConnectionWait(context, e);
      } else if (mounted) {
        TopNotice.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'تعذر تصدير بياناتك الآن. ${AccountServiceRepository.errorText(e)}',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  AccountServiceRequest? _open(String kind) =>
      _requests.where((r) => r.kind == kind && r.isOpen).firstOrNull;

  Future<void> _compose(String kind) async {
    if (!await _requireOnline() || !mounted) return;
    // A message sent while a request is open is added to that request.
    final existing = _open(kind);
    final sent = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _ComposeSheet(kind: kind, repository: _repository),
    );
    if (sent == true && mounted) {
      await _load();
      if (!mounted) return;
      TopNotice.of(context).showSnackBar(
        SnackBar(
          content: Text(
            existing == null
                ? 'تم إرسال طلبك. ستجد رد الفريق في هذه الصفحة.'
                : 'أُضيفت رسالتك إلى طلبك المفتوح. ستجد رد الفريق في هذه الصفحة.',
          ),
          backgroundColor: AppColors.success,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: AppColors.backgroundLight,
    appBar: AppBar(
      backgroundColor: AppColors.backgroundLight,
      title: const Text('الدعم وطلبات الحساب'),
    ),
    body: RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          OfflineNote(
            _signIn
                ? OfflineNote.signIn
                : 'إرسال الطلبات وتصدير البيانات يحتاجان إنترنت.',
          ),
          if (_agent) ...[
            _ServiceCard(
              icon: Icons.inbox_outlined,
              title: 'صندوق الدعم',
              subtitle: 'لفريق الدعم: قراءة طلبات المستخدمين والرد عليها.',
              onTap: () => SupportInboxScreen.open(context),
            ),
            const SizedBox(height: 10),
          ],
          _ServiceCard(
            icon: Icons.support_agent_rounded,
            title: 'تواصل مع الدعم',
            subtitle: 'اكتب مشكلتك أو استفسارك وسيرد عليك فريق مُثبَت.',
            open: _open('support'),
            onTap: () => _compose('support'),
          ),
          const SizedBox(height: 10),
          _ServiceCard(
            icon: Icons.download_for_offline_outlined,
            title: _exporting ? 'جارٍ تجهيز بياناتك…' : 'صدّر بياناتي',
            subtitle:
                'احصل فورًا على ملف ببياناتك الشخصية: ملفك، وحساباتك كعميل لدى المتاجر وقيودها، واعتراضاتك وطلباتك. أما عملاء متجرك وقيوده فتُصدَّر من «التقارير» في حساب التاجر.',
            open: null,
            onTap: _exporting ? () {} : _exportNow,
          ),
          const SizedBox(height: 22),
          Text(
            'طلباتي السابقة',
            style: AppTypography.titleMedium(color: AppColors.textPrimary),
          ),
          const SizedBox(height: 10),
          if (_loading)
            const Padding(
              padding: EdgeInsets.all(24),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_error != null)
            Column(
              children: [
                Text(_error!, textAlign: TextAlign.center),
                const SizedBox(height: 8),
                OutlinedButton(
                  onPressed: _load,
                  child: const Text('إعادة المحاولة'),
                ),
              ],
            )
          else if (!_known)
            OfflinePlaceholder(
              title: 'تظهر طلباتك وردود الفريق هنا بعد أول اتصال',
              signIn: _signIn,
              onRefresh: _load,
            )
          else if (_requests.isEmpty)
            Text(
              'لم ترسل أي طلب بعد.',
              style: AppTypography.bodySmall(color: AppColors.textSecondary),
            )
          else
            for (final r in _requests) _RequestTile(request: r),
          // Reads again whenever the requests do.
          MyReportsSection(key: ObjectKey(_requests)),
        ],
      ),
    ),
  );
}

class _ServiceCard extends StatelessWidget {
  const _ServiceCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.open,
  });
  final IconData icon;
  final String title, subtitle;
  final VoidCallback onTap;
  final AccountServiceRequest? open;

  @override
  Widget build(BuildContext context) => Material(
    color: AppColors.white,
    shape: RoundedRectangleBorder(
      borderRadius: AppDecorations.roundedMedium,
      side: const BorderSide(color: AppColors.borderLight),
    ),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppColors.primary.withValues(alpha: .09),
                borderRadius: BorderRadius.circular(
                  AppDecorations.radiusControl,
                ),
              ),
              child: Icon(icon, color: AppColors.primary),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: AppTypography.titleSmall(
                      color: AppColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: AppTypography.caption(
                      color: AppColors.textSecondary,
                    ),
                  ),
                  if (open != null) ...[
                    const SizedBox(height: 6),
                    Text(
                      'طلب مفتوح • ${open!.statusLabel}',
                      style: AppTypography.caption(
                        color: open!.statusColor,
                      ).copyWith(fontWeight: FontWeight.w500),
                    ),
                  ],
                ],
              ),
            ),
            const Icon(Icons.chevron_right_rounded, color: AppColors.textMuted),
          ],
        ),
      ),
    ),
  );
}

class _RequestTile extends StatelessWidget {
  const _RequestTile({required this.request});
  final AccountServiceRequest request;

  @override
  Widget build(BuildContext context) {
    final date = DateFormat('yyyy/MM/dd - hh:mm a', 'ar');
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.white,
        borderRadius: AppDecorations.roundedMedium,
        border: Border.all(color: AppColors.borderLight),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  request.kindLabel,
                  style: AppTypography.titleSmall(color: AppColors.textPrimary),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: request.statusColor.withValues(alpha: .1),
                  borderRadius: BorderRadius.circular(
                    AppDecorations.radiusSmall,
                  ),
                ),
                child: Text(
                  request.statusLabel,
                  style: AppTypography.caption(
                    color: request.statusColor,
                  ).copyWith(fontWeight: FontWeight.w500),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            date.format(request.createdAt),
            style: AppTypography.caption(color: AppColors.textMuted),
          ),
          if (request.message.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              request.message,
              style: AppTypography.bodySmall(color: AppColors.textSecondary),
            ),
          ],
          if (request.response?.trim().isNotEmpty == true) ...[
            const Divider(height: 20),
            Row(
              children: [
                const Icon(
                  Icons.support_agent_rounded,
                  size: 16,
                  color: AppColors.primary,
                ),
                const SizedBox(width: 6),
                Text(
                  'رد فريق الدعم',
                  style: AppTypography.caption(
                    color: AppColors.primary,
                  ).copyWith(fontWeight: FontWeight.w500),
                ),
                if (request.handledAt != null) ...[
                  const Spacer(),
                  Text(
                    date.format(request.handledAt!),
                    style: AppTypography.caption(color: AppColors.textMuted),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 4),
            SelectableText(
              request.response!,
              style: AppTypography.bodySmall(color: AppColors.textPrimary),
            ),
          ] else if (request.isOpen) ...[
            const SizedBox(height: 8),
            Text(
              'سيظهر رد الفريق هنا فور معالجة الطلب.',
              style: AppTypography.caption(color: AppColors.textMuted),
            ),
          ],
        ],
      ),
    );
  }
}

class _ComposeSheet extends StatefulWidget {
  const _ComposeSheet({required this.kind, required this.repository});
  final String kind;
  final AccountServiceRepository repository;

  @override
  State<_ComposeSheet> createState() => _ComposeSheetState();
}

class _ComposeSheetState extends State<_ComposeSheet> {
  final _message = TextEditingController();
  bool _sending = false;
  String? _error;

  bool get _support => widget.kind == 'support';

  @override
  void dispose() {
    _message.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final text = _message.text.trim();
    if (_support && text.length < 5) {
      setState(() => _error = 'اكتب وصفًا واضحًا للمشكلة (5 أحرف على الأقل).');
      return;
    }
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await widget.repository.submit(widget.kind, text);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        final waiting = isWaitingForConnection(e);
        setState(() {
          _sending = false;
          _error = waiting ? null : AccountServiceRepository.errorText(e);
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
          _support ? 'تواصل مع الدعم' : 'طلب تصدير بياناتي',
          style: AppTypography.titleMedium(color: AppColors.textPrimary),
        ),
        const SizedBox(height: 4),
        Text(
          _support
              ? 'صف المشكلة بالتفصيل: ما الذي حاولت فعله، وماذا ظهر لك.'
              : 'سيجهّز الفريق نسخة من بياناتك ويرسلها إليك عبر وسيلة التواصل المعتمدة في حسابك.',
          style: AppTypography.caption(color: AppColors.textSecondary),
        ),
        const SizedBox(height: 14),
        TextField(
          controller: _message,
          enabled: !_sending,
          minLines: 3,
          maxLines: 7,
          maxLength: 2000,
          decoration: InputDecoration(
            labelText: _support ? 'رسالتك' : 'ملاحظات (اختياري)',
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
