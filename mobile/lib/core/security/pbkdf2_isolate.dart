import 'dart:convert';
import 'dart:isolate';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';

/// Derives a PBKDF2-HMAC-SHA256 key from [password] on a background isolate.
///
/// Uses the pure-Dart implementation on purpose: it runs on every platform
/// and Android version, and produces byte-identical output to the
/// `Pbkdf2(...).deriveKey(secretKey: SecretKey(utf8.encode(password)))`
/// calls this replaces, so existing backups and stored PIN hashes still
/// match. The point is to keep hundreds of thousands of HMAC rounds off the
/// UI isolate, not to change the algorithm.
Future<List<int>> pbkdf2Sha256InIsolate({
  required String password,
  required List<int> salt,
  required int iterations,
  required int bits,
}) {
  final passwordBytes = utf8.encode(password);
  final saltBytes = List<int>.of(salt);
  return Isolate.run(() async {
    final kdf = DartPbkdf2(
      macAlgorithm: const DartHmac(DartSha256()),
      iterations: iterations,
      bits: bits,
      // No need to yield to an event loop: this isolate has nothing else to do.
      pausePeriod: Duration.zero,
    );
    final key = await kdf.deriveKey(
      secretKey: SecretKeyData(passwordBytes),
      nonce: saltBytes,
    );
    return key.extractBytes();
  }, debugName: 'pbkdf2');
}
