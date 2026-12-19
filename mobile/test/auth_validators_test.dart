import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/features/auth/presentation/validators/auth_validators.dart';

void main() {
  group('AuthValidators', () {
    test('normalizes local and Arabic-Indic phone input', () {
      expect(
        AuthValidators.normalizePhone(raw: '٧٧١٢٣٤٥٦٧', dialCode: '+967'),
        '+967771234567',
      );
      expect(
        AuthValidators.normalizePhone(raw: '0771234567', dialCode: '+967'),
        '+967771234567',
      );
    });

    test('drops the trunk zero typed after the country code', () {
      expect(
        AuthValidators.normalizePhone(raw: '+967 0771234567', dialCode: '+967'),
        '+967771234567',
      );
      expect(
        AuthValidators.normalizePhone(raw: '9670771234567', dialCode: '+967'),
        '+967771234567',
      );
      expect(
        AuthValidators.normalizePhone(raw: '00966 0501234567', dialCode: '+966'),
        '+966501234567',
      );
      expect(
        AuthValidators.normalizePhone(raw: '+967771234567', dialCode: '+967'),
        '+967771234567',
      );
    });

    test('password digits read the same from Arabic and Latin keyboards', () {
      expect(AuthValidators.normalizePasswordDigits('كلمة١٢٣٤۵'), 'كلمة12345');
      expect(AuthValidators.normalizePasswordDigits('Pass 12!'), 'Pass 12!');
      expect(AuthValidators.passwordCandidates('abc١٢٣٤٥'), [
        'abc12345',
        'abc١٢٣٤٥',
      ]);
      expect(AuthValidators.passwordCandidates('abc12345'), ['abc12345']);
    });

    test('rejects malformed phone and password values', () {
      expect(
        AuthValidators.phoneError(raw: 'abc1234567', dialCode: '+967'),
        isNotNull,
      );
      expect(AuthValidators.passwordError('short'), isNotNull);
      expect(AuthValidators.passwordError('a' * 129), isNotNull);
      expect(AuthValidators.passwordError('valid password'), isNull);
    });

    test('accepts only six digit OTP values', () {
      expect(AuthValidators.otpError('١٢٣٤٥٦'), isNull);
      expect(AuthValidators.otpError('12345'), isNotNull);
      expect(AuthValidators.otpError('1234567'), isNotNull);
    });
  });
}
