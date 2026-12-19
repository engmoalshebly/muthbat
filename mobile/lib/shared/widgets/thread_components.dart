import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'form_sheet_components.dart';
import '../../app/theme/app_colors.dart';
import '../../app/theme/app_decorations.dart';
import '../../app/theme/app_scale.dart';
import '../../app/theme/app_typography.dart';

/// Shared pieces for the dispute and shop-request screens on both sides, so
/// the lists, conversations and composers look and behave the same.

DateFormat _format(String pattern) {
  try {
    return DateFormat(pattern, 'ar');
  } catch (_) {
    return DateFormat(pattern);
  }
}

/// Short time for a list row or a message: the time today, «أمس» with the
/// time yesterday, the date otherwise.
String threadTimeLabel(DateTime value, {DateTime? now}) {
  final local = value.toLocal();
  final today = (now ?? DateTime.now()).toLocal();
  final days = DateTime(
    today.year,
    today.month,
    today.day,
  ).difference(DateTime(local.year, local.month, local.day)).inDays;
  if (days == 0) return _format('hh:mm a').format(local);
  if (days == 1) return 'أمس ${_format('hh:mm a').format(local)}';
  return _format('yyyy/MM/dd').format(local);
}

/// A rounded status label with an optional icon.
class StatusPill extends StatelessWidget {
  const StatusPill(this.label, {super.key, required this.color, this.icon});

  final String label;
  final Color color;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
    decoration: BoxDecoration(
      color: color.withValues(alpha: .1),
      borderRadius: BorderRadius.circular(AppDecorations.radiusPill),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (icon != null) ...[
          Icon(icon, size: 13, color: color),
          const SizedBox(width: 4),
        ],
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: color,
              fontSize: AppTypeSize.caption,
              fontWeight: FontWeight.w600,
              height: 1.2,
            ),
          ),
        ),
      ],
    ),
  );
}

/// A white rounded card used for summaries and panels.
class ThreadCard extends StatelessWidget {
  const ThreadCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(AppSpace.md),
    this.color = AppColors.white,
    this.borderColor = AppColors.borderLight,
    this.margin = const EdgeInsets.only(bottom: 10),
  });

  final Widget child;
  final EdgeInsetsGeometry padding, margin;
  final Color color, borderColor;

  @override
  Widget build(BuildContext context) => Container(
    margin: margin,
    padding: padding,
    decoration: BoxDecoration(
      color: color,
      borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
      border: Border.all(color: borderColor),
    ),
    child: child,
  );
}

/// One row in a list of disputes or requests.
class ThreadListCard extends StatelessWidget {
  const ThreadListCard({
    super.key,
    required this.icon,
    required this.accent,
    required this.title,
    required this.subtitle,
    required this.status,
    this.amount,
    this.time,
    this.highlight = false,
    this.onTap,
  });

  final IconData icon;
  final Color accent;
  final String title, subtitle;
  final Widget status;
  final String? amount, time;

  /// Draws attention to rows waiting for this side to act.
  final bool highlight;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Material(
      color: AppColors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
        side: BorderSide(
          color: highlight
              ? accent.withValues(alpha: .45)
              : AppColors.borderLight,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: .1),
                  borderRadius: BorderRadius.circular(
                    AppDecorations.radiusControl,
                  ),
                ),
                child: Icon(icon, color: accent, size: 21),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppTypography.titleSmall(
                              color: AppColors.textPrimary,
                            ),
                          ),
                        ),
                        if (amount != null) ...[
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              amount!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: AppTypeSize.label,
                                fontWeight: FontWeight.w700,
                                color: AppColors.textPrimary,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      subtitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.bodySmall(
                        color: AppColors.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: Align(
                            alignment: AlignmentDirectional.centerStart,
                            child: status,
                          ),
                        ),
                        if (time != null) ...[
                          const SizedBox(width: 8),
                          Text(
                            time!,
                            style: AppTypography.caption(
                              color: AppColors.textMuted,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// A message in a conversation. Messages from this side sit at the start
/// edge in the brand colour; the other side's are white.
class ThreadBubble extends StatelessWidget {
  const ThreadBubble({
    super.key,
    required this.body,
    required this.mine,
    this.sender,
    this.time,
    this.sending = false,
    this.failed = false,
    this.header,
    this.onReply,
    this.onRetry,
    this.statusText,
  });

  final String body;
  final bool mine, sending, failed;

  /// Replaces the default delivery line under the message.
  final String? statusText;
  final String? sender;
  final DateTime? time;

  /// Quoted reply or attached entry shown above the text.
  final Widget? header;
  final VoidCallback? onReply, onRetry;

  @override
  Widget build(BuildContext context) {
    final foreground = mine ? AppColors.white : AppColors.textPrimary;
    final muted = mine ? AppColors.white70 : AppColors.textMuted;
    final status = statusText != null
        ? statusText!
        : failed
        ? 'لم تُرسل • اضغط لإعادة المحاولة'
        : sending
        ? 'جارٍ الإرسال…'
        : time == null
        ? ''
        : threadTimeLabel(time!);
    return Align(
      alignment: mine
          ? AlignmentDirectional.centerStart
          : AlignmentDirectional.centerEnd,
      child: GestureDetector(
        onLongPress: onReply,
        onTap: onRetry,
        child: Container(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.sizeOf(context).width * .78,
          ),
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.fromLTRB(12, 9, 12, 7),
          decoration: BoxDecoration(
            color: failed
                ? AppColors.errorLight
                : mine
                ? AppColors.primary
                : AppColors.white,
            borderRadius: BorderRadiusDirectional.only(
              topStart: const Radius.circular(16),
              topEnd: const Radius.circular(16),
              bottomStart: Radius.circular(mine ? 4 : 16),
              bottomEnd: Radius.circular(mine ? 16 : 4),
            ),
            border: mine && !failed
                ? null
                : Border.all(
                    color: failed ? AppColors.error : AppColors.borderLight,
                  ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (sender != null) ...[
                Text(
                  sender!,
                  style: TextStyle(
                    fontSize: AppTypeSize.caption,
                    fontWeight: FontWeight.w600,
                    color: failed
                        ? AppColors.error
                        : mine
                        ? AppColors.white70
                        : AppColors.primary,
                  ),
                ),
                const SizedBox(height: 3),
              ],
              if (header != null) ...[header!, const SizedBox(height: 6)],
              Text(
                body,
                style: TextStyle(
                  fontSize: AppTypeSize.detail,
                  height: 1.5,
                  color: failed ? AppColors.textPrimary : foreground,
                ),
              ),
              if (status.isNotEmpty || onReply != null)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (sending)
                      Padding(
                        padding: const EdgeInsetsDirectional.only(end: 4),
                        child: Icon(
                          Icons.schedule_rounded,
                          size: 12,
                          color: muted,
                        ),
                      ),
                    Text(
                      status,
                      style: TextStyle(
                        fontSize: AppTypeSize.caption,
                        color: failed ? AppColors.error : muted,
                      ),
                    ),
                    if (onReply != null)
                      IconButton(
                        onPressed: onReply,
                        tooltip: 'رد',
                        visualDensity: VisualDensity.compact,
                        // Keeps the row as tall as its text; the whole bubble
                        // also replies on long press.
                        style: IconButton.styleFrom(
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        constraints: const BoxConstraints.tightFor(
                          width: 32,
                          height: 24,
                        ),
                        padding: EdgeInsets.zero,
                        icon: Icon(Icons.reply_rounded, size: 16, color: muted),
                      ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A centred note in a conversation, such as a status change.
class ThreadEventNote extends StatelessWidget {
  const ThreadEventNote({
    super.key,
    required this.label,
    required this.color,
    this.icon,
    this.body,
  });

  final String label;
  final Color color;
  final IconData? icon;
  final String? body;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Column(
      children: [
        StatusPill(label, color: color, icon: icon),
        if (body?.trim().isNotEmpty == true)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 5, 24, 0),
            child: Text(
              body!.trim(),
              textAlign: TextAlign.center,
              style: AppTypography.caption(color: AppColors.textSecondary),
            ),
          ),
      ],
    ),
  );
}

/// The message box at the bottom of a conversation.
class ThreadComposer extends StatelessWidget {
  const ThreadComposer({
    super.key,
    required this.controller,
    required this.onSend,
    required this.hint,
    this.enabled = true,
    this.sending = false,
    this.leading,
    this.above = const [],
    this.maxLength = 2000,
    this.tooltip = 'إرسال',
  });

  final TextEditingController controller;
  final String tooltip;
  final VoidCallback onSend;
  final String hint;
  final bool enabled, sending;
  final Widget? leading;

  /// Banners shown above the field (a quoted reply, an attachment, a note).
  final List<Widget> above;
  final int maxLength;

  @override
  Widget build(BuildContext context) => Container(
    decoration: const BoxDecoration(
      color: AppColors.white,
      border: Border(top: BorderSide(color: AppColors.borderLight)),
    ),
    child: SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ...above,
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                if (leading != null) ...[leading!, const SizedBox(width: 4)],
                Expanded(
                  child: TextField(
                    controller: controller,
                    enabled: enabled,
                    minLines: 1,
                    maxLines: 4,
                    maxLength: maxLength,
                    textInputAction: TextInputAction.newline,
                    style: const TextStyle(
                      fontSize: AppTypeSize.detail,
                      height: 1.45,
                    ),
                    decoration: InputDecoration(
                      hintText: hint,
                      counterText: '',
                      isDense: true,
                      filled: true,
                      fillColor: AppColors.backgroundLight,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 11,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(22),
                        borderSide: const BorderSide(
                          color: AppColors.borderLight,
                        ),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(22),
                        borderSide: const BorderSide(
                          color: AppColors.borderLight,
                        ),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(22),
                        borderSide: const BorderSide(color: AppColors.primary),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                ValueListenableBuilder<TextEditingValue>(
                  valueListenable: controller,
                  builder: (_, value, _) => IconButton.filled(
                    tooltip: tooltip,
                    onPressed:
                        enabled && !sending && value.text.trim().isNotEmpty
                        ? onSend
                        : null,
                    style: IconButton.styleFrom(
                      fixedSize: const Size(44, 44),
                      backgroundColor: AppColors.primary,
                      foregroundColor: AppColors.white,
                      disabledBackgroundColor: AppColors.primaryContainer,
                      disabledForegroundColor: AppColors.textMuted,
                    ),
                    icon: sending
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: AppColors.white,
                            ),
                          )
                        : const Icon(Icons.send_rounded, size: 20),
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

/// A small banner inside the composer, e.g. the message being replied to.
class ComposerBanner extends StatelessWidget {
  const ComposerBanner({
    super.key,
    required this.icon,
    required this.text,
    this.onClear,
    this.color = AppColors.primary,
  });

  final IconData icon;
  final String text;
  final VoidCallback? onClear;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.only(bottom: 6),
    padding: EdgeInsetsDirectional.fromSTEB(
      10,
      onClear == null ? 8 : 0,
      0,
      onClear == null ? 8 : 0,
    ),
    decoration: BoxDecoration(
      color: color.withValues(alpha: .08),
      borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
    ),
    child: Row(
      children: [
        Icon(icon, size: 16, color: color),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            text,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: AppTypography.caption(color: AppColors.textPrimary),
          ),
        ),
        if (onClear != null)
          IconButton(
            tooltip: 'إلغاء',
            onPressed: onClear,
            icon: const Icon(Icons.close_rounded, size: 18),
          ),
      ],
    ),
  );
}

/// A centred empty or error state for these lists.
class ThreadEmptyState extends StatelessWidget {
  const ThreadEmptyState({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
    this.action,
    this.color = AppColors.primary,
  });

  final IconData icon;
  final String title, message;
  final Widget? action;
  final Color color;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(28, 48, 28, 28),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 72,
          height: 72,
          decoration: BoxDecoration(
            color: color.withValues(alpha: .1),
            shape: BoxShape.circle,
          ),
          child: Icon(icon, size: 34, color: color),
        ),
        const SizedBox(height: 14),
        Text(
          title,
          textAlign: TextAlign.center,
          style: AppTypography.titleSmall(color: AppColors.textPrimary),
        ),
        const SizedBox(height: 6),
        Text(
          message,
          textAlign: TextAlign.center,
          style: AppTypography.bodySmall(
            color: AppColors.textSecondary,
          ).copyWith(height: 1.6),
        ),
        if (action != null) ...[const SizedBox(height: 16), action!],
      ],
    ),
  );
}

/// Asks for a short text in a form sheet and returns it, or null when
/// cancelled.
///
/// The sheet owns its text controller, so the controller lives until the
/// sheet has finished closing; disposing it as soon as the sheet returns
/// breaks the closing animation.
Future<String?> showThreadTextDialog(
  BuildContext context, {
  required String title,
  required String label,
  required String confirmLabel,
  String initialText = '',
  String? subtitle,
  IconData icon = Icons.chat_bubble_outline_rounded,
  int minLength = 1,
  int maxLength = 2000,
  String? tooShortMessage,
  Color? confirmColor,
}) => showModalBottomSheet<String>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  backgroundColor: AppColors.transparent,
  builder: (_) => _ThreadTextSheet(
    title: title,
    subtitle: subtitle,
    icon: icon,
    label: label,
    confirmLabel: confirmLabel,
    initialText: initialText,
    minLength: minLength,
    maxLength: maxLength,
    tooShortMessage: tooShortMessage ?? 'اكتب $minLength أحرف على الأقل',
    confirmColor: confirmColor ?? AppColors.primary,
  ),
);

class _ThreadTextSheet extends StatefulWidget {
  const _ThreadTextSheet({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.label,
    required this.confirmLabel,
    required this.initialText,
    required this.minLength,
    required this.maxLength,
    required this.tooShortMessage,
    required this.confirmColor,
  });

  final String title;
  final String? subtitle;
  final IconData icon;
  final String label;
  final String confirmLabel;
  final String initialText;
  final int minLength;
  final int maxLength;
  final String tooShortMessage;
  final Color confirmColor;

  @override
  State<_ThreadTextSheet> createState() => _ThreadTextSheetState();
}

class _ThreadTextSheetState extends State<_ThreadTextSheet> {
  late final _text = TextEditingController(text: widget.initialText);
  final _form = GlobalKey<FormState>();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _submit() {
    if (_form.currentState!.validate()) {
      Navigator.pop(context, _text.text.trim());
    }
  }

  @override
  Widget build(BuildContext context) => Form(
    key: _form,
    child: FormSheet(
      icon: widget.icon,
      accent: widget.confirmColor,
      title: widget.title,
      subtitle: widget.subtitle,
      actions: [
        sheetPrimaryButton(
          label: widget.confirmLabel,
          color: widget.confirmColor,
          onPressed: _submit,
        ),
        sheetSecondaryButton(
          label: 'تراجع',
          onPressed: () => Navigator.pop(context),
        ),
      ],
      children: [
        SheetSectionLabel(widget.label),
        TextFormField(
          controller: _text,
          autofocus: true,
          minLines: 3,
          maxLines: 5,
          maxLength: widget.maxLength,
          decoration: formFieldDecoration(),
          validator: (value) => (value ?? '').trim().length < widget.minLength
              ? widget.tooShortMessage
              : null,
        ),
      ],
    ),
  );
}
