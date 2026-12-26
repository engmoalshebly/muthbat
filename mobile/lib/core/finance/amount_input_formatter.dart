import 'package:flutter/services.dart';

/// Keeps money, quantity and price fields numeric.
///
/// Arabic-Indic (٠-٩) and Persian (۰-۹) digits typed on an Arabic keyboard
/// become ASCII digits, the Arabic decimal separator becomes `.`, the Arabic
/// thousands separator and the Arabic comma become `,`, and any other
/// character is dropped, so the value always reaches [Money] in a form it can
/// parse.
class AmountInputFormatter extends TextInputFormatter {
  const AmountInputFormatter();

  static final RegExp _disallowed = RegExp(r'[^0-9.,]');

  /// Converts Arabic-Indic and Persian digits and separators to ASCII.
  static String normalizeDigits(String value) {
    final out = StringBuffer();
    for (final rune in value.runes) {
      if (rune >= 0x0660 && rune <= 0x0669) {
        out.writeCharCode(0x30 + rune - 0x0660);
      } else if (rune >= 0x06F0 && rune <= 0x06F9) {
        out.writeCharCode(0x30 + rune - 0x06F0);
      } else if (rune == 0x066B) {
        out.write('.');
      } else if (rune == 0x066C || rune == 0x060C) {
        out.write(',');
      } else {
        out.writeCharCode(rune);
      }
    }
    return out.toString();
  }

  static String normalize(String value) =>
      normalizeDigits(value).replaceAll(_disallowed, '');

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final text = normalize(newValue.text);
    if (text == newValue.text) return newValue;
    final offset = newValue.selection.baseOffset;
    final caret = offset < 0
        ? text.length
        : normalize(
            newValue.text.substring(0, offset.clamp(0, newValue.text.length)),
          ).length;
    return TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: caret),
    );
  }
}
