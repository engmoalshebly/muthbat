import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/core/security/pbkdf2_isolate.dart';

void main() {
  // Backups and PIN hashes made before the KDF moved off the UI isolate must
  // still open, so the isolate helper has to match the old call byte for byte.
  for (final password in ['kalimat-sirr-1', 'كلمة سر عربية', '123456']) {
    test('matches the previous in-isolate derivation for "$password"', () async {
      final salt = List<int>.generate(16, (i) => i * 7 % 256);
      final previous = await (await Pbkdf2(
        macAlgorithm: Hmac.sha256(),
        iterations: 1000,
        bits: 256,
      ).deriveKey(secretKey: SecretKey(utf8.encode(password)), nonce: salt))
          .extractBytes();

      final now = await pbkdf2Sha256InIsolate(
        password: password,
        salt: salt,
        iterations: 1000,
        bits: 256,
      );

      expect(now, previous);
    });
  }

  test('matches the RFC 7914 PBKDF2-HMAC-SHA256 test vector', () async {
    final key = await pbkdf2Sha256InIsolate(
      password: 'passwd',
      salt: utf8.encode('salt'),
      iterations: 1,
      bits: 512,
    );
    expect(
      key.map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
      '55ac046e56e3089fec1691c22544b605f94185216dde0465e68b9d57c20dacbc'
      '49ca9cccf179b645991664b39d77ef317c71b845b1e30bd509112041d3a19783',
    );
  });
}
