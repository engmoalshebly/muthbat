import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show Bidi;

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_decorations.dart';
import '../../../app/theme/app_scale.dart';
import '../../../app/theme/app_typography.dart';
import '../../../core/formatting/date_display.dart';
import '../data/assistant_message.dart';
import 'assistant_mark.dart';

const _corner = Radius.circular(AppDecorations.radiusMedium);
const _tail = Radius.circular(AppDecorations.radiusTiny);

/// The assistant writes from the start side beside its mark, the person from
/// the other side in the brand's green.
class AssistantBubble extends StatelessWidget {
  const AssistantBubble({
    super.key,
    required this.message,
    required this.startsGroup,
    required this.offline,
    required this.onResend,
    required this.onCopy,
  });

  final AssistantMessage message;
  final bool startsGroup, offline;
  final VoidCallback onResend, onCopy;

  @override
  Widget build(BuildContext context) {
    final mine = message.fromUser;
    final refused = message.delivery == AssistantDelivery.refused;
    return Padding(
      padding: EdgeInsets.only(top: startsGroup ? AppSpace.md : AppSpace.xs),
      child: Row(
        mainAxisAlignment: mine
            ? MainAxisAlignment.end
            : MainAxisAlignment.start,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (mine)
            const SizedBox(width: 48)
          else
            SizedBox(
              width: 40,
              child: startsGroup
                  ? const Align(
                      alignment: AlignmentDirectional.topStart,
                      child: AssistantMark(size: 30),
                    )
                  : null,
            ),
          Flexible(
            child: Column(
              crossAxisAlignment: mine
                  ? CrossAxisAlignment.end
                  : CrossAxisAlignment.start,
              children: [
                Semantics(
                  label: mine ? 'رسالتك' : 'رد ثابت',
                  child: Material(
                    color: mine ? AppColors.primary : AppColors.surfaceLight,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadiusDirectional.only(
                        topStart: !mine && startsGroup ? _tail : _corner,
                        topEnd: mine && startsGroup ? _tail : _corner,
                        bottomStart: _corner,
                        bottomEnd: _corner,
                      ).resolve(Directionality.of(context)),
                      side: mine
                          ? BorderSide.none
                          : const BorderSide(color: AppColors.borderLight),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onLongPress: onCopy,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                        child: Text.rich(
                          TextSpan(children: _spans(message.text)),
                          // A message in English reads from its own side.
                          textDirection: Bidi.startsWithLtr(message.text)
                              ? TextDirection.ltr
                              : TextDirection.rtl,
                          style: AppTypography.bodyLarge(
                            color: mine
                                ? AppColors.white
                                : AppColors.textPrimary,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 3, 4, 0),
                  child: refused ? _refused() : _status(),
                ),
              ],
            ),
          ),
          if (!mine) const SizedBox(width: 24),
        ],
      ),
    );
  }

  Widget _status() {
    final waiting = message.delivery == AssistantDelivery.waiting;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          waiting && offline
              ? 'تُرسل عند عودة الإنترنت'
              : formatTimeOfDay(message.at),
          style: AppTypography.bodySmall().copyWith(
            fontSize: AppTypeSize.caption,
          ),
        ),
        if (message.fromUser) ...[
          const SizedBox(width: 4),
          Icon(
            waiting ? Icons.schedule_rounded : Icons.check_rounded,
            size: 14,
            color: waiting ? AppColors.textMuted : AppColors.primary,
            semanticLabel: waiting ? 'بانتظار الإرسال' : 'أُرسلت',
          ),
        ],
      ],
    );
  }

  Widget _refused() => Wrap(
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      Text(
        'لم تُرسل الرسالة',
        style: AppTypography.bodySmall(color: AppColors.error),
      ),
      TextButton(onPressed: onResend, child: const Text('أعد الإرسال')),
    ],
  );
}

/// The assistant marks button names with `**`; everything else is plain text.
List<TextSpan> _spans(String text) {
  final parts = text.split('**');
  // An odd number of markers: one of them is a character of the text.
  if (parts.length.isEven) return [TextSpan(text: text)];
  return [
    for (final (index, part) in parts.indexed)
      if (part.isNotEmpty)
        TextSpan(
          text: part,
          style: index.isOdd
              ? const TextStyle(fontWeight: FontWeight.w700)
              : null,
        ),
  ];
}

/// Shown from the moment a question is accepted until its answer arrives.
class AssistantTyping extends StatefulWidget {
  const AssistantTyping({super.key});

  @override
  State<AssistantTyping> createState() => _AssistantTypingState();
}

class _AssistantTypingState extends State<AssistantTyping>
    with SingleTickerProviderStateMixin {
  late final _beat = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _beat.stop();
    } else if (!_beat.isAnimating) {
      _beat.repeat();
    }
  }

  @override
  void dispose() {
    _beat.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'ثابت يجهّز الرد',
    liveRegion: true,
    excludeSemantics: true,
    child: Padding(
      padding: const EdgeInsets.only(top: AppSpace.md),
      child: Row(
        children: [
          const SizedBox(
            width: 40,
            child: Align(
              alignment: AlignmentDirectional.topStart,
              child: AssistantMark(size: 30),
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(
              color: AppColors.surfaceLight,
              borderRadius: AppDecorations.roundedMedium,
              border: Border.all(color: AppColors.borderLight),
            ),
            child: AnimatedBuilder(
              animation: _beat,
              builder: (context, _) => Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var dot = 0; dot < 3; dot++)
                    Container(
                      width: 7,
                      height: 7,
                      margin: const EdgeInsets.symmetric(horizontal: 2.5),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: AppColors.primary.withValues(
                          alpha: _strength((_beat.value - dot * .16) % 1),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text('يجهّز الرد…', style: AppTypography.bodySmall()),
          ),
        ],
      ),
    ),
  );

  /// Each dot brightens and fades over the first half of its turn.
  static double _strength(double t) =>
      t < .5 ? .3 + .7 * (1 - (t * 4 - 1).abs()) : .3;
}
