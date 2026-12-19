import 'package:local_auth/local_auth.dart';

/// Thin wrapper so the rest of the app never touches `local_auth` directly
/// and every failure mode (no hardware, not enrolled, user cancel, lockout)
/// collapses to a single boolean the UI can act on without inspecting
/// platform-specific exception types.
class BiometricAuth {
  BiometricAuth({LocalAuthentication? auth})
    : _auth = auth ?? LocalAuthentication();

  static final instance = BiometricAuth();

  final LocalAuthentication _auth;

  /// Whether a fingerprint or face is enrolled and usable now.
  /// `canCheckBiometrics` alone is true on a phone with a sensor but no
  /// enrolled finger, where every prompt then fails at once.
  Future<bool> get isAvailable async {
    try {
      if (!await _auth.isDeviceSupported() || !await _auth.canCheckBiometrics) {
        return false;
      }
      return (await _auth.getAvailableBiometrics()).isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  Future<bool> authenticate({required String reason}) async =>
      (await attempt(reason: reason)).succeeded;

  /// Like [authenticate], with the reason for a failure in Arabic; null when
  /// the person simply cancelled.
  Future<BiometricResult> attempt({required String reason}) async {
    try {
      final ok = await _auth.authenticate(
        localizedReason: reason,
        biometricOnly: true,
        persistAcrossBackgrounding: true,
      );
      return ok
          ? const BiometricResult.success()
          : const BiometricResult.failed('لم يتم التعرّف. حاول مرة أخرى.');
    } on LocalAuthException catch (e) {
      return BiometricResult.failed(biometricFailureMessage(e.code));
    } catch (_) {
      return const BiometricResult.failed('تعذر استخدام البصمة الآن.');
    }
  }
}

class BiometricResult {
  const BiometricResult.success() : succeeded = true, message = null;
  const BiometricResult.failed(this.message) : succeeded = false;

  final bool succeeded;
  final String? message;
}

String? biometricFailureMessage(LocalAuthExceptionCode code) => switch (code) {
  LocalAuthExceptionCode.userCanceled ||
  LocalAuthExceptionCode.systemCanceled ||
  LocalAuthExceptionCode.userRequestedFallback => null,
  LocalAuthExceptionCode.noBiometricsEnrolled =>
    'لا توجد بصمة أو وجه مسجّل في الهاتف. سجّله من إعدادات الهاتف أولًا.',
  LocalAuthExceptionCode.noCredentialsSet =>
    'ضع قفلًا للشاشة في إعدادات الهاتف أولًا، ثم سجّل البصمة.',
  LocalAuthExceptionCode.noBiometricHardware =>
    'هذا الهاتف لا يدعم البصمة أو التعرّف على الوجه.',
  LocalAuthExceptionCode.temporaryLockout ||
  LocalAuthExceptionCode.biometricLockout =>
    'البصمة موقوفة مؤقتًا بعد محاولات كثيرة. افتح قفل الهاتف ثم حاول مجددًا.',
  _ => 'تعذر استخدام البصمة الآن. حاول مرة أخرى.',
};
