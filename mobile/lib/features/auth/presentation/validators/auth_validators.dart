/// Shared validation and phone normalization for all authentication screens.
class AuthValidators {
  AuthValidators._();

  static String normalizeDigits(String value) {
    final buffer = StringBuffer();
    for (final rune in value.runes) {
      if (rune >= 0x0660 && rune <= 0x0669) {
        buffer.writeCharCode(0x30 + rune - 0x0660);
      } else if (rune >= 0x06F0 && rune <= 0x06F9) {
        buffer.writeCharCode(0x30 + rune - 0x06F0);
      } else if (rune >= 0x30 && rune <= 0x39) {
        buffer.writeCharCode(rune);
      }
    }
    return buffer.toString();
  }

  static String normalizePhone({
    required String raw,
    required String dialCode,
  }) {
    var digits = normalizeDigits(raw);
    final countryDigits = normalizeDigits(dialCode);

    if (raw.trim().startsWith('00')) {
      digits = digits.length > 2 ? digits.substring(2) : '';
    }

    if (digits.startsWith(countryDigits) &&
        digits.length > countryDigits.length + 6) {
      // "+967 0777…": the trunk zero is dialled only inside the country and
      // never follows the country code (Italy alone keeps it).
      var national = digits.substring(countryDigits.length);
      if (national.startsWith('0') && countryDigits != '39') {
        national = national.substring(1);
      }
      return '+$countryDigits$national';
    }

    if (digits.startsWith('0')) {
      digits = digits.substring(1);
    }
    return '+$countryDigits$digits';
  }

  static String normalizeE164(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty || RegExp(r'[^0-9٠-٩۰-۹\s().+\-]').hasMatch(trimmed)) {
      throw const FormatException('Phone contains invalid characters.');
    }
    var digits = normalizeDigits(trimmed);
    if (trimmed.startsWith('00')) {
      digits = digits.length > 2 ? digits.substring(2) : '';
    }
    if (digits.length < 8 || digits.length > 15) {
      throw const FormatException('Phone must contain 8 to 15 digits.');
    }
    return '+$digits';
  }

  static String? phoneError({required String raw, required String dialCode}) {
    final value = raw.trim();
    if (value.isEmpty) return 'يرجى إدخال رقم الهاتف';
    if (RegExp(r'[^0-9٠-٩۰-۹\s().+\-]').hasMatch(value)) {
      return 'رقم الهاتف يحتوي على أحرف أو رموز غير صحيحة';
    }

    final fullPhone = normalizePhone(raw: value, dialCode: dialCode);
    final digits = normalizeDigits(fullPhone);
    if (digits.length < 8 || digits.length > 15) {
      return 'يرجى إدخال رقم هاتف صحيح ومكتمل';
    }
    return null;
  }

  static String? nameError(String value) {
    final name = value.trim();
    if (name.isEmpty) return 'يرجى إدخال الاسم';
    if (name.length < 2) return 'الاسم قصير جدًا';
    if (name.length > 120) return 'الاسم طويل جدًا';
    if (RegExp(r'[\u0000-\u001F]').hasMatch(name)) {
      return 'الاسم يحتوي على محارف غير صالحة';
    }
    return null;
  }

  /// Arabic-Indic and Persian digits in a password become 0-9, so the same
  /// password works from an Arabic or a Latin keyboard. Other characters are
  /// kept as typed.
  static String normalizePasswordDigits(String value) {
    final buffer = StringBuffer();
    for (final rune in value.runes) {
      if (rune >= 0x0660 && rune <= 0x0669) {
        buffer.writeCharCode(0x30 + rune - 0x0660);
      } else if (rune >= 0x06F0 && rune <= 0x06F9) {
        buffer.writeCharCode(0x30 + rune - 0x06F0);
      } else {
        buffer.writeCharCode(rune);
      }
    }
    return buffer.toString();
  }

  /// The forms to try for an existing password: digits as 0-9 first, then
  /// as typed, for an account whose password was saved with Arabic digits
  /// before passwords were normalized.
  static List<String> passwordCandidates(String value) {
    final normalized = normalizePasswordDigits(value);
    return normalized == value ? [value] : [normalized, value];
  }

  static String? passwordError(String value) {
    if (value.isEmpty) return 'يرجى إدخال كلمة المرور';
    if (value.length < 8) return 'كلمة المرور يجب ألا تقل عن 8 أحرف أو أرقام';
    if (value.length > 128) return 'كلمة المرور يجب ألا تتجاوز 128 حرفاً';
    return null;
  }

  static String normalizeOtp(String value) => normalizeDigits(value);

  static String? otpError(String value) {
    final code = normalizeOtp(value.trim());
    if (!RegExp(r'^\d{6}$').hasMatch(code)) {
      return 'رمز التحقق يجب أن يتكون من 6 أرقام';
    }
    return null;
  }
}
