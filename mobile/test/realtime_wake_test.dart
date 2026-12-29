import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/core/sync/realtime_wake.dart';

void main() {
  late List<Set<WakeSource>> wakes;
  late List<String> opened, closed;
  late void Function(WakeSource) event;
  late void Function(bool) status;
  late void Function() ready;
  late DateTime now;
  late RealtimeWake wake;

  setUp(() {
    wakes = [];
    opened = [];
    closed = [];
    now = DateTime.utc(2026, 12, 29, 10);
    wake = RealtimeWake(
      onWake: wakes.add,
      delay: const Duration(seconds: 1),
      now: () => now,
      open: (owner, onEvent, onStatus, onReady) {
        opened.add(owner);
        event = onEvent;
        status = onStatus;
        ready = onReady;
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

  test('it is live from the server\'s confirmation until it drops', () {
    wake.follow('a');
    status(true);
    expect(wake.liveSince('a'), isNull);
    ready();
    expect(wake.liveSince('a'), now);
    expect(wake.liveSince('b'), isNull);
    status(false);
    expect(wake.liveSince('a'), isNull);
    status(true);
    now = now.add(const Duration(minutes: 1));
    ready();
    expect(wake.liveSince('a'), now);
    wake.follow('b');
    expect(wake.liveSince('a'), isNull);
    expect(wake.liveSince('b'), isNull);
    wake.dispose();
  });

  test('a confirmation for the account before does not count', () {
    wake.follow('a');
    final old = ready;
    wake.follow('b');
    old();
    expect(wake.liveSince('b'), isNull);
  });

  group('a change to a notification', () {
    test('that only records its delivery wakes nothing', () {
      expect(
        notificationWake(
          isNew: false,
          record: {'delivery_status': 'sent', 'read_at': null},
        ),
        isEmpty,
      );
    });
    test('that marks it read refreshes the inbox alone', () {
      final sources = notificationWake(
        isNew: false,
        record: {'read_at': '2026-12-29T10:00:00Z'},
      );
      expect(sources, {WakeSource.inbox});
      expect(wakeDownloadsLedger(sources), isFalse);
      expect(wakeDownloadsCustomerSide(sources, storeOpen: false), isFalse);
    });
    test('that arrives without its contents still refreshes the inbox', () {
      expect(notificationWake(isNew: false, record: {}), {WakeSource.inbox});
    });
  });

  test('a new notification refreshes the side it is for', () {
    final merchant = notificationWake(
      isNew: true,
      record: {
        'data': {'workspace': 'merchant'},
      },
    );
    expect(wakeDownloadsLedger(merchant), isTrue);
    expect(wakeDownloadsCustomerSide(merchant, storeOpen: true), isFalse);
    for (final record in <Map<String, dynamic>>[
      {
        'data': {'workspace': 'customer'},
      },
      {},
    ]) {
      final sources = notificationWake(isNew: true, record: record);
      expect(sources, contains(WakeSource.inbox));
      expect(wakeDownloadsCustomerSide(sources, storeOpen: true), isTrue);
    }
  });

  test('a ledger change refreshes the customer side with no store open', () {
    const ledger = {WakeSource.ledger};
    expect(wakeDownloadsCustomerSide(ledger, storeOpen: false), isTrue);
    expect(wakeDownloadsCustomerSide(ledger, storeOpen: true), isFalse);
  });
}
