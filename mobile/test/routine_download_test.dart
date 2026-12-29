import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/core/sync/account_sync_host.dart';
import 'package:muthbat/core/sync/routine_download.dart';

void main() {
  final start = DateTime.utc(2026, 12, 29, 10);
  DateTime at(int minutes) => start.add(Duration(minutes: minutes));
  late RoutineDownload routine;
  setUp(
    () => routine = RoutineDownload(
      usual: const Duration(minutes: 3),
      whileLive: const Duration(minutes: 10),
    ),
  );
  void download(int minute, {bool completes = true}) {
    routine.started('a', at(minute));
    if (completes) routine.completed();
  }

  test('nothing downloaded yet is due', () {
    expect(routine.due('a', start, liveSince: start), isTrue);
  });

  test('without the live connection the usual interval holds', () {
    download(0);
    expect(routine.due('a', at(2)), isFalse);
    expect(routine.due('a', at(3)), isTrue);
  });

  test('with it, a complete download holds for longer', () {
    download(1);
    expect(routine.due('a', at(10), liveSince: start), isFalse);
    expect(routine.due('a', at(11), liveSince: start), isTrue);
  });

  test('the connection dropping brings the usual interval back at once', () {
    download(1);
    expect(routine.due('a', at(5), liveSince: start), isFalse);
    expect(routine.due('a', at(5)), isTrue);
  });

  test('a failed download does not wait the longer interval', () {
    download(1, completes: false);
    expect(routine.due('a', at(3), liveSince: start), isFalse);
    expect(routine.due('a', at(4), liveSince: start), isTrue);
  });

  test('a download from before the connection is not trusted for longer', () {
    download(0);
    expect(routine.due('a', at(3), liveSince: at(1)), isTrue);
  });

  test('another account does not inherit the schedule', () {
    download(0);
    expect(routine.due('b', at(1), liveSince: start), isTrue);
  });

  test('an interrupted download is repeated, a complete one is not', () {
    download(0);
    routine.interrupted();
    expect(routine.due('a', at(1)), isFalse);
    download(1, completes: false);
    routine.interrupted();
    expect(routine.due('a', at(1)), isTrue);
  });

  test('a clock moved backwards does not postpone the download', () {
    download(60);
    expect(routine.due('a', at(0), liveSince: start), isTrue);
  });

  test('a change known to wait ends the longer interval', () {
    download(0);
    routine.outdated();
    expect(routine.due('a', at(2), liveSince: start), isFalse);
    expect(routine.due('a', at(3), liveSince: start), isTrue);
  });

  test('a download still wanted when work stopped does not wait', () {
    download(0);
    routine.interrupted(wanted: true);
    expect(routine.due('a', at(1), liveSince: start), isTrue);
  });

  test('a download counted from just after its tick is due on the next', () {
    final host = RoutineDownload(
      usual: AccountSyncHost.downloadEvery,
      whileLive: AccountSyncHost.downloadEveryLive,
    );
    const late = Duration(milliseconds: 400);
    host.started('a', start.add(late));
    host.completed();
    expect(host.due('a', start.add(AccountSyncHost.tick)), isTrue);
    expect(host.due('a', at(8), liveSince: start), isFalse);
    expect(host.due('a', at(10), liveSince: start), isTrue);
  });
}
