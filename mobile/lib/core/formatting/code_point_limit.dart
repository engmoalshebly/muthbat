import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// The start of [text] that fits in [limit] code points, which is how the
/// server counts. `maxLength` alone counts what is seen: a letter and its
/// vowel mark are one there, and two for the server.
String limitCodePoints(String text, int limit) {
  if (text.runes.length <= limit) return text;
  var length = 0;
  final kept = StringBuffer();
  // Whole characters, so that no letter loses its mark.
  for (final character in text.characters) {
    length += character.runes.length;
    if (length > limit) break;
    kept.write(character);
  }
  return kept.toString();
}

/// Stops input at [limit] code points.
class CodePointLimitFormatter extends TextInputFormatter {
  const CodePointLimitFormatter(this.limit);

  final int limit;

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final text = limitCodePoints(newValue.text, limit);
    if (text == newValue.text) return newValue;
    // Typing inside a full field must not push out its end.
    if (oldValue.text.runes.length == limit && oldValue.selection.isCollapsed) {
      return oldValue;
    }
    int within(int offset) => math.min(offset, text.length);
    final composing = newValue.composing;
    return TextEditingValue(
      text: text,
      selection: newValue.selection.copyWith(
        baseOffset: within(newValue.selection.baseOffset),
        extentOffset: within(newValue.selection.extentOffset),
      ),
      composing: composing.isValid && composing.start < text.length
          ? TextRange(start: composing.start, end: within(composing.end))
          : TextRange.empty,
    );
  }
}

/// The counter under a field with a [CodePointLimitFormatter].
InputCounterWidgetBuilder codePointCounter(TextEditingController controller) =>
    (
      context, {
      required currentLength,
      required maxLength,
      required isFocused,
    }) {
      final theme = Theme.of(context);
      final length = controller.text.runes.length;
      return Text(
        '$length/$maxLength',
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
        semanticsLabel: MaterialLocalizations.of(
          context,
        ).remainingTextFieldCharacterCount(math.max(0, maxLength! - length)),
      );
    };
