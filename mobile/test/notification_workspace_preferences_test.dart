import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/features/notifications/notification_repository.dart';

void main() {
  test('a workspace switch overrides only that workspace', () {
    final document = <String, dynamic>{
      'push_enabled': true,
      'financial_enabled': true,
      'disputes_enabled': false,
      'reminders_enabled': true,
      'by_workspace': {
        'merchant': {'push_enabled': false},
      },
    };
    final merchant = NotificationRepository.effectivePreferences(
      document,
      'merchant',
    );
    final customer = NotificationRepository.effectivePreferences(
      document,
      'customer',
    );
    final shared = NotificationRepository.effectivePreferences(document, null);
    expect(merchant['push_enabled'], false);
    expect(merchant['disputes_enabled'], false, reason: 'falls back to shared');
    expect(customer['push_enabled'], true);
    expect(shared['push_enabled'], true);
    expect(shared.containsKey('by_workspace'), false);
  });

  test('missing values default to on', () {
    final prefs = NotificationRepository.effectivePreferences({}, 'customer');
    expect(prefs.values.every((v) => v == true), true);
    expect(prefs.length, NotificationRepository.preferenceKeys.length);
  });
}
