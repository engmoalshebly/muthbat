import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/features/auth/data/account_password_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// The server and the sign-in are replaced; the order of the steps and what
/// the caller is told are the service's own.
class _Passwords extends AccountPasswordService {
  _Passwords({required this.server, required this.signIns});

  final AccountPasswordResult server;

  /// One outcome per sign-in attempt: null signs in, anything else is thrown.
  final List<Object?> signIns;
  final sent = <Map<String, dynamic>>[];
  final signedInWith = <String>[];

  @override
  Future<AccountPasswordResult> send(Map<String, dynamic> body) async {
    sent.add(body);
    return server;
  }

  @override
  Future<void> signIn(String password) async {
    signedInWith.add(password);
    final outcome = signIns[signedInWith.length - 1];
    if (outcome != null) throw outcome;
  }
}

void main() {
  setUp(() => AccountPasswordService.signInRetryDelay = Duration.zero);

  Future<AccountPasswordResult> change(_Passwords service) =>
      service.change(currentPassword: 'old-pass-1', newPassword: 'new-pass-١٢');

  test('a change is followed by a sign-in with the new password', () async {
    final service = _Passwords(
      server: AccountPasswordResult.success,
      signIns: [null],
    );
    expect(await change(service), AccountPasswordResult.success);
    // Saved, and signed in, with 0-9 digits.
    expect(service.sent.single['new_password'], 'new-pass-12');
    expect(service.signedInWith, ['new-pass-12']);
  });

  test('the sign-in is tried again when the network drops', () async {
    final service = _Passwords(
      server: AccountPasswordResult.success,
      signIns: [
        AuthRetryableFetchException(),
        AuthRetryableFetchException(),
        null,
      ],
    );
    expect(await change(service), AccountPasswordResult.success);
    expect(service.signedInWith, hasLength(3));
  });

  test('says to sign in again when no session could be opened', () async {
    final service = _Passwords(
      server: AccountPasswordResult.success,
      signIns: List.filled(3, AuthRetryableFetchException()),
    );
    expect(await change(service), AccountPasswordResult.signInAgain);
    expect(service.signedInWith, hasLength(3));
  });

  test(
    'a lost answer counts as a change when the new password signs in',
    () async {
      final service = _Passwords(
        server: AccountPasswordResult.offline,
        signIns: [null],
      );
      expect(await change(service), AccountPasswordResult.success);
    },
  );

  test(
    'a lost answer stays a failure when the password is unchanged',
    () async {
      final service = _Passwords(
        server: AccountPasswordResult.offline,
        signIns: [const AuthException('Invalid login credentials')],
      );
      expect(await change(service), AccountPasswordResult.offline);
      expect(service.signedInWith, hasLength(1));
    },
  );

  test('a refused change never signs in', () async {
    final service = _Passwords(
      server: AccountPasswordResult.wrongPassword,
      signIns: const [],
    );
    expect(await change(service), AccountPasswordResult.wrongPassword);
    expect(service.signedInWith, isEmpty);
  });
}
