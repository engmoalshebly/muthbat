import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_decorations.dart';
import '../../../app/theme/app_scale.dart';
import '../../../app/theme/app_typography.dart';
import '../../../shared/widgets/thread_components.dart';
import '../../../shared/widgets/top_notice.dart';
import '../data/shop_request_repository.dart';
import 'shop_request_widgets.dart';

/// Conversation around a single shop request, for both sides.
class ShopRequestChatScreen extends StatefulWidget {
  const ShopRequestChatScreen({
    super.key,
    required this.requestId,
    required this.workspace,
    this.counterpartName,
    this.repository,
  });

  final String requestId;
  final String workspace; // 'customer' | 'merchant'
  final String? counterpartName;
  final ShopRequestRepository? repository;

  @override
  State<ShopRequestChatScreen> createState() => _ShopRequestChatScreenState();
}

class _PendingSend {
  _PendingSend(this.body, this.replyTo, this.entry)
    : id = ShopRequestRepository.newId();
  final String id, body;
  final String? replyTo;
  final ShopLinkedEntry? entry;
  bool failed = false;
}

class _ShopRequestChatScreenState extends State<ShopRequestChatScreen> {
  late final _repository = widget.repository ?? ShopRequestRepository();
  final _input = TextEditingController();
  final _scroll = ScrollController();
  ShopRequest? _request;
  List<ShopMessage> _messages = const [];
  Map<String, ShopLinkedEntry> _entries = {};
  final List<_PendingSend> _pending = [];
  ShopMessage? _replyTo;
  ShopLinkedEntry? _attach;
  String? _error;
  bool _loading = true, _acting = false;
  Timer? _poll;
  RealtimeChannel? _channel;

  bool get _isCustomer => widget.workspace == 'customer';
  String? get _me => _repository.userId;

  @override
  void initState() {
    super.initState();
    _load();
    _poll = Timer.periodic(
      const Duration(seconds: 12),
      (_) => _load(silent: true),
    );
    try {
      _channel = Supabase.instance.client
          .channel('shop-thread-${widget.requestId}')
          .onPostgresChanges(
            event: PostgresChangeEvent.insert,
            schema: 'public',
            table: 'shop_request_messages',
            filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: 'request_id',
              value: widget.requestId,
            ),
            callback: (_) => _load(silent: true),
          )
          .subscribe();
    } catch (_) {
      // Polling keeps the thread current when realtime is unavailable.
    }
  }

  @override
  void dispose() {
    _poll?.cancel();
    if (_channel != null) Supabase.instance.client.removeChannel(_channel!);
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load({bool silent = false}) async {
    try {
      final results = await Future.wait([
        _repository.request(widget.requestId),
        _repository.messages(widget.requestId),
      ]);
      final request = results[0] as ShopRequest?;
      final messages = results[1] as List<ShopMessage>;
      final missing = messages
          .map((m) => m.linkedEntryId)
          .whereType<String>()
          .where((id) => !_entries.containsKey(id));
      final entries = missing.isEmpty
          ? const <String, ShopLinkedEntry>{}
          : await _repository.entriesByIds(missing);
      if (!mounted) return;
      final grew = messages.length != _messages.length;
      setState(() {
        _request = request;
        _messages = messages;
        _entries = {..._entries, ...entries};
        _pending.removeWhere((p) => messages.any((m) => m.id == p.id));
        _loading = false;
        _error = request == null ? 'هذا الطلب غير متاح لحسابك.' : null;
      });
      if (grew) _scrollToEnd();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        if (!silent || _request == null)
          _error = ShopRequestRepository.errorText(e);
      });
    }
  }

  void _scrollToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(
          _scroll.position.maxScrollExtent,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _send([_PendingSend? retry]) async {
    final item =
        retry ?? _PendingSend(_input.text.trim(), _replyTo?.id, _attach);
    if (item.body.isEmpty) return;
    if (retry == null) {
      setState(() {
        _pending.add(item);
        _input.clear();
        _replyTo = null;
        _attach = null;
      });
      _scrollToEnd();
    } else {
      setState(() => item.failed = false);
    }
    try {
      await _repository.sendMessage(
        requestId: widget.requestId,
        messageId: item.id,
        workspace: widget.workspace,
        body: item.body,
        replyTo: item.replyTo,
        entryId: item.entry?.id,
      );
      if (item.entry != null) _entries[item.entry!.id] = item.entry!;
      await _load(silent: true);
    } catch (e) {
      if (!mounted) return;
      setState(() => item.failed = true);
      TopNotice.of(context).showSnackBar(
        SnackBar(
          content: Text(ShopRequestRepository.errorText(e)),
          backgroundColor: AppColors.error,
        ),
      );
    }
  }

  Future<void> _changeStatus(String status) async {
    const prompts = {
      ShopRequestStatus.accepted: ('قبول الطلب', 'تم قبول طلبك وجارٍ تجهيزه.'),
      ShopRequestStatus.declined: (
        'رفض الطلب',
        'نعتذر، لا يمكننا تلبية هذا الطلب حاليًا.',
      ),
      ShopRequestStatus.completed: ('إكمال الطلب', 'تم إكمال طلبك. شكرًا لك.'),
      ShopRequestStatus.cancelled: ('إلغاء الطلب', 'ألغيت هذا الطلب.'),
    };
    final prompt = prompts[status]!;
    final body = await showThreadTextDialog(
      context,
      title: prompt.$1,
      subtitle: 'تصل هذه الرسالة مع تغيير حالة الطلب',
      icon: switch (status) {
        ShopRequestStatus.accepted => Icons.check_circle_outline_rounded,
        ShopRequestStatus.completed => Icons.task_alt_rounded,
        ShopRequestStatus.declined => Icons.block_rounded,
        _ => Icons.cancel_outlined,
      },
      label: 'رسالة للطرف الآخر',
      confirmLabel: prompt.$1,
      initialText: prompt.$2,
      confirmColor:
          status == ShopRequestStatus.declined ||
              status == ShopRequestStatus.cancelled
          ? AppColors.error
          : null,
    );
    if (body == null || !mounted) return;
    setState(() => _acting = true);
    final messageId = ShopRequestRepository.newId();
    try {
      await _repository.changeStatus(
        requestId: widget.requestId,
        messageId: messageId,
        workspace: widget.workspace,
        status: status,
        body: body,
      );
      await _load(silent: true);
    } catch (e) {
      if (mounted) {
        TopNotice.of(context).showSnackBar(
          SnackBar(
            content: Text(ShopRequestRepository.errorText(e)),
            backgroundColor: AppColors.error,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _acting = false);
    }
  }

  Future<void> _pickEntry() async {
    final request = _request;
    if (request == null) return;
    final picked = await showModalBottomSheet<ShopLinkedEntry>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => _EntryPicker(
        repository: _repository,
        businessCustomerId: request.businessCustomerId,
      ),
    );
    if (picked != null && mounted) setState(() => _attach = picked);
  }

  Widget _actionButton(
    String label,
    String target,
    Color color,
    IconData icon, {
    bool primary = false,
  }) {
    final style = ButtonStyle(
      minimumSize: const WidgetStatePropertyAll(Size(0, 38)),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 12),
      ),
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
        ),
      ),
    );
    return Expanded(
      child: primary
          ? FilledButton.icon(
              style: style.copyWith(
                backgroundColor: WidgetStatePropertyAll(color),
              ),
              onPressed: () => _changeStatus(target),
              icon: Icon(icon, size: 18),
              label: Text(label),
            )
          : OutlinedButton.icon(
              style: style.copyWith(
                foregroundColor: WidgetStatePropertyAll(color),
                side: WidgetStatePropertyAll(
                  BorderSide(color: color.withValues(alpha: .4)),
                ),
              ),
              onPressed: () => _changeStatus(target),
              icon: Icon(icon, size: 18),
              label: Text(label),
            ),
    );
  }

  List<Widget> _actions() {
    final status = _request?.status;
    if (status == null || _acting) return const [];
    if (_isCustomer && status == ShopRequestStatus.pending) {
      return [
        _actionButton(
          'إلغاء الطلب',
          ShopRequestStatus.cancelled,
          AppColors.error,
          Icons.close_rounded,
        ),
      ];
    }
    if (!_isCustomer && status == ShopRequestStatus.pending) {
      return [
        _actionButton(
          'قبول',
          ShopRequestStatus.accepted,
          AppColors.success,
          Icons.check_rounded,
          primary: true,
        ),
        const SizedBox(width: 8),
        _actionButton(
          'رفض',
          ShopRequestStatus.declined,
          AppColors.error,
          Icons.block_rounded,
        ),
      ];
    }
    if (!_isCustomer && status == ShopRequestStatus.accepted) {
      return [
        _actionButton(
          'تم الإكمال',
          ShopRequestStatus.completed,
          AppColors.success,
          Icons.task_alt_rounded,
          primary: true,
        ),
      ];
    }
    return const [];
  }

  /// Messages typed here live only on this screen until the server has
  /// them; leaving would lose them, so ask first.
  Future<bool> _confirmLeave() async {
    if (_pending.isEmpty) return true;
    final failed = _pending.where((p) => p.failed).length;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('رسائل لم تُرسل'),
        content: Text(
          failed > 0
              ? 'لم تصل $failed من رسائلك إلى الطرف الآخر. إذا خرجت ستُحذف من هذه الشاشة.'
              : 'ما زالت رسالتك قيد الإرسال. إذا خرجت الآن قد لا تصل.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('البقاء'),
          ),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: AppColors.error),
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('الخروج'),
          ),
        ],
      ),
    );
    return ok == true;
  }

  @override
  Widget build(BuildContext context) {
    final request = _request;
    final actions = _actions();
    final title = widget.counterpartName?.isNotEmpty == true
        ? widget.counterpartName!
        : (_isCustomer ? 'طلب للمحل' : 'طلب عميل');
    return PopScope(
      canPop: _pending.isEmpty,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final leave = await _confirmLeave();
        if (!leave || !context.mounted) return;
        _pending.clear();
        Navigator.of(context).pop();
      },
      child: Scaffold(
        backgroundColor: AppColors.backgroundLight,
        appBar: AppBar(
          elevation: 0,
          scrolledUnderElevation: 0,
          backgroundColor: AppColors.backgroundLight,
          centerTitle: false,
          titleSpacing: 0,
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTypography.titleMedium(color: AppColors.textPrimary),
              ),
              Text(
                _isCustomer ? 'طلب للمحل' : 'طلب من عميل',
                style: AppTypography.caption(color: AppColors.textMuted),
              ),
            ],
          ),
          actions: [
            if (request != null)
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 12),
                child: Center(child: ShopStatusChip(request.status)),
              ),
          ],
        ),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : _error != null && request == null
            ? ListView(
                children: [
                  ThreadEmptyState(
                    icon: Icons.cloud_off_rounded,
                    color: AppColors.warning,
                    title: 'تعذر فتح الطلب',
                    message: _error!,
                    action: FilledButton.icon(
                      onPressed: _load,
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: const Text('إعادة المحاولة'),
                    ),
                  ),
                ],
              )
            : Column(
                children: [
                  if (request != null)
                    ThreadCard(
                      margin: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            'تفاصيل الطلب',
                            style: AppTypography.caption(
                              color: AppColors.textMuted,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            request.subject,
                            maxLines: 3,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: AppTypeSize.detail,
                              height: 1.5,
                              color: AppColors.textPrimary,
                            ),
                          ),
                          if (actions.isNotEmpty) ...[
                            const SizedBox(height: 10),
                            Row(children: actions),
                          ],
                        ],
                      ),
                    ),
                  if (_acting) const LinearProgressIndicator(minHeight: 2),
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                      child: ComposerBanner(
                        icon: Icons.cloud_off_rounded,
                        text: _error!,
                        color: AppColors.warning,
                      ),
                    ),
                  Expanded(child: _thread()),
                  _composer(),
                ],
              ),
      ),
    );
  }

  Widget? _header(ShopMessage? reply, ShopLinkedEntry? entry, bool mine) {
    if (reply == null && entry == null) return null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (reply != null)
          Container(
            margin: const EdgeInsets.only(bottom: 4),
            padding: const EdgeInsetsDirectional.only(start: 8),
            decoration: BoxDecoration(
              border: BorderDirectional(
                start: BorderSide(
                  color: mine ? AppColors.white70 : AppColors.primary,
                  width: 3,
                ),
              ),
            ),
            child: Text(
              reply.body,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: AppTypography.caption(
                color: mine ? AppColors.white70 : AppColors.textSecondary,
              ),
            ),
          ),
        if (entry != null) ShopEntryCard(entry: entry),
      ],
    );
  }

  Widget _thread() {
    final byId = {for (final m in _messages) m.id: m};
    final items = <Widget>[];
    for (final m in _messages) {
      final event = m.statusEvent;
      if (event != null) {
        final by = m.senderWorkspace == 'merchant' ? 'التاجر' : 'العميل';
        items.add(
          ThreadEventNote(
            label:
                '${ShopRequestStatus.label(event)} بواسطة $by • ${shopTimeLabel(m.createdAt)}',
            color: shopStatusColor(event),
            icon: shopStatusIcon(event),
            body: m.body,
          ),
        );
        continue;
      }
      final mine =
          m.senderUserId == _me && m.senderWorkspace == widget.workspace;
      items.add(
        ThreadBubble(
          body: m.body,
          mine: mine,
          time: m.createdAt,
          header: _header(
            m.replyToMessageId == null ? null : byId[m.replyToMessageId],
            m.linkedEntryId == null ? null : _entries[m.linkedEntryId],
            mine,
          ),
          onReply: () => setState(() => _replyTo = m),
        ),
      );
    }
    for (final p in _pending) {
      items.add(
        ThreadBubble(
          body: p.body,
          mine: true,
          sending: !p.failed,
          failed: p.failed,
          header: _header(
            p.replyTo == null ? null : byId[p.replyTo],
            p.entry,
            !p.failed,
          ),
          onRetry: p.failed ? () => _send(p) : null,
        ),
      );
    }
    if (items.isEmpty) {
      items.add(
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 24),
          child: Text(
            'لا توجد رسائل بعد. اكتب للطرف الآخر من الأسفل.',
            textAlign: TextAlign.center,
            style: AppTypography.bodySmall(color: AppColors.textMuted),
          ),
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
        children: items,
      ),
    );
  }

  Widget _composer() {
    final closed =
        _request != null && !ShopRequestStatus.isOpen(_request!.status);
    return ThreadComposer(
      controller: _input,
      hint: 'اكتب رسالة…',
      onSend: () => _send(),
      leading: IconButton(
        tooltip: 'إرفاق قيد من الحساب',
        onPressed: _pickEntry,
        style: IconButton.styleFrom(fixedSize: const Size(44, 44)),
        icon: const Icon(Icons.receipt_long_outlined, color: AppColors.primary),
      ),
      above: [
        if (closed)
          ComposerBanner(
            icon: Icons.info_outline_rounded,
            color: AppColors.textMuted,
            text:
                'الطلب ${ShopRequestStatus.label(_request!.status)}، ويمكنك متابعة المراسلة عند الحاجة.',
          ),
        if (_replyTo != null)
          ComposerBanner(
            icon: Icons.reply_rounded,
            text: _replyTo!.body,
            onClear: () => setState(() => _replyTo = null),
          ),
        if (_attach != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: ShopEntryCard(
              entry: _attach!,
              onClear: () => setState(() => _attach = null),
            ),
          ),
      ],
    );
  }
}

class _EntryPicker extends StatefulWidget {
  const _EntryPicker({
    required this.repository,
    required this.businessCustomerId,
  });
  final ShopRequestRepository repository;
  final String businessCustomerId;

  @override
  State<_EntryPicker> createState() => _EntryPickerState();
}

class _EntryPickerState extends State<_EntryPicker> {
  List<ShopLinkedEntry>? _entries;
  String? _error;

  @override
  void initState() {
    super.initState();
    widget.repository
        .recentEntries(widget.businessCustomerId)
        .then((v) {
          if (mounted) setState(() => _entries = v);
        })
        .catchError((Object e) {
          if (mounted)
            setState(() => _error = ShopRequestRepository.errorText(e));
        });
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    child: SizedBox(
      height: MediaQuery.sizeOf(context).height * .6,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text(
              'إرفاق قيد',
              style: AppTypography.titleMedium(color: AppColors.textPrimary),
            ),
          ),
          Expanded(
            child: _error != null
                ? Center(child: Text(_error!, textAlign: TextAlign.center))
                : _entries == null
                ? const Center(child: CircularProgressIndicator())
                : _entries!.isEmpty
                ? const Center(
                    child: Text('لا توجد قيود موثقة في هذا الحساب بعد.'),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    itemCount: _entries!.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 6),
                    itemBuilder: (_, i) => InkWell(
                      onTap: () => Navigator.pop(context, _entries![i]),
                      child: ShopEntryCard(entry: _entries![i]),
                    ),
                  ),
          ),
        ],
      ),
    ),
  );
}
