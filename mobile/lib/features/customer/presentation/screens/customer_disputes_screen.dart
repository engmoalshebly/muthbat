import '../../../../core/formatting/entry_description.dart';
import 'package:muthbat/app/theme/app_decorations.dart';
import 'package:muthbat/shared/widgets/top_notice.dart';
import 'package:muthbat/core/formatting/date_display.dart';
import 'package:muthbat/core/finance/currency_info.dart';
import 'package:muthbat/app/theme/app_scale.dart';
import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import '../../../../app/theme/app_colors.dart';
import '../../../../app/theme/app_typography.dart';
import '../../../../core/database/app_database.dart';
import '../../../../core/security/cloud_session.dart';
import '../../../../core/services/push_notification_service.dart';
import '../../../../core/services/cloud_error_text.dart';
import '../../../../shared/widgets/offline_note.dart';
import '../../data/customer_disputes_repository.dart';
import '../../data/customer_outbox.dart';
import '../../data/customer_repository.dart';
import '../../../platform_review/platform_review_widgets.dart';
import '../../../../shared/widgets/dispute_timeline_section.dart';
import '../../../../shared/widgets/account_components.dart';
import '../../../../shared/widgets/home_components.dart';
import '../../../../shared/widgets/thread_components.dart';

String simpleCustomerDisputeStatus(String? status) => switch (status) {
  'awaiting_customer' => 'التاجر يحتاج توضيحًا منك',
  'accepted' => 'وافق التاجر • أُلغي أثر العملية',
  'partially_accepted' => 'وافق التاجر • صُحح المبلغ',
  'rejected' => 'لم يوافق التاجر • المبلغ لم يتغير',
  'closed' => 'انتهى الطلب',
  _ => 'وصل طلبك • ننتظر رد التاجر',
};

class CustomerDisputesScreen extends StatefulWidget {
  const CustomerDisputesScreen({
    super.key,
    this.disputeId,
    this.entryId,
    this.repository,
    this.actions,
    this.refreshOnOpen = true,
  });
  final String? disputeId, entryId;
  final CustomerDisputesRepository? repository;
  final CustomerRepository? actions;
  final bool refreshOnOpen;
  @override
  State<CustomerDisputesScreen> createState() => _CustomerDisputesScreenState();
}

class _CustomerDisputesScreenState extends State<CustomerDisputesScreen>
    with WidgetsBindingObserver {
  late final _owner = AppDatabase.instance.accountId;
  late final _repository = widget.repository ?? CustomerDisputesRepository();
  late final _actions = widget.actions ?? CustomerRepository();
  final _reply = TextEditingController();
  List<Map<String, dynamic>> _rows = [], _queue = [];
  bool _loading = true, _syncing = false, _sending = false;
  String? _error, _selected;
  bool _offline = false, _signIn = false;
  bool _showClosed = false;
  bool _entrySelectionResolved = false;
  int _version = 0;
  bool get _current =>
      mounted && _owner != null && AppDatabase.instance.accountId == _owner;
  @override
  void initState() {
    super.initState();
    _selected = widget.disputeId;
    WidgetsBinding.instance.addObserver(this);
    CustomerDisputesRepository.changes.addListener(_reload);
    CustomerOutbox.changes.addListener(_reload);
    unawaited(_load());
    if (widget.refreshOnOpen) unawaited(_sync());
  }

  void _reload() => unawaited(_load());
  Future<void> _load() async {
    if (!_current) return;
    final version = ++_version;
    try {
      final rows = await _repository.local(_owner!);
      final queue = await _actions.pendingActions();
      if (!_current || version != _version) return;
      setState(() {
        _rows = rows;
        _queue = queue
            .where(
              (a) => {'dispute', 'dispute_reply'}.contains(_payload(a)['kind']),
            )
            .toList();
        if (!_entrySelectionResolved &&
            _selected == null &&
            widget.entryId != null) {
          _selected =
              rows
                      .where((r) => r['entry_id'] == widget.entryId)
                      .firstOrNull?['id']
                  as String?;
          _entrySelectionResolved = _selected != null;
        }
        _loading = false;
        if (_error == 'تعذر قراءة الاعتراضات المحفوظة. أعد المحاولة.') {
          _error = null;
        }
      });
    } catch (_) {
      if (_current) {
        setState(() {
          _loading = false;
          _error = 'تعذر قراءة الاعتراضات المحفوظة. أعد المحاولة.';
        });
      }
    }
  }

  Map<String, dynamic> _payload(Map<String, dynamic> action) =>
      Map<String, dynamic>.from(jsonDecode(action['payload'] as String));
  Future<void> _sync() async {
    if (!_current || _syncing) return;
    setState(() {
      _syncing = true;
      _error = null;
    });
    try {
      await _actions.flushOutbox();
      if (!_current) return;
      await _repository.sync(_owner!);
      if (_current) _offline = _signIn = false;
    } catch (e) {
      final signIn = await needsSignIn(e);
      // Offline the saved replies stay on screen and are sent later.
      if (_current && isWaitingForConnection(e)) {
        setState(() {
          _offline = true;
          _signIn = signIn;
        });
      } else if (_current) {
        setState(
          () => _error = 'تعذر تحديث الرد الآن. طلباتك محفوظة؛ حاول لاحقًا.',
        );
      }
    } finally {
      if (_current) {
        setState(() => _syncing = false);
        await _load();
      }
    }
  }

  Future<void> _send(String id) async {
    if (!_current || _sending || _reply.text.trim().isEmpty) return;
    setState(() => _sending = true);
    try {
      await _actions.replyToDispute(id, _reply.text);
      if (!_current) return;
      _reply.clear();
      PushNotificationService.instance.changes.value++;
      await _load();
      if (_current) unawaited(_sync());
    } catch (e) {
      if (mounted && _current) {
        TopNotice.of(
          context,
        ).showSnackBar(SnackBar(content: Text(_actions.friendlyError(e))));
      }
    } finally {
      if (_current) setState(() => _sending = false);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_sync());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    CustomerDisputesRepository.changes.removeListener(_reload);
    CustomerOutbox.changes.removeListener(_reload);
    _reply.dispose();
    super.dispose();
  }

  String _date(Object? value) {
    final parsed = DateTime.tryParse(value?.toString() ?? '');
    return parsed == null ? '' : formatDateTime(parsed);
  }

  DateTime? _time(Object? value) =>
      DateTime.tryParse(value?.toString() ?? '')?.toLocal();

  String _money(Object? amount, Object? currency) => amount == null
      ? '—'
      : formatMoneyAmount(num.tryParse('$amount') ?? 0, '${currency ?? ''}');

  (Color, IconData) _statusStyle(String? status) => switch (status) {
    'awaiting_customer' => (
      AppColors.warningStrong,
      Icons.help_outline_rounded,
    ),
    'accepted' || 'partially_accepted' => (
      AppColors.success,
      Icons.check_circle_outline_rounded,
    ),
    'rejected' => (AppColors.error, Icons.cancel_outlined),
    'closed' => (AppColors.textMuted, Icons.lock_outline_rounded),
    _ => (AppColors.warning, Icons.hourglass_top_rounded),
  };

  void _showList() {
    _reply.clear();
    setState(() {
      _selected = null;
      _entrySelectionResolved = true;
    });
  }

  Widget _status(String? status) {
    final (color, icon) = _statusStyle(status);
    return StatusPill(
      simpleCustomerDisputeStatus(status),
      color: color,
      icon: icon,
    );
  }

  Widget _label(String text) => Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: Text(text, style: AppTypography.caption(color: AppColors.textMuted)),
  );

  Widget _messageBubble(Map<String, dynamic> message) {
    final workspace = message['sender_workspace'] as String?;
    final fromCustomer =
        workspace == 'customer' ||
        (workspace == null && message['sender_user_id'] == _owner);
    return ThreadBubble(
      body: message['message']?.toString() ?? '',
      mine: fromCustomer,
      sender: fromCustomer ? 'أنت' : 'التاجر',
      time: _time(message['created_at']),
    );
  }

  /// A reply still on this device: shown in the conversation as sending, or
  /// as failed with the reason and a retry button.
  Widget _pendingReply(Map<String, dynamic> action) {
    final payload = _payload(action);
    final failed = action['status'] == 'failed';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ThreadBubble(
          body: payload['message']?.toString() ?? '',
          mine: true,
          sender: 'أنت',
          sending: !failed,
          failed: failed,
          onRetry: failed && !_syncing ? () => _retry(action) : null,
        ),
        _pendingNote(action),
      ],
    );
  }

  Future<void> _retry(Map<String, dynamic> action) async {
    await _actions.retryAction(action['id'] as String);
    if (_current) unawaited(_sync());
  }

  /// Lets the customer fix an objection the server refused and send it again.
  Future<void> _revise(Map<String, dynamic> action) async {
    final text = await showThreadTextDialog(
      context,
      title: 'تعديل الاعتراض',
      subtitle: 'صحّح التوضيح ثم أرسله للتاجر مرة أخرى',
      icon: Icons.edit_note_rounded,
      label: 'ماذا تريد أن تقول للتاجر؟',
      confirmLabel: 'إرسال للتاجر',
      initialText: _payload(action)['description']?.toString() ?? '',
      minLength: 5,
      tooShortMessage: 'اكتب توضيحًا أوضح (5 أحرف على الأقل)',
    );
    if (text == null || !_current) return;
    await _actions.reviseDispute(action['id'] as String, text);
    if (_current) unawaited(_sync());
  }

  Future<void> _discard(Map<String, dynamic> action) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('حذف الطلب غير المرسل؟'),
        content: const Text(
          'لم يصل هذا الطلب إلى التاجر. سيُحذف من جهازك فقط، ويمكنك كتابة طلب جديد.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('تراجع'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.error),
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('حذف'),
          ),
        ],
      ),
    );
    if (ok != true || !_current) return;
    await _actions.discardAction(action['id'] as String);
    await _load();
  }

  Widget _pendingNote(Map<String, dynamic> action) {
    final failed = action['status'] == 'failed';
    final error = action['error']?.toString();
    // Some refusals are about the request itself; sending it again cannot
    // succeed, so only deleting it is offered.
    final resendable = !CustomerRepository.isFinalRefusal(error);
    final editable = failed && _payload(action)['kind'] == 'dispute';
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 4, bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            !failed
                ? 'طلبك محفوظ. سنرسله عند توفر الإنترنت.'
                : resendable
                ? 'لم نتمكن من الإرسال. اضغط «إرسال مرة أخرى».'
                : 'لا يمكن إرسال هذا الطلب كما هو. عدّله ثم أرسله.',
            style: AppTypography.caption(
              color: failed ? AppColors.error : AppColors.textMuted,
            ),
          ),
          if (failed) ...[
            const SizedBox(height: 2),
            Text(
              error ?? 'تعذر إرسال الطلب',
              style: AppTypography.caption(color: AppColors.error),
            ),
            Wrap(
              spacing: 4,
              children: [
                if (resendable)
                  TextButton.icon(
                    onPressed: _syncing ? null : () => _retry(action),
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      visualDensity: VisualDensity.compact,
                    ),
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('إرسال مرة أخرى'),
                  ),
                if (editable)
                  TextButton.icon(
                    onPressed: _syncing ? null : () => _revise(action),
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      visualDensity: VisualDensity.compact,
                    ),
                    icon: const Icon(Icons.edit_outlined, size: 18),
                    label: const Text('تعديل وإرسال'),
                  ),
                TextButton.icon(
                  onPressed: _syncing ? null : () => _discard(action),
                  style: TextButton.styleFrom(
                    foregroundColor: AppColors.error,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    visualDensity: VisualDensity.compact,
                  ),
                  icon: const Icon(Icons.delete_outline_rounded, size: 18),
                  label: const Text('حذف'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  /// A new objection that has not reached the server yet.
  Widget _pendingDispute(Map<String, dynamic> action) {
    final payload = _payload(action);
    final failed = action['status'] == 'failed';
    final color = failed ? AppColors.error : AppColors.warning;
    return ThreadCard(
      borderColor: color.withValues(alpha: .35),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                failed
                    ? Icons.error_outline_rounded
                    : Icons.cloud_upload_outlined,
                color: color,
                size: 20,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  failed ? 'لم يُرسل اعتراضك' : 'اعتراض بانتظار الإرسال',
                  style: AppTypography.titleSmall(color: AppColors.textPrimary),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            payload['message']?.toString() ??
                payload['description']?.toString() ??
                '',
            style: AppTypography.bodySmall(color: AppColors.textPrimary),
          ),
          const SizedBox(height: 4),
          _pendingNote(action),
        ],
      ),
    );
  }

  Widget _summary(Map<String, dynamic> dispute) {
    final entry = Map<String, dynamic>.from(dispute['entry'] as Map? ?? {});
    final status = dispute['status'] as String?;
    final (color, _) = _statusStyle(status);
    return ThreadCard(
      padding: const EdgeInsets.all(AppSpace.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: .1),
                  borderRadius: BorderRadius.circular(
                    AppDecorations.radiusControl,
                  ),
                ),
                child: Icon(
                  Icons.receipt_long_outlined,
                  color: color,
                  size: 20,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'العملية المعترض عليها',
                      style: AppTypography.caption(color: AppColors.textMuted),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      entry['description'] == null
                          ? 'عملية مسجلة'
                          : readableEntryDescription(entry['description']),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.titleSmall(
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Text(
            _money(entry['amount'], entry['currency_code']),
            style: const TextStyle(
              fontSize: AppTypeSize.amount,
              fontWeight: FontWeight.w700,
              color: AppColors.textPrimary,
            ),
          ),
          if (_date(entry['occurred_at']).isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              _date(entry['occurred_at']),
              style: AppTypography.caption(color: AppColors.textMuted),
            ),
          ],
          const SizedBox(height: 12),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: _status(status),
          ),
        ],
      ),
    );
  }

  Widget _request(Map<String, dynamic> dispute) => ThreadCard(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _label('طلبك'),
        Text(
          dispute['description']?.toString() ?? '',
          style: const TextStyle(
            fontSize: AppTypeSize.detail,
            height: 1.6,
            color: AppColors.textPrimary,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          'أُرسل في ${_date(dispute['created_at'])}',
          style: AppTypography.caption(color: AppColors.textMuted),
        ),
      ],
    ),
  );

  Widget _amountRow(String label, String value, {bool strong = false}) =>
      Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: AppTypography.bodySmall(color: AppColors.textSecondary),
              ),
            ),
            Text(
              value,
              style: TextStyle(
                fontSize: AppTypeSize.detail,
                fontWeight: strong ? FontWeight.w700 : FontWeight.w500,
                color: strong ? AppColors.success : AppColors.textPrimary,
                decoration: strong ? null : TextDecoration.lineThrough,
              ),
            ),
          ],
        ),
      );

  Widget _decision(Map<String, dynamic> dispute) {
    final entry = Map<String, dynamic>.from(dispute['entry'] as Map? ?? {});
    final currency = entry['currency_code'];
    final status = dispute['status'] as String?;
    final (color, icon) = _statusStyle(status);
    final outcome = switch (status) {
      'accepted' =>
        'وافق التاجر وألغى أثر هذه العملية. سيظهر التحديث في كشف حسابك.',
      'partially_accepted' =>
        'صحح التاجر المبلغ. سيظهر المبلغ الجديد في كشف حسابك.',
      'rejected' => 'لم يتغير مبلغ العملية. يمكنك مراجعة سبب القرار أعلاه.',
      _ => null,
    };
    return ThreadCard(
      color: color.withValues(alpha: .04),
      borderColor: color.withValues(alpha: .3),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(icon, size: 18, color: color),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'رد التاجر',
                  style: AppTypography.titleSmall(color: AppColors.textPrimary),
                ),
              ),
            ],
          ),
          if (dispute['resolution_note'] != null) ...[
            const SizedBox(height: 8),
            Text(
              '${dispute['resolution_note']}',
              style: const TextStyle(
                fontSize: AppTypeSize.detail,
                height: 1.6,
                color: AppColors.textPrimary,
              ),
            ),
          ],
          if (status == 'partially_accepted' &&
              dispute['corrected_amount'] != null) ...[
            const SizedBox(height: 6),
            _amountRow('المبلغ قبل التصحيح', _money(entry['amount'], currency)),
            _amountRow(
              'المبلغ بعد التصحيح',
              _money(dispute['corrected_amount'], currency),
              strong: true,
            ),
          ],
          if (outcome != null) ...[
            const SizedBox(height: 8),
            Text(
              outcome,
              style: AppTypography.bodySmall(color: AppColors.textSecondary),
            ),
          ],
          if (dispute['resolved_at'] != null) ...[
            const SizedBox(height: 8),
            Text(
              'تاريخ القرار: ${_date(dispute['resolved_at'])}',
              style: AppTypography.caption(color: AppColors.textMuted),
            ),
          ],
        ],
      ),
    );
  }

  Widget _detail(Map<String, dynamic> dispute) {
    final pending = _queue
        .where((a) => _payload(a)['target_id'] == dispute['id'])
        .toList();
    final status = dispute['status'] as String?;
    final open = customerDisputeOpen(status);
    final messages = List<Map<String, dynamic>>.from(
      dispute['messages'] as List? ?? [],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _summary(dispute),
        _request(dispute),
        if (!open || dispute['resolution_note'] != null) _decision(dispute),
        if (dispute['id'] != null) ...[
          DisputeTimelineSection(
            // Reloads the events when the status or the conversation changes.
            key: ValueKey('${dispute['id']}-$status-${messages.length}'),
            disputeId: dispute['id'].toString(),
          ),
          DisputeEscalationSection(
            key: ValueKey('escalation-${dispute['id']}-$status'),
            disputeId: dispute['id'].toString(),
            workspace: 'customer',
          ),
        ],
        const SizedBox(height: 14),
        const HomeSectionTitle('المحادثة مع التاجر', inset: false),
        const SizedBox(height: 10),
        if (messages.isEmpty && pending.isEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Text(
              open
                  ? 'لا توجد رسائل بعد. إن طلب التاجر توضيحًا سيظهر هنا.'
                  : 'لم يرسل التاجر رسائل إضافية.',
              style: AppTypography.bodySmall(color: AppColors.textMuted),
            ),
          ),
        for (final message in messages) _messageBubble(message),
        ...pending.map(_pendingReply),
      ],
    );
  }

  Widget _composer(Map<String, dynamic> dispute) {
    final pending = _queue.any(
      (a) => _payload(a)['target_id'] == dispute['id'],
    );
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: ThreadComposer(
        controller: _reply,
        hint: 'اكتب ردك للتاجر…',
        tooltip: 'إرسال الرسالة',
        maxLength: 4000,
        enabled: !_sending && !pending,
        sending: _sending,
        onSend: () => _send(dispute['id'] as String),
        above: [
          if (pending)
            const ComposerBanner(
              icon: Icons.schedule_rounded,
              text: 'سنرسل رسالتك السابقة أولًا، ثم يمكنك الكتابة مجددًا.',
              color: AppColors.warning,
            ),
        ],
      ),
    );
  }

  Widget _listItem(Map<String, dynamic> dispute) {
    final entry = Map<String, dynamic>.from(dispute['entry'] as Map? ?? {});
    final status = dispute['status'] as String?;
    final (color, _) = _statusStyle(status);
    final created = _time(dispute['created_at']);
    return ThreadListCard(
      icon: Icons.storefront_outlined,
      accent: color,
      highlight: status == 'awaiting_customer',
      title: dispute['business_name']?.toString() ?? 'المتجر',
      subtitle: dispute['description']?.toString() ?? '',
      amount: _money(entry['amount'], entry['currency_code']),
      time: created == null ? null : threadTimeLabel(created),
      status: _status(status),
      onTap: () => setState(() {
        _reply.clear();
        _selected = dispute['id'] as String;
      }),
    );
  }

  Widget _errorBanner() => ThreadCard(
    color: AppColors.warningLight,
    borderColor: AppColors.warning.withValues(alpha: .25),
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
    child: Row(
      children: [
        const Icon(Icons.cloud_off_rounded, size: 18, color: AppColors.warning),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            _error!,
            style: AppTypography.bodySmall(color: AppColors.textPrimary),
          ),
        ),
      ],
    ),
  );

  List<Widget> _list() {
    final open = _rows
        .where((r) => customerDisputeOpen(r['status'] as String?))
        .toList();
    final closed = _rows
        .where((r) => !customerDisputeOpen(r['status'] as String?))
        .toList();
    final shown = _showClosed ? closed : open;
    final queued = _queue.where((a) => _payload(a)['kind'] == 'dispute');
    return [
      if (_selected != null)
        ThreadCard(
          child: Text(
            'لم تُحمّل تفاصيل هذا الاعتراض بعد، أو تغير الوصول إليه. حدّث الصفحة عند الاتصال.',
            style: AppTypography.bodySmall(color: AppColors.textSecondary),
          ),
        ),
      if (_rows.isNotEmpty) ...[
        SegmentedPills<bool>(
          options: [
            (false, 'المفتوحة (${open.length})'),
            (true, 'المنتهية (${closed.length})'),
          ],
          selected: _showClosed,
          onSelected: (value) => setState(() => _showClosed = value),
        ),
        const SizedBox(height: 12),
      ],
      ...queued.map(_pendingDispute),
      if (_rows.isEmpty && _queue.isEmpty)
        const ThreadEmptyState(
          icon: Icons.fact_check_outlined,
          title: 'لا توجد طلبات بعد',
          message:
              'إذا وجدت خطأ في عملية، افتحها واضغط «اعتراض». سنعرض رد التاجر هنا.',
        )
      else if (_rows.isNotEmpty && shown.isEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 24),
          child: Text(
            _showClosed
                ? 'لا توجد اعتراضات منتهية.'
                : 'لا توجد اعتراضات مفتوحة. كل حساباتك واضحة.',
            textAlign: TextAlign.center,
            style: AppTypography.bodySmall(color: AppColors.textMuted),
          ),
        ),
      ...shown.map(_listItem),
      ..._queue
          .where((a) => _payload(a)['kind'] == 'dispute_reply')
          .map(_pendingReply),
    ];
  }

  @override
  Widget build(BuildContext context) {
    if (!_current) {
      return const Scaffold(
        body: Center(child: Text('افتح طلباتك من حسابك الحالي.')),
      );
    }
    final selected = _rows.where((r) => r['id'] == _selected).firstOrNull;
    return PopScope(
      canPop: _selected == null,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop && mounted) _showList();
      },
      child: Scaffold(
        backgroundColor: AppColors.backgroundLight,
        appBar: AppBar(
          elevation: 0,
          scrolledUnderElevation: 0,
          backgroundColor: AppColors.backgroundLight,
          centerTitle: false,
          toolbarHeight:
              64 + (MediaQuery.textScalerOf(context).scale(16) - 16) * 2,
          titleSpacing: 4,
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                selected != null ? 'متابعة طلبك' : 'اعتراضاتي وردود المتاجر',
                style: const TextStyle(
                  fontSize: AppTypeSize.action,
                  fontWeight: FontWeight.w700,
                  color: AppColors.textPrimary,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                selected != null
                    ? selected['business_name']?.toString() ?? 'المتجر'
                    : 'اعتراضاتك وردود التجار',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: AppTypeSize.caption,
                  color: AppColors.textMuted,
                  height: 1.5,
                ),
              ),
            ],
          ),
          leading: _selected == null ? null : BackButton(onPressed: _showList),
          actions: [
            IconButton(
              onPressed: _syncing ? null : () => unawaited(_sync()),
              style: pageActionStyle,
              icon: _syncing
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh_rounded),
              tooltip: 'تحديث الطلبات',
            ),
            const SizedBox(width: 12),
          ],
        ),
        bottomNavigationBar:
            selected != null &&
                customerDisputeOpen(selected['status'] as String?)
            ? _composer(selected)
            : null,
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : RefreshIndicator(
                onRefresh: () async {
                  unawaited(_sync());
                  await _load();
                },
                child: ListView(
                  key: ValueKey(_selected ?? 'dispute-list'),
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
                  children: [
                    if (_error != null)
                      _errorBanner()
                    else if (_offline)
                      OfflineNote(
                        _signIn
                            ? OfflineNote.signIn
                            : 'نعرض المحفوظ على جهازك. يتحدث وتُرسل طلباتك تلقائيًا عند الاتصال.',
                      ),
                    if (selected != null) _detail(selected) else ..._list(),
                  ],
                ),
              ),
      ),
    );
  }
}
