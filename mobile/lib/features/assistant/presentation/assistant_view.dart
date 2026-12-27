import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_decorations.dart';
import '../../../app/theme/app_icons.dart';
import '../../../app/theme/app_scale.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/formatting/date_display.dart';
import '../../../shared/widgets/top_notice.dart';
import '../assistant_controller.dart';
import '../data/assistant_message.dart';
import 'assistant_bubble.dart';
import 'assistant_mark.dart';

/// Whose questions the assistant suggests.
enum AssistantAudience { merchant, customer }

/// The conversation with «ثابت», over the whole screen.
class AssistantScreen extends StatelessWidget {
  const AssistantScreen({super.key, required this.audience});

  final AssistantAudience audience;

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: AppColors.backgroundLight,
    body: AssistantView(audience: audience),
  );
}

class AssistantView extends ConsumerStatefulWidget {
  const AssistantView({super.key, required this.audience});

  final AssistantAudience audience;

  @override
  ConsumerState<AssistantView> createState() => _AssistantViewState();
}

class _AssistantViewState extends ConsumerState<AssistantView> {
  late AssistantController _controller = ref.read(assistantProvider.notifier);
  late final _input = TextEditingController(text: _controller.draft);
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _input.addListener(() => _controller.draft = _input.text);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_controller.open());
    });
  }

  @override
  void dispose() {
    _controller.hide();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _send(String text) {
    if (!AssistantController.accepts(text)) return;
    unawaited(_controller.send(text));
    _input.clear();
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  Future<void> _delete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('حذف المحادثة من الجوال؟'),
        content: const Text(
          'تُحذف الرسائل من هذا الجوال فقط ولا يمكن استرجاعها فيه. تبقى نسختها لدى خدمة المساعد، وتُكمل معه المحادثة نفسها.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.error),
            onPressed: () => Navigator.pop(dialog, true),
            child: const Text('حذف من الجوال'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) await _controller.deleteFromDevice();
  }

  @override
  Widget build(BuildContext context) {
    // Another account took over while the page was open.
    ref.listen(assistantProvider.notifier, (_, next) {
      _controller = next;
      _input.text = next.draft;
      unawaited(next.open());
    });
    final state = ref.watch(assistantProvider);
    return Column(
      children: [
        _Header(
          link: state.link,
          onDelete: state.messages.isEmpty ? null : _delete,
        ),
        _LinkNotice(link: state.link, onRetry: _controller.retryConnection),
        Expanded(
          child: !state.loaded
              ? const SizedBox.shrink()
              : state.messages.isEmpty
              ? _Welcome(audience: widget.audience, onAsk: _send)
              : _Conversation(
                  state: state,
                  scroll: _scroll,
                  onResend: _controller.resend,
                  onAskAgain: () => unawaited(_controller.askAgain()),
                ),
        ),
        _Composer(input: _input, onSend: () => _send(_input.text)),
      ],
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.link, required this.onDelete});

  final AssistantLink link;

  /// Null while there is nothing to delete.
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final (label, color) = switch (link) {
      AssistantLink.online => ('متصل', AppColors.success),
      AssistantLink.idle ||
      AssistantLink.connecting => ('جارٍ الاتصال…', AppColors.warning),
      AssistantLink.offline => ('لا يوجد إنترنت', AppColors.textMuted),
      AssistantLink.unavailable => ('غير متاح الآن', AppColors.error),
    };
    return Container(
      padding: EdgeInsetsDirectional.fromSTEB(
        4,
        MediaQuery.paddingOf(context).top + 10,
        8,
        10,
      ),
      decoration: const BoxDecoration(
        color: AppColors.surfaceLight,
        border: Border(bottom: BorderSide(color: AppColors.borderLight)),
      ),
      child: Row(
        children: [
          IconButton(
            tooltip: 'رجوع',
            onPressed: () => Navigator.maybePop(context),
            icon: const Icon(AppIcons.chevronStart),
          ),
          const AssistantMark(size: 42),
          const SizedBox(width: AppSpace.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('ثابت', style: AppTypography.titleMedium()),
                Semantics(
                  liveRegion: true,
                  child: Row(
                    children: [
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 220),
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          color: color,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          'مساعد مُثبَت الآلي · $label',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppTypography.bodySmall(),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (onDelete != null)
            IconButton(
              tooltip: 'حذف المحادثة من الجوال',
              onPressed: onDelete,
              color: AppColors.textMuted,
              icon: const Icon(Icons.delete_outline_rounded, size: 22),
            ),
        ],
      ),
    );
  }
}

/// Says what is wrong with the connection and what still works. Quiet while
/// connecting: that usually ends by itself in a second or two.
class _LinkNotice extends StatelessWidget {
  const _LinkNotice({required this.link, required this.onRetry});

  final AssistantLink link;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final offline = link == AssistantLink.offline;
    final shown = offline || link == AssistantLink.unavailable;
    return AnimatedSize(
      duration: const Duration(milliseconds: 220),
      alignment: Alignment.topCenter,
      child: !shown
          ? const SizedBox(width: double.infinity)
          : Container(
              width: double.infinity,
              color: offline
                  ? AppColors.surfaceContainerSoft
                  : AppColors.warningLight,
              padding: const EdgeInsetsDirectional.fromSTEB(16, 6, 8, 6),
              child: Row(
                children: [
                  Icon(
                    offline ? Icons.wifi_off_rounded : Icons.cloud_off_rounded,
                    size: 18,
                    color: offline ? AppColors.textMuted : AppColors.warning,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      offline
                          ? 'اكتب سؤالك الآن، ويُرسل عند عودة الإنترنت.'
                          : 'تعذر الوصول إلى المساعد. نعيد المحاولة تلقائيًا.',
                      style: AppTypography.bodySmall(
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: onRetry,
                    child: const Text('أعد المحاولة'),
                  ),
                ],
              ),
            ),
    );
  }
}

class _Welcome extends StatelessWidget {
  const _Welcome({required this.audience, required this.onAsk});

  final AssistantAudience audience;
  final ValueChanged<String> onAsk;

  static const _questions = {
    AssistantAudience.merchant: [
      (AppIcons.receivePayment, 'كيف أسجل سداد عميل؟'),
      (AppIcons.statement, 'كيف أرسل كشف حساب لعميل؟'),
      (AppIcons.reversal, 'كيف أصحح عملية سجلتها خطأ؟'),
      (AppIcons.team, 'كيف أضيف موظفًا إلى متجري؟'),
    ],
    AssistantAudience.customer: [
      (AppIcons.wallet, 'أين أرى ما عليّ لكل محل؟'),
      (AppIcons.dispute, 'كيف أعترض على قيد غير صحيح؟'),
      (AppIcons.store, 'كيف أقبل طلب ربط من متجر؟'),
      (AppIcons.lock, 'كيف أغيّر كلمة المرور؟'),
    ],
  };

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: constraints.maxHeight - 36),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Center(child: AssistantMark(size: 76)),
            const SizedBox(height: AppSpace.lg),
            Text(
              'أهلًا بك، أنا ثابت',
              textAlign: TextAlign.center,
              style: AppTypography.titleLarge(),
            ),
            const SizedBox(height: AppSpace.xs),
            Text(
              'اسألني عن أي شيء في مُثبَت، وأشرحه لك خطوة بخطوة.',
              textAlign: TextAlign.center,
              style: AppTypography.bodyMedium(),
            ),
            const SizedBox(height: AppSpace.xxl),
            for (final (icon, question) in _questions[audience]!)
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpace.sm),
                child: _Suggestion(
                  icon: icon,
                  question: question,
                  onTap: () => onAsk(question),
                ),
              ),
            const SizedBox(height: AppSpace.md),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.only(top: 2),
                  child: Icon(
                    AppIcons.shieldCheck,
                    size: 16,
                    color: AppColors.textMuted,
                  ),
                ),
                const SizedBox(width: AppSpace.sm),
                Expanded(
                  child: Text(
                    'لا يرى ثابت حسابك ولا أرصدتك ولا عملاءك. ما تكتبه هنا يُرسل إلى خدمة «داري» لتجهيز الرد.',
                    style: AppTypography.bodySmall(),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}

class _Suggestion extends StatelessWidget {
  const _Suggestion({
    required this.icon,
    required this.question,
    required this.onTap,
  });

  final IconData icon;
  final String question;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: AppColors.surfaceLight,
    shape: RoundedRectangleBorder(
      borderRadius: AppDecorations.roundedMedium,
      side: const BorderSide(color: AppColors.borderLight),
    ),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
        child: Row(
          children: [
            Icon(icon, size: 20, color: AppColors.primary),
            const SizedBox(width: AppSpace.md),
            Expanded(
              child: Text(
                question,
                style: AppTypography.titleSmall(color: AppColors.textPrimary),
              ),
            ),
            const Icon(
              AppIcons.chevronEnd,
              size: 18,
              color: AppColors.textMuted,
            ),
          ],
        ),
      ),
    ),
  );
}

class _Conversation extends StatelessWidget {
  const _Conversation({
    required this.state,
    required this.scroll,
    required this.onResend,
    required this.onAskAgain,
  });

  final AssistantState state;
  final ScrollController scroll;
  final ValueChanged<String> onResend;
  final VoidCallback onAskAgain;

  static bool _sameDay(DateTime a, DateTime b) =>
      DateUtils.isSameDay(a.toLocal(), b.toLocal());

  @override
  Widget build(BuildContext context) {
    final messages = state.messages;
    final waiting = state.awaitingReply ? 1 : 0;
    return ListView.builder(
      controller: scroll,
      // Newest first from the bottom, so the last message stays in view when
      // the keyboard opens or a reply arrives.
      reverse: true,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      itemCount: messages.length + waiting,
      itemBuilder: (context, position) {
        if (position < waiting) {
          return state.late
              ? _LateReply(onAskAgain: onAskAgain)
              : const AssistantTyping();
        }
        final index = messages.length - 1 - (position - waiting);
        final message = messages[index];
        final before = index == 0 ? null : messages[index - 1];
        final newDay = before == null || !_sameDay(before.at, message.at);
        return Column(
          key: ValueKey(message.id),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (newDay)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: AppSpace.md),
                child: Text(
                  formatDayHeading(message.at),
                  textAlign: TextAlign.center,
                  style: AppTypography.bodySmall(),
                ),
              ),
            AssistantBubble(
              message: message,
              startsGroup: newDay || before.fromUser != message.fromUser,
              offline: state.link == AssistantLink.offline,
              onResend: () => onResend(message.id),
              onCopy: () => _copy(context, message),
            ),
          ],
        );
      },
    );
  }

  Future<void> _copy(BuildContext context, AssistantMessage message) async {
    await Clipboard.setData(ClipboardData(text: message.text));
    if (!context.mounted) return;
    TopNotice.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('نُسخت الرسالة')));
  }
}

class _LateReply extends StatelessWidget {
  const _LateReply({required this.onAskAgain});

  final VoidCallback onAskAgain;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsetsDirectional.only(start: 40, top: AppSpace.sm),
    child: Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(
          'تأخر الرد أكثر من المعتاد. سيظهر هنا فور وصوله.',
          style: AppTypography.bodySmall(),
        ),
        TextButton(onPressed: onAskAgain, child: const Text('اسأل مجددًا')),
      ],
    ),
  );
}

class _Composer extends StatelessWidget {
  const _Composer({required this.input, required this.onSend});

  final TextEditingController input;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) => Container(
    padding: EdgeInsets.fromLTRB(
      12,
      10,
      12,
      MediaQuery.paddingOf(context).bottom + 8,
    ),
    decoration: const BoxDecoration(
      color: AppColors.surfaceLight,
      border: Border(top: BorderSide(color: AppColors.borderLight)),
    ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: TextField(
                controller: input,
                minLines: 1,
                maxLines: 5,
                textInputAction: TextInputAction.newline,
                keyboardType: TextInputType.multiline,
                inputFormatters: [
                  LengthLimitingTextInputFormatter(
                    AssistantController.maxLength,
                  ),
                ],
                style: AppTypography.bodyLarge(),
                decoration: InputDecoration(
                  hintText: 'اكتب سؤالك…',
                  hintStyle: AppTypography.bodyLarge(
                    color: AppColors.textMuted,
                  ),
                  isDense: true,
                  filled: true,
                  fillColor: AppColors.backgroundLight,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 13,
                  ),
                  border: _border(AppColors.borderLight),
                  enabledBorder: _border(AppColors.borderLight),
                  focusedBorder: _border(AppColors.primary),
                ),
              ),
            ),
            const SizedBox(width: AppSpace.sm),
            ValueListenableBuilder(
              valueListenable: input,
              builder: (context, value, _) => IconButton.filled(
                tooltip: 'إرسال',
                onPressed: value.text.trim().isEmpty ? null : onSend,
                style: IconButton.styleFrom(
                  fixedSize: const Size.square(48),
                  backgroundColor: AppColors.primary,
                  foregroundColor: AppColors.white,
                  disabledBackgroundColor: AppColors.primaryContainer,
                  disabledForegroundColor: AppColors.textMuted,
                ),
                icon: const Icon(Icons.send_rounded, size: 21),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          'مساعد آلي وقد يخطئ. لا تكتب كلمة مرور أو رمز تحقق.',
          textAlign: TextAlign.center,
          style: AppTypography.bodySmall().copyWith(
            fontSize: AppTypeSize.caption,
          ),
        ),
      ],
    ),
  );

  static OutlineInputBorder _border(Color color) => OutlineInputBorder(
    borderRadius: AppDecorations.roundedLarge,
    borderSide: BorderSide(color: color),
  );
}
