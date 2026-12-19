/// Fixed-point money helper. Monetary values cross the API as canonical
/// decimal strings and are represented internally as four-decimal minor units.
class Money {
  static const int scale = 4;
  static const int factor = 10000;

  final int minorUnits;
  const Money.fromMinorUnits(this.minorUnits);

  factory Money.fromText(String value) {
    final normalized = _asciiDigits(value.trim()).replaceAll(',', '');
    if (!RegExp(r'^-?\d+(\.\d{1,4})?$').hasMatch(normalized)) {
      throw const FormatException('Invalid monetary amount');
    }
    final negative = normalized.startsWith('-');
    final unsigned = negative ? normalized.substring(1) : normalized;
    final parts = unsigned.split('.');
    final fraction = (parts.length == 2 ? parts[1] : '').padRight(scale, '0');
    final minor =
        int.parse(parts[0]) * factor +
        (fraction.isEmpty ? 0 : int.parse(fraction));
    return Money.fromMinorUnits(negative ? -minor : minor);
  }

  /// Arabic keyboards type Arabic-Indic (٠-٩) or Persian (۰-۹) digits and
  /// the Arabic decimal separator; read them as the ASCII equivalents.
  static String _asciiDigits(String value) {
    final out = StringBuffer();
    for (final rune in value.runes) {
      if (rune >= 0x0660 && rune <= 0x0669) {
        out.writeCharCode(0x30 + rune - 0x0660);
      } else if (rune >= 0x06F0 && rune <= 0x06F9) {
        out.writeCharCode(0x30 + rune - 0x06F0);
      } else if (rune == 0x066B) {
        out.write('.');
      } else if (rune == 0x066C) {
        out.write(',');
      } else {
        out.writeCharCode(rune);
      }
    }
    return out.toString();
  }

  factory Money.fromNum(num value) => Money.fromText(value.toString());

  factory Money.fromCurrencyText(String value, {required int decimalScale}) {
    if (decimalScale < 0 || decimalScale > scale) {
      throw RangeError.range(decimalScale, 0, scale, 'decimalScale');
    }
    final money = Money.fromText(value);

    if (!money.fitsScale(decimalScale)) {
      throw FormatException(
        'Amount supports at most $decimalScale decimal places',
      );
    }
    return money;
  }

  bool fitsScale(int decimalScale) {
    if (decimalScale < 0 || decimalScale > scale) {
      throw RangeError.range(decimalScale, 0, scale, 'decimalScale');
    }
    return minorUnits % _pow10(scale - decimalScale) == 0;
  }

  /// Show at least cents in amount messages without hiding finer units.
  String toDisplayString() {
    final exact = toDecimalString();
    return fitsScale(2)
        ? exact.substring(0, exact.length - 2)
        : toCompactString();
  }

  String toCompactString() =>
      toDecimalString().replaceFirst(RegExp(r'\.?0+$'), '');

  static int _pow10(int exponent) {
    var result = 1;
    for (var i = 0; i < exponent; i++) {
      result *= 10;
    }
    return result;
  }

  static Money? tryParse(String value) {
    try {
      return Money.fromText(value);
    } on FormatException {
      return null;
    }
  }

  String toDecimalString() {
    final absolute = minorUnits.abs();
    final whole = absolute ~/ factor;
    final fraction = (absolute % factor).toString().padLeft(scale, '0');
    return '${minorUnits < 0 ? '-' : ''}$whole.$fraction';
  }

  double toDouble() => minorUnits / factor;

  Money operator +(Money other) =>
      Money.fromMinorUnits(minorUnits + other.minorUnits);

  Money operator -(Money other) =>
      Money.fromMinorUnits(minorUnits - other.minorUnits);
}
