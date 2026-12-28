import 'package:muthbat/app/theme/app_decorations.dart';
import 'package:muthbat/app/theme/app_scale.dart';
import 'package:muthbat/shared/widgets/top_notice.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/finance/currency_info.dart';
import '../../../../core/formatting/date_display.dart';
import '../../../../shared/widgets/home_components.dart';
import '../../../../shared/widgets/thread_components.dart';
import 'disputes_list_screen.dart';
import '../../../../app/theme/app_colors.dart';
import '../../../../app/theme/app_typography.dart';
import '../../../../features/auth/presentation/controllers/auth_controller.dart';
import '../../data/models/dispute_message_model.dart';
import '../../data/models/dispute_model.dart';
import '../controllers/merchant_controller.dart';
import '../../../platform_review/platform_review_widgets.dart';
import '../widgets/resolve_dispute_sheet.dart';
import '../../../../shared/widgets/dispute_timeline_section.dart';
import 'dart:async';
import 'dart:convert';
import '../../../../app/router/app_routes.dart';
import '../../../../core/config/supabase_config.dart';
import '../../../../core/sync/sync_engine.dart';
import '../../../../core/sync/sync_policy.dart';

class DisputeDetailScreen extends ConsumerStatefulWidget {
  final DisputeModel dispute;

  const DisputeDetailScreen({super.key, required this.dispute});

  @override
  ConsumerState<DisputeDetailScreen> createState() =>
      _DisputeDetailScreenState();
}

class _DisputeDetailScreenState extends ConsumerState<DisputeDetailScreen> {
  late DisputeModel _dispute;
  List<DisputeMessageModel> _messages = [];
  bool _isLoadingMessages = true;
  final _messageController = TextEditingController();
  final _scrollController = ScrollController();
  bool _isSending = false;
  bool _resolutionPending = false;
  Map<String, dynamic>? _decisionQueue;
  String? _localError;
  int _loadVersion = 0;
  StreamSubscription<SyncProgress>? _syncSubscription;

  @override
  void initState() {
    super.initState();
    _dispute = widget.dispute;
    _loadMessages();
    // Opened from a notification, the cached thread may miss the newest
    // reply; pull now instead of waiting for the periodic sync.
    if (SupabaseConfig.cloudReady) {
      unawaited(SyncEngine.instance.triggerSync().catchError((_) => false));
    }
    _syncSubscription = SyncEngine.instance.progressStream.listen((p) {
      if (mounted &&
          (p.state == SyncState.synced ||
              p.state == SyncState.error ||
              p.state == SyncState.idle)) {
        _loadMessages(silent: true);
      }
    });
  }

  @override
  void dispose() {
    _messageController.dispose();
    _syncSubscription?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _loadMessages({bool silent = false}) async {
    final version = ++_loadVersion;
    if (!silent && _messages.isEmpty) setState(() => _isLoadingMessages = true);
    try {
      final repo = ref.read(merchantRepositoryProvider);
      final list = await repo.getDisputeMessages(_dispute.id);
      final pending = await repo.getDisputeResolutionQueue(_dispute.id);
      final disputes = await repo.getCachedDisputes(_dispute.businessId);
      if (mounted && version == _loadVersion) {
        setState(() {
          _messages = list;
          _resolutionPending = pending != null;
          _decisionQueue = pending;
          _localError = null;
          _dispute =
              disputes.where((d) => d.id == _dispute.id).firstOrNull ??
              _dispute;
          _isLoadingMessages = false;
        });
        _scrollToBottom();
      }
    } catch (_) {
      if (mounted && version == _loadVersion) {
        setState(() {
          _isLoadingMessages = false;
          _localError = 'تعذر قراءة تفاصيل الاعتراض. أعد المحاولة.';
        });
      }
    }
  }

  /// The signed-in member, when the cloud session is set up.
  AuthState? get _auth =>
      SupabaseConfig.cloudReady ? ref.read(authControllerProvider) : null;

  String? get _role => _auth?.businessRole;

  /// Owners, admins and accountants may decide; the server refuses others.
  /// Unknown (not loaded yet) is left to the server.
  bool get _canDecide =>
      _role == null || const {'owner', 'admin', 'accountant'}.contains(_role);

  bool get _failedDecision => _decisionQueue?['status'] == 'dead_letter';

  /// A decision waiting to be sent closes the conversation; one the server
  /// refused does not, so the member can still answer the customer.
  bool get _canReply =>
      _roleMayReply && (!_resolutionPending || _failedDecision);

  /// The server takes a reply only from these roles; a reply from any other
  /// member would be saved here and then refused. Unknown (not loaded yet) is
  /// left to the server.
  bool get _roleMayReply => _role == null || disputeReplyRoles.contains(_role);

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          _scrollController.position.maxScrollExtent,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
        );
      }
    });
  }

  void _sendMessage() async {
    final text = _messageController.text.trim();
    if (text.isEmpty || _isSending || !_canReply || !_dispute.isOpen) {
      return;
    }

    setState(() => _isSending = true);
    try {
      final success = await ref
          .read(merchantControllerProvider.notifier)
          .sendDisputeMessage(_dispute.id, text);

      if (mounted) {
        setState(() => _isSending = false);
        if (success) {
          _messageController.clear();
          await _loadMessages();
        } else {
          final reason = ref.read(merchantControllerProvider).lastError;
          TopNotice.of(context).showSnackBar(
            SnackBar(
              content: Text(reason ?? 'تعذر حفظ الرسالة. حاول مجددًا.'),
              backgroundColor: AppColors.error,
            ),
          );
        }
      }
    } catch (_) {
      if (mounted) {
        TopNotice.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'تعذر حفظ الرسالة؛ ما زال نصك موجودًا للمحاولة مجددًا.',
            ),
            backgroundColor: AppColors.error,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isSending = false);
    }
  }

  void _openResolveSheet() async {
    final result = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.transparent,
      builder: (_) => ResolveDisputeSheet(dispute: _dispute),
    );

    if (result == true && mounted) {
      final updatedList = await ref
          .read(merchantRepositoryProvider)
          .getDisputes(_dispute.businessId);
      final updated = updatedList.firstWhere(
        (d) => d.id == _dispute.id,
        orElse: () => _dispute,
      );
      if (mounted) {
        setState(() => _dispute = updated);
        await _loadMessages();
      }
    }
  }

  Widget _infoCard(String label, String body) => ThreadCard(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(label, style: AppTypography.caption(color: AppColors.textMuted)),
        const SizedBox(height: 4),
        Text(
          body,
          style: const TextStyle(
            fontSize: AppTypeSize.detail,
            height: 1.6,
            color: AppColors.textPrimary,
          ),
        ),
      ],
    ),
  );

  Widget _summary(Color color, IconData icon, bool failedDecision) {
    final currency =
        _dispute.currencyCode ?? ref.read(merchantControllerProvider).currency;
    final created = _dispute.createdAt == null
        ? null
        : DateTime.tryParse(_dispute.createdAt!);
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
                  color: AppColors.error.withValues(alpha: .1),
                  borderRadius: BorderRadius.circular(
                    AppDecorations.radiusControl,
                  ),
                ),
                child: const Icon(
                  Icons.report_gmailerrorred_rounded,
                  color: AppColors.error,
                  size: 20,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'سبب الاعتراض',
                      style: AppTypography.caption(color: AppColors.textMuted),
                    ),
                    Text(
                      _dispute.reasonLocalized,
                      style: AppTypography.titleSmall(
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (_dispute.entryAmount != null) ...[
            const SizedBox(height: 14),
            Text(
              'المبلغ المعترض عليه',
              style: AppTypography.caption(color: AppColors.textMuted),
            ),
            Text(
              formatMoneyAmount(_dispute.entryAmount!, currency),
              style: const TextStyle(
                fontSize: AppTypeSize.amount,
                fontWeight: FontWeight.w700,
                color: AppColors.textPrimary,
              ),
            ),
          ],
          if (created != null) ...[
            const SizedBox(height: 2),
            Text(
              'فُتح في ${formatDateTime(created)}',
              style: AppTypography.caption(color: AppColors.textMuted),
            ),
          ],
          const SizedBox(height: 12),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: StatusPill(
              _resolutionPending
                  ? (failedDecision ? 'تحتاج مراجعة' : 'قرار محفوظ')
                  : _dispute.statusLocalized,
              color: color,
              icon: icon,
            ),
          ),
        ],
      ),
    );
  }

  Widget _decisionBanner(bool failed, String label) => ThreadCard(
    margin: const EdgeInsets.fromLTRB(16, 4, 16, 6),
    color: failed ? AppColors.warningLight : AppColors.primaryContainer,
    borderColor: (failed ? AppColors.warning : AppColors.primary).withValues(
      alpha: .25,
    ),
    padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              failed
                  ? Icons.error_outline_rounded
                  : Icons.cloud_upload_outlined,
              size: 18,
              color: failed ? AppColors.warning : AppColors.primary,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                failed ? 'تعذر اعتماد القرار' : '$label • محفوظ على الجهاز',
                style: AppTypography.titleSmall(color: AppColors.textPrimary),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          failed
              ? 'القرار لم يُعتمد، وما زال بإمكانك مراسلة العميل.'
              : 'سيُرسل تلقائيًا عند توفر الإنترنت؛ لا تحتاج إلى اتخاذ القرار مرة أخرى.',
          style: AppTypography.caption(color: AppColors.textSecondary),
        ),
        if (failed && (_role == null || _role == 'owner'))
          TextButton(
            onPressed: () =>
                Navigator.pushNamed(context, AppRoutes.rejectedOperations),
            child: const Text('مراجعة الإرسال'),
          )
        else if (failed)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              'اطلب من مالك المتجر مراجعة القرار من «مراجعة الإرسال».',
              style: AppTypography.caption(color: AppColors.textPrimary),
            ),
          )
        else
          const SizedBox(height: 8),
      ],
    ),
  );

  Widget _messageBubble(DisputeMessageModel msg) {
    final currentUserId = _auth?.userId;
    final isMine =
        msg.senderWorkspace == 'merchant' ||
        (msg.senderWorkspace == null && msg.senderUserId == currentUserId);
    return ThreadBubble(
      body: msg.message,
      mine: isMine,
      sender: isMine ? 'أنت' : (msg.senderName ?? 'العميل'),
      time: DateTime.tryParse(msg.createdAt),
      sending: msg.isSending,
      failed: msg.isRejected,
      statusText: msg.isSending
          ? 'بانتظار الإرسال'
          : msg.isRejected
          ? 'لم تصل للعميل • رفضها الخادم'
          : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final failedDecision = _failedDecision;
    final decision = _decisionQueue == null
        ? null
        : jsonDecode(_decisionQueue!['payload_json'] as String) as Map;
    final decisionLabel = switch (decision?['p_resolution']) {
      'accepted' => 'قبول الاعتراض',
      'partially_accepted' => 'تصحيح المبلغ',
      'rejected' => 'رفض الاعتراض',
      _ => 'القرار',
    };
    final (statusColor, statusIcon) = _resolutionPending
        ? (
            failedDecision ? AppColors.warning : AppColors.primary,
            failedDecision
                ? Icons.error_outline_rounded
                : Icons.schedule_rounded,
          )
        : merchantDisputeStyle(_dispute.status);
    final canAct = _dispute.isOpen && !_resolutionPending;
    final canReply = _dispute.isOpen && _canReply;

    return Scaffold(
      resizeToAvoidBottomInset: true,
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
              'تفاصيل الاعتراض',
              style: AppTypography.titleMedium(color: AppColors.textPrimary),
            ),
            Text(
              _dispute.customerDisplayName ?? 'معاملة مالية',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AppTypography.caption(color: AppColors.textMuted),
            ),
          ],
        ),
      ),
      body: Column(
        children: [
          if (_resolutionPending)
            _decisionBanner(failedDecision, decisionLabel),
          if (_localError != null)
            TextButton.icon(
              onPressed: _loadMessages,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: Text(_localError!),
            ),
          Expanded(
            child: ListView(
              controller: _scrollController,
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              children: [
                _summary(statusColor, statusIcon, failedDecision),
                if (_dispute.description.isNotEmpty)
                  _infoCard('ملاحظة العميل', _dispute.description),
                if (_dispute.isResolved && _dispute.resolutionNote != null)
                  ThreadCard(
                    color: statusColor.withValues(alpha: .04),
                    borderColor: statusColor.withValues(alpha: .3),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Icon(statusIcon, size: 18, color: statusColor),
                            const SizedBox(width: 6),
                            Text(
                              'قرارك',
                              style: AppTypography.titleSmall(
                                color: AppColors.textPrimary,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          _dispute.resolutionNote!,
                          style: const TextStyle(
                            fontSize: AppTypeSize.detail,
                            height: 1.6,
                            color: AppColors.textPrimary,
                          ),
                        ),
                      ],
                    ),
                  ),
                DisputeTimelineSection(
                  // Reloads the events when the status or the conversation
                  // changes.
                  key: ValueKey(
                    '${_dispute.id}-${_dispute.status}-${_messages.length}',
                  ),
                  disputeId: _dispute.id,
                ),
                DisputeEscalationSection(
                  key: ValueKey('escalation-${_dispute.id}-${_dispute.status}'),
                  disputeId: _dispute.id,
                  workspace: 'merchant',
                ),
                const SizedBox(height: 14),
                const HomeSectionTitle('المحادثة مع العميل', inset: false),
                const SizedBox(height: 10),
                if (_isLoadingMessages)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else if (_messages.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(
                      canAct
                          ? 'لا توجد رسائل بعد. اسأل العميل إن احتجت توضيحًا قبل القرار.'
                          : 'لا توجد رسائل في هذا الاعتراض.',
                      style: AppTypography.bodySmall(
                        color: AppColors.textMuted,
                      ),
                    ),
                  )
                else
                  for (final msg in _messages) _messageBubble(msg),
              ],
            ),
          ),
          if (canReply)
            ThreadComposer(
              controller: _messageController,
              hint: 'اكتب ردك للعميل…',
              sending: _isSending,
              onSend: _sendMessage,
              above: [
                if (canAct && _canDecide)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: FilledButton.icon(
                      onPressed: _openResolveSheet,
                      style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(42),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(
                            AppDecorations.radiusControl,
                          ),
                        ),
                      ),
                      icon: const Icon(Icons.gavel_rounded, size: 18),
                      label: const Text('اتخاذ قرار'),
                    ),
                  ),
              ],
            )
          else if (_dispute.isOpen && !_roleMayReply)
            const SafeArea(
              top: false,
              child: Padding(
                padding: EdgeInsets.all(16),
                child: Text(
                  'الرد على الاعتراضات متاح لمالك المتجر والمدير والمحاسب والمحصّل.',
                  textAlign: TextAlign.center,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
