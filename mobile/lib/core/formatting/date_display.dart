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

/// Month and year: مارس 2026.
String formatMonth(DateTime value) =>
    _format('MMMM yyyy').format(value.toLocal());

/// Heading for a group of movements on one day: اليوم، أمس، or the weekday
/// and date.
String formatDayHeading(DateTime value, {DateTime? now}) {
  final local = value.toLocal();
  final today = (now ?? DateTime.now()).toLocal();
  final day = DateTime(local.year, local.month, local.day);
  final diff = DateTime(today.year, today.month, today.day).difference(day);
  if (diff.inDays == 0) return 'اليوم';
  if (diff.inDays == 1) return 'أمس';
  return _format('EEEE yyyy/MM/dd').format(local);
}
