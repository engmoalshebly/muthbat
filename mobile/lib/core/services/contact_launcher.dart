import 'package:flutter/foundation.dart';
import 'package:url_launcher/url_launcher.dart';

import '../validation/customer_phone.dart';

/// Opens the phone or WhatsApp for a number people typed freely.
class ContactLauncher {
  ContactLauncher._();

  /// The first phone number in [raw], ready to dial, or null without one.
  static String? dialable(String? raw) {
    if (raw == null) return null;
    final text = raw.replaceAllMapped(RegExp('[٠-٩۰-۹]'), (match) {
      final code = match[0]!.codeUnitAt(0);
      return '${code - (code >= 0x6f0 ? 0x6f0 : 0x660)}';
    });
    // A slash, comma, new line or spaced dash separates two numbers.
    for (final part in text.split(RegExp(r'[/،,;|\n]|\s[-–]\s'))) {
      final run = RegExp(r'\+?\d[\d\s().\-]*').allMatches(part);
      for (final match in run) {
        final whole = _digits(match[0]!);
        if (_isNumber(whole)) return whole;
        // Two numbers with only a space between them.
        final first = _digits(match[0]!.trim().split(RegExp(r'\s+')).first);
        if (whole.length > 15 && _isNumber(first)) return first;
      }
    }
    return null;
  }

  static String _digits(String value) =>
      '${value.startsWith('+') ? '+' : ''}${value.replaceAll(RegExp(r'\D'), '')}';

  static bool _isNumber(String value) =>
      RegExp(r'^\+?\d{6,15}$').hasMatch(value);

  static Uri? whatsAppUri(String phone) {
    final number = dialable(phone);
    if (number == null) return null;
    try {
      return Uri.parse(
        'https://wa.me/${normalizeCustomerPhone(number).substring(1)}',
      );
    } on FormatException {
      return null;
    }
  }

  static Future<bool> call(String raw) async {
    final number = dialable(raw);
    return number != null && await _open(Uri(scheme: 'tel', path: number));
  }

  static Future<bool> whatsApp(String phone) async {
    final uri = whatsAppUri(phone);
    return uri != null && await _open(uri);
  }

  static Future<bool> _open(Uri uri) async {
    try {
      return await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (e) {
      debugPrint('[ContactLauncher] ${uri.scheme}: ${e.runtimeType}');
      return false;
    }
  }
}
