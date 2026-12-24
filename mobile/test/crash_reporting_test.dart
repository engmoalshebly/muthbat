import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/core/telemetry/crash_reporting.dart';
import 'package:sentry_flutter/sentry_flutter.dart';

void main() {
  test('disabled without a DSN', () => expect(CrashReporting.enabled, isFalse));

  test('a report keeps the error and its place, not what it quotes', () {
    const quoted =
        "SqfliteFfiException: sql 'INSERT INTO local_business_customers' "
        'args [Saleh Ahmed, 12500]';
    final event = SentryEvent(
      message: SentryMessage(quoted),
      exceptions: [
        SentryException(
          type: 'DatabaseException',
          value: quoted,
          stackTrace: SentryStackTrace(
            frames: [SentryStackFrame(function: 'saveLedgerEntry', lineNo: 7)],
          ),
        ),
      ],
      breadcrumbs: [
        Breadcrumb(category: 'console', message: quoted),
        Breadcrumb(category: 'app.lifecycle', message: quoted),
      ],
      contexts: Contexts()..['flutter_error_details'] = {'information': quoted},
    );

    final sent = jsonEncode(CrashReporting.sanitize(event).toJson());

    expect(sent, isNot(contains('Saleh')));
    expect(sent, isNot(contains('12500')));
    expect(sent, contains('DatabaseException'));
    expect(sent, contains('saveLedgerEntry'));
    expect(sent, contains('app.lifecycle'));
  });
}
