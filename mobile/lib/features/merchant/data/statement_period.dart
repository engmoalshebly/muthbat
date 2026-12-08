/// A statement period chosen as whole calendar days on this device.
///
/// The ledger stores instants; the server and the local totals both use the
/// half-open range `[start, endExclusive)`. Picking 1 to 6 December therefore
/// means `[1 Dec 00:00, 7 Dec 00:00)` in local time, so the last chosen day is
/// included in full. The instants are sent in UTC so the server reads exactly
/// the same range whatever the database session time zone is.
class StatementPeriod {
  final DateTime firstDay;
  final DateTime lastDay;

  StatementPeriod._(this.firstDay, this.lastDay);

  factory StatementPeriod(DateTime first, DateTime last) {
    final firstDay = DateTime(first.year, first.month, first.day);
    final lastDay = DateTime(last.year, last.month, last.day);
    if (lastDay.isBefore(firstDay)) {
      throw ArgumentError('تاريخ النهاية يسبق تاريخ البداية.');
    }
    return StatementPeriod._(firstDay, lastDay);
  }

  /// The last [days] calendar days, today included.
  factory StatementPeriod.lastDays(int days, {DateTime? now}) {
    if (days < 1) throw ArgumentError.value(days, 'days');
    final today = now ?? DateTime.now();
    final last = DateTime(today.year, today.month, today.day);
    return StatementPeriod(
      DateTime(last.year, last.month, last.day - (days - 1)),
      last,
    );
  }

  /// Local midnight at the start of [firstDay].
  DateTime get start => firstDay;

  /// Local midnight after [lastDay]: the first instant NOT in the period.
  DateTime get endExclusive =>
      DateTime(lastDay.year, lastDay.month, lastDay.day + 1);

  /// Number of calendar days covered, both ends included.
  int get dayCount => _dayNumber(lastDay) - _dayNumber(firstDay) + 1;

  String get fromIso => start.toUtc().toIso8601String();
  String get toIso => endExclusive.toUtc().toIso8601String();

  /// The first day of a stored period, as a local calendar date.
  static DateTime firstDayOf(String periodFromIso) {
    final local = DateTime.parse(periodFromIso).toLocal();
    return DateTime(local.year, local.month, local.day);
  }

  /// The last day a stored period includes. Its end is exclusive, so the
  /// day shown to the reader is the day of the instant just before it.
  static DateTime lastDayOf(String periodToIso) {
    final local = DateTime.parse(
      periodToIso,
    ).toLocal().subtract(const Duration(microseconds: 1));
    return DateTime(local.year, local.month, local.day);
  }

  // Calendar arithmetic in UTC avoids daylight-saving hours changing a count.
  static int _dayNumber(DateTime day) =>
      DateTime.utc(day.year, day.month, day.day).millisecondsSinceEpoch ~/
      Duration.millisecondsPerDay;
}
