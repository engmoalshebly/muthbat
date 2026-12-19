import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_decorations.dart';
import '../../../app/theme/app_typography.dart';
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
    _poll = Timer.periodic(const Duration(seconds: 12), (_) => _load(silent: true));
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
        if (!silent || _request == null) _error = ShopRequestRepository.errorText(e);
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
    final item = retry ??
        _PendingSend(_input.text.trim(), _replyTo?.id, _attach);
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
      ShopRequestStatus.declined: ('رفض الطلب', 'نعتذر، لا يمكننا تلبية هذا الطلب حاليًا.'),
      ShopRequestStatus.completed: ('إكمال الطلب', 'تم إكمال طلبك. شكرًا لك.'),
      ShopRequestStatus.cancelled: ('إلغاء الطلب', 'ألغيت هذا الطلب.'),
    };
    final prompt = prompts[status]!;
    final note = TextEditingController(text: prompt.$2);
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(prompt.$1),
        content: TextField(
          controller: note,
          minLines: 2,
          maxLines: 4,
          maxLength: 2000,
          decoration: const InputDecoration(labelText: 'رسالة للطرف الآخر'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('تراجع'),
          ),
          FilledButton(
            style: status == ShopRequestStatus.declined ||
                    status == ShopRequestStatus.cancelled
                ? FilledButton.styleFrom(backgroundColor: AppColors.error)
                : null,
            onPressed: () => Navigator.pop(dialog, note.text.trim().isNotEmpty),
            child: Text(prompt.$1),
          ),
        ],
      ),
    );
    final body = note.text.trim();
    note.dispose();
    if (ok != true || !mounted) return;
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

  List<Widget> _actions() {
    final status = _request?.status;
    if (status == null || _acting) return const [];
    Widget action(String label, String target, Color color, IconData icon) =>
        Expanded(
          child: OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: color,
              side: BorderSide(color: color.withValues(alpha: .4)),
            ),
            onPressed: () => _changeStatus(target),
            icon: Icon(icon, size: 18),
            label: Text(label),
          ),
        );
    if (_isCustomer && status == ShopRequestStatus.pending) {
      return [
        action('إلغاء الطلب', ShopRequestStatus.cancelled, AppColors.error, Icons.close_rounded),
      ];
    }
    if (!_isCustomer && status == ShopRequestStatus.pending) {
      return [
        action('قبول', ShopRequestStatus.accepted, AppColors.success, Icons.check_rounded),
        const SizedBox(width: 8),
        action('رفض', ShopRequestStatus.declined, AppColors.error, Icons.block_rounded),
      ];
    }
    if (!_isCustomer && status == ShopRequestStatus.accepted) {
      return [
        action('تم الإكمال', ShopRequestStatus.completed, AppColors.success, Icons.task_alt_rounded),
      ];
    }
    return const [];
  }

  @override
  Widget build(BuildContext context) {
    final request = _request;
    final actions = _actions();
    final title = widget.counterpartName?.isNotEmpty == true
        ? widget.counterpartName!
        : (_isCustomer ? 'طلب للمحل' : 'طلب عميل');
    return Scaffold(
      backgroundColor: AppColors.backgroundLight,
      appBar: AppBar(
        backgroundColor: AppColors.backgroundLight,
        titleSpacing: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
            if (request != null)
              Text(
                request.subject,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTypography.caption(color: AppColors.textSecondary),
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
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(_error!, textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    FilledButton(onPressed: _load, child: const Text('إعادة المحاولة')),
                  ],
                ),
              ),
            )
          : Column(
              children: [
                if (actions.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
                    child: Row(children: actions),
                  ),
                if (_acting) const LinearProgressIndicator(minHeight: 2),
                Expanded(child: _thread()),
                _composer(),
              ],
            ),
    );
  }

  Widget _thread() {
    final byId = {for (final m in _messages) m.id: m};
    final items = <Widget>[];
    for (final m in _messages) {
      if (m.statusEvent != null) {
        items.add(_StatusEvent(message: m));
        continue;
      }
      items.add(
        _Bubble(
          body: m.body,
          mine: m.senderUserId == _me && m.senderWorkspace == widget.workspace,
          time: m.createdAt,
          reply: m.replyToMessageId == null ? null : byId[m.replyToMessageId],
          entry: m.linkedEntryId == null ? null : _entries[m.linkedEntryId],
          onReply: () => setState(() => _replyTo = m),
        ),
      );
    }
    for (final p in _pending) {
      items.add(
        _Bubble(
          body: p.body,
          mine: true,
          time: null,
          reply: p.replyTo == null ? null : byId[p.replyTo],
          entry: p.entry,
          failed: p.failed,
          onRetry: p.failed ? () => _send(p) : null,
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        controller: _scroll,
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
        children: items,
      ),
    );
  }

  Widget _composer() {
    final closed = _request != null && !ShopRequestStatus.isOpen(_request!.status);
    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
        decoration: const BoxDecoration(
          color: AppColors.white,
          border: Border(top: BorderSide(color: AppColors.borderLight)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (closed)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(
                  'الطلب ${ShopRequestStatus.label(_request!.status)}، ويمكنك متابعة المراسلة عند الحاجة.',
                  textAlign: TextAlign.center,
                  style: AppTypography.caption(color: AppColors.textMuted),
                ),
              ),
            if (_replyTo != null)
              _ComposerBanner(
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
            Row(
              children: [
                IconButton(
                  tooltip: 'إرفاق قيد من الحساب',
                  onPressed: _pickEntry,
                  icon: const Icon(Icons.receipt_long_outlined),
                ),
                Expanded(
                  child: TextField(
                    controller: _input,
                    minLines: 1,
                    maxLines: 5,
                    maxLength: 2000,
                    textInputAction: TextInputAction.newline,
                    decoration: const InputDecoration(
                      hintText: 'اكتب رسالة…',
                      counterText: '',
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                IconButton.filled(
                  tooltip: 'إرسال',
                  onPressed: () => _send(),
                  icon: const Icon(Icons.send_rounded),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ComposerBanner extends StatelessWidget {
  const _ComposerBanner({required this.icon, required this.text, required this.onClear});
  final IconData icon;
  final String text;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(bottom: 6),
    padding: const EdgeInsetsDirectional.only(start: 10),
    decoration: BoxDecoration(
      color: AppColors.primaryContainer,
      borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
    ),
    child: Row(
      children: [
        Icon(icon, size: 16, color: AppColors.primary),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AppTypography.caption(color: AppColors.textPrimary),
          ),
        ),
        IconButton(
          tooltip: 'إلغاء الرد',
          onPressed: onClear,
          icon: const Icon(Icons.close_rounded, size: 18),
        ),
      ],
    ),
  );
}

class _StatusEvent extends StatelessWidget {
  const _StatusEvent({required this.message});
  final ShopMessage message;

  @override
  Widget build(BuildContext context) {
    final color = shopStatusColor(message.statusEvent!);
    final by = message.senderWorkspace == 'merchant' ? 'التاجر' : 'العميل';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
            decoration: BoxDecoration(
              color: color.withValues(alpha: .1),
              borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
            ),
            child: Text(
              '${ShopRequestStatus.label(message.statusEvent!)} بواسطة $by • ${shopTimeLabel(message.createdAt)}',
              style: AppTypography.caption(color: color).copyWith(fontWeight: FontWeight.w500),
            ),
          ),
          if (message.body.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                message.body,
                textAlign: TextAlign.center,
                style: AppTypography.caption(color: AppColors.textSecondary),
              ),
            ),
        ],
      ),
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({
    required this.body,
    required this.mine,
    required this.time,
    this.reply,
    this.entry,
    this.failed = false,
    this.onReply,
    this.onRetry,
  });
  final String body;
  final bool mine, failed;
  final DateTime? time;
  final ShopMessage? reply;
  final ShopLinkedEntry? entry;
  final VoidCallback? onReply, onRetry;

  @override
  Widget build(BuildContext context) {
    final bg = mine ? AppColors.primaryContainer : AppColors.white;
    return Align(
      alignment: mine ? AlignmentDirectional.centerStart : AlignmentDirectional.centerEnd,
      child: GestureDetector(
        onLongPress: onReply,
        onTap: onRetry,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .78),
          child: Container(
            margin: const EdgeInsets.symmetric(vertical: 3),
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
              border: Border.all(
                color: failed ? AppColors.error : AppColors.borderLight,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (reply != null)
                  Container(
                    margin: const EdgeInsets.only(bottom: 6),
                    padding: const EdgeInsetsDirectional.only(start: 8),
                    decoration: const BoxDecoration(
                      border: BorderDirectional(
                        start: BorderSide(color: AppColors.primary, width: 3),
                      ),
                    ),
                    child: Text(
                      reply!.body,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.caption(color: AppColors.textSecondary),
                    ),
                  ),
                if (entry != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: ShopEntryCard(entry: entry!),
                  ),
                SelectableText(
                  body,
                  style: AppTypography.bodyMedium(color: AppColors.textPrimary),
                ),
                const SizedBox(height: 2),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      failed
                          ? 'لم تُرسل • اضغط لإعادة المحاولة'
                          : time == null
                          ? 'جارٍ الإرسال…'
                          : shopTimeLabel(time!),
                      style: AppTypography.caption(
                        color: failed ? AppColors.error : AppColors.textMuted,
                      ),
                    ),
                    if (onReply != null) ...[
                      const SizedBox(width: 2),
                      // A 40px target around the small icon so it is easy to hit.
                      IconButton(
                        onPressed: onReply,
                        tooltip: 'رد',
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints.tightFor(
                          width: 40,
                          height: 32,
                        ),
                        padding: EdgeInsets.zero,
                        icon: const Icon(
                          Icons.reply_rounded,
                          size: 20,
                          color: AppColors.textMuted,
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _EntryPicker extends StatefulWidget {
  const _EntryPicker({required this.repository, required this.businessCustomerId});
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
          if (mounted) setState(() => _error = ShopRequestRepository.errorText(e));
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
            child: Text('إرفاق قيد', style: AppTypography.titleMedium(color: AppColors.textPrimary)),
          ),
          Expanded(
            child: _error != null
                ? Center(child: Text(_error!, textAlign: TextAlign.center))
                : _entries == null
                ? const Center(child: CircularProgressIndicator())
                : _entries!.isEmpty
                ? const Center(child: Text('لا توجد قيود موثقة في هذا الحساب بعد.'))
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
