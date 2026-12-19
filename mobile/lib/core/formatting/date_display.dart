import 'package:intl/intl.dart';

/// Arabic patterns when the locale data is loaded (always in the app),
/// plain patterns otherwise (some widget tests skip localizations).
DateFormat _format(String pattern) {
  try {
    return DateFormat(pattern, 'ar');
  } catch (_) {
    return DateFormat(pattern);
  }
}

/// Date and time as shown everywhere in the app: 2026/12/19 - 09:30 ص.
String formatDateTime(DateTime value) =>
    _format('yyyy/MM/dd - hh:mm a').format(value.toLocal());

/// Time of day only: 09:30 ص.
String formatTimeOfDay(DateTime value) =>
    _format('hh:mm a').format(value.toLocal());
