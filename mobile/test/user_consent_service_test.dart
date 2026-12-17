import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/core/services/user_consent_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  group('consent check only lets network failures through', () {
    test('offline, DNS and timeout errors are transient', () {
      expect(
        UserConsentService.isTransientError(TimeoutException('slow')),
        isTrue,
      );
      expect(
        UserConsentService.isTransientError(
          const SocketException('Failed host lookup: example.supabase.co'),
        ),
        isTrue,
      );
    });

    test('database and permission errors are not', () {
      expect(
        UserConsentService.isTransientError(
          const PostgrestException(
            message: 'permission denied for table user_consents',
            code: '42501',
          ),
        ),
        isFalse,
      );
      expect(
        UserConsentService.isTransientError(StateError('unexpected')),
        isFalse,
      );
    });
  });
}
