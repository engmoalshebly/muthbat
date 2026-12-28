import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/core/sync/realtime_wake.dart';

void main() {
  late List<Set<WakeSource>> wakes;
  late List<String> opened, closed;
  late void Function(WakeSource) event;
  late void Function(bool) status;
  late RealtimeWake wake;

  setUp(() {
    wakes = [];
    opened = [];
    closed = [];
    wake = RealtimeWake(
      onWake: wakes.add,
      delay: const Duration(seconds: 1),
      open: (owner, onEvent, onStatus) {
        opened.add(owner);
        event = onEvent;
        status = onStatus;
        return () async => closed.add(owner);
      },
    );
  });

  testWidgets('a burst of changes asks for one sync', (tester) async {
    wake.follow('a');
    status(true);
    event(WakeSource.ledger);
    event(WakeSource.ledger);
    event(WakeSource.inbox);
    expect(wakes, isEmpty);
    await tester.pump(const Duration(seconds: 1));
    expect(wakes, [
      {WakeSource.ledger, WakeSource.inbox},
    ]);
    event(WakeSource.ledger);
    await tester.pump(const Duration(seconds: 1));
    expect(wakes, hasLength(2));
  });

  testWidgets('connecting the first time asks for nothing', (tester) async {
    wake.follow('a');
    status(true);
    await tester.pump(const Duration(seconds: 5));
    expect(wakes, isEmpty);
  });

  testWidgets('a connection that returns catches up on what it missed', (
    tester,
  ) async {
    wake.follow('a');
    status(true);
    status(false);
    await tester.pump(const Duration(minutes: 1));
    expect(wakes, isEmpty);
    status(true);
    await tester.pump(const Duration(seconds: 1));
    expect(wakes, [WakeSource.values.toSet()]);
  });

  testWidgets('another account gets its own connection and no old events', (
    tester,
  ) async {
    wake.follow('a');
    final old = event;
    event(WakeSource.ledger);
    wake.follow('a');
    expect(opened, ['a']);
    wake.follow('b');
    expect(opened, ['a', 'b']);
    old(WakeSource.ledger);
    await tester.pump(const Duration(seconds: 2));
    expect(closed, ['a']);
    expect(wakes, isEmpty);
  });

  test('a new notification downloads the ledger, a changed one does not', () {
    expect(wakeDownloadsLedger({WakeSource.inbox}), isFalse);
    expect(wakeDownloadsLedger({WakeSource.inbox, WakeSource.notice}), isTrue);
    expect(wakeDownloadsLedger({WakeSource.ledger}), isTrue);
  });

  testWidgets('signing out closes the connection', (tester) async {
    wake.follow('a');
    event(WakeSource.inbox);
    wake.follow(null);
    await tester.pump(const Duration(seconds: 2));
    expect(closed, ['a']);
    expect(wakes, isEmpty);
  });
}
