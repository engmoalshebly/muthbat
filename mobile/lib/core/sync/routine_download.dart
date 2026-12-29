/// When the background may skip a download because nothing can have changed
/// without the live connection saying so.
///
/// Only downloads that nobody asked for go through here. Opening the app, a
/// change the server announces, the network coming back and tapping sync all
/// download at once, and what this phone has to send never waits for it.
class RoutineDownload {
  RoutineDownload({required this.usual, required this.whileLive});

  /// How often to download when the server cannot announce changes.
  final Duration usual;

  /// How often while it can. Some things are not announced (a customer's
  /// name, the store's settings, a member's expenses), and an announcement
  /// can be lost, so this still comes round.
  final Duration whileLive;

  String? _owner;
  DateTime? _startedAt;
  bool _complete = false;

  void started(String owner, DateTime now) {
    _owner = owner;
    _startedAt = now;
    _complete = false;
  }

  /// The download that started last brought everything it asked for.
  void completed() => _complete = true;

  /// Something new is known to wait on the server, so what was downloaded
  /// before no longer covers it. Unless a download follows and completes, the
  /// usual interval applies again.
  void outdated() => _complete = false;

  /// Work was stopped on purpose. A download it cut short, or one still
  /// [wanted], does not wait for its turn; one that completed still counts.
  void interrupted({bool wanted = false}) {
    if (wanted || !_complete) _startedAt = null;
  }

  /// [liveSince] is when the live connection last came up, or null while it
  /// is down. A download that failed, or that began before the connection
  /// was up, may have missed a change that no announcement will repeat.
  bool due(String owner, DateTime now, {DateTime? liveSince}) {
    final started = _startedAt;
    if (started == null || _owner != owner) return true;
    final age = now.difference(started);
    // A clock moved backwards must not postpone the download indefinitely.
    if (age.isNegative) return true;
    final covered =
        _complete && liveSince != null && !started.isBefore(liveSince);
    return age >= (covered ? whileLive : usual);
  }
}
