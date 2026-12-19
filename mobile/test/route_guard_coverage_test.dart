import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/app/router/auth_route_guard.dart';

/// Every route the router wraps in the guard must be one the guard knows;
/// a missing entry silently shows "المسار المطلوب غير متاح".
void main() {
  test('every guarded route is known to the route guard', () {
    final source = File('lib/app/router/app_routes.dart').readAsStringSync();
    final paths = {
      for (final m in RegExp(
        r"static const String (\w+) = '([^']+)';",
      ).allMatches(source))
        m.group(1)!: m.group(2)!,
    };
    final guarded = RegExp(
      r'case (\w+):\s*return _guardedRoute\(',
    ).allMatches(source).map((m) => m.group(1)!).toList();

    expect(guarded, isNotEmpty);
    expect(guarded, containsAll(['advancedAccounting', 'automationSettings']));
    final unknown = [
      for (final name in guarded)
        if (!AuthRouteGuard.isKnownRoute(paths[name])) name,
    ];
    expect(unknown, isEmpty, reason: 'Routes missing from the guard lists');
  });
}
