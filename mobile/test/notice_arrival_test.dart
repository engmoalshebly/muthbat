import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/core/services/push_notification_service.dart';

void main() {
  test('only a push from the other party counts as an arrival', () {
    final push = PushNotificationService.instance;
    final changes = push.changes.value;
    final arrivals = push.arrivals.value;

    // What this phone did itself, such as marking a notification read.
    push.changes.value++;
    expect(push.arrivals.value, arrivals);

    push.noticeArrived();
    expect(push.changes.value, changes + 2);
    expect(push.arrivals.value, arrivals + 1);
  });
}
