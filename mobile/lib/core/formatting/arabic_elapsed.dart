/// Arabic counted nouns agree with the number: ساعة، ساعتين، 3 ساعات،
/// 11 ساعة. [one] and [two] are the forms used without a digit.
String arabicCount(
  int n, {
  required String one,
  required String two,
  required String few,
  required String many,
}) => switch (n) {
  1 => one,
  2 => two,
  >= 3 && <= 10 => '$n $few',
  _ => '$n $many',
};

String arabicMinutes(int n) =>
    arabicCount(n, one: 'دقيقة', two: 'دقيقتين', few: 'دقائق', many: 'دقيقة');

String arabicHours(int n) =>
    arabicCount(n, one: 'ساعة', two: 'ساعتين', few: 'ساعات', many: 'ساعة');

String arabicDayCount(int n) =>
    arabicCount(n, one: 'يوم', two: 'يومين', few: 'أيام', many: 'يومًا');

/// "منذ ساعتين", "منذ 3 أيام", "منذ 11 يومًا". Under a minute is "الآن".
String arabicSince(Duration elapsed) {
  if (elapsed.inMinutes < 1) return 'الآن';
  if (elapsed.inHours < 1) return 'منذ ${arabicMinutes(elapsed.inMinutes)}';
  if (elapsed.inDays < 1) return 'منذ ${arabicHours(elapsed.inHours)}';
  return 'منذ ${arabicDayCount(elapsed.inDays)}';
}

/// How long to wait before trying again, rounded up: "دقيقة"، "5 دقائق"،
/// "ساعتين". Under a minute still reads "دقيقة".
String arabicWait(Duration wait) {
  final seconds = wait.inSeconds < 1 ? 1 : wait.inSeconds;
  if (seconds <= 3600 && seconds % 3600 != 0) {
    return arabicMinutes((seconds / 60).ceil());
  }
  return arabicHours((seconds / 3600).ceil());
}
