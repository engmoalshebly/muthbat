import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/features/app_lock/app_lock_screen.dart';
import 'package:muthbat/features/auth/data/account_password_service.dart';
import 'package:muthbat/features/auth/presentation/screens/change_password_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakePasswords extends AccountPasswordService {
  _FakePasswords(this.result);
  final AccountPasswordResult result;
  final calls = <(String, String)>[];

  @override
  Future<AccountPasswordResult> change({
    required String currentPassword,
    required String newPassword,
  }) async {
    calls.add((currentPassword, newPassword));
    return result;
  }
}

Widget _app(Widget child) => MaterialApp(
  home: Directionality(textDirection: TextDirection.rtl, child: child),
);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  group('change password while signed in', () {
    Future<void> fill(WidgetTester tester, String a, String b, String c) async {
      final fields = find.byType(TextFormField);
      await tester.enterText(fields.at(0), a);
      await tester.enterText(fields.at(1), b);
      await tester.enterText(fields.at(2), c);
      await tester.tap(find.text('حفظ كلمة المرور'));
      await tester.pumpAndSettle();
    }

    testWidgets('needs the current password and a matching new one', (
      tester,
    ) async {
      final service = _FakePasswords(AccountPasswordResult.success);
      await tester.pumpWidget(_app(ChangePasswordScreen(service: service)));

      await fill(tester, '', 'new-password', 'other-password');
      expect(find.text('أدخل كلمة المرور الحالية'), findsOneWidget);
      expect(find.text('كلمتا المرور غير متطابقتين'), findsOneWidget);

      await fill(tester, 'same-password', 'same-password', 'same-password');
      expect(
        find.text('كلمة المرور الجديدة يجب أن تختلف عن الحالية'),
        findsOneWidget,
      );
      expect(service.calls, isEmpty);
    });

    testWidgets('sends both passwords and shows a wrong current password', (
      tester,
    ) async {
      final service = _FakePasswords(AccountPasswordResult.wrongPassword);
      await tester.pumpWidget(_app(ChangePasswordScreen(service: service)));

      await fill(tester, 'old-password', 'new-password', 'new-password');

      expect(service.calls, [('old-password', 'new-password')]);
      expect(find.text('كلمة المرور الحالية غير صحيحة'), findsOneWidget);
    });
  });

  group('forgotten app-lock PIN', () {
    testWidgets('without a signed-in account nothing is unlocked', (
      tester,
    ) async {
      var unlocked = false;
      await tester.pumpWidget(
        _app(
          AppLockScreen(
            onUnlocked: () => unlocked = true,
            hasAccountSession: () => false,
            verifyPassword: (_) async => AccountPasswordResult.success,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('نسيت الرمز؟'));
      await tester.pumpAndSettle();

      expect(find.textContaining('مسح كل بيانات التطبيق'), findsOneWidget);
      await tester.tap(find.text('رجوع'));
      await tester.pumpAndSettle();
      expect(unlocked, isFalse);
    });

    testWidgets(
      'without an account the way out erases the device after typed consent',
      (tester) async {
        var unlocked = false;
        var wiped = 0;
        await tester.pumpWidget(
          _app(
            AppLockScreen(
              onUnlocked: () => unlocked = true,
              hasAccountSession: () => false,
              verifyPassword: (_) async => AccountPasswordResult.success,
              wipeDevice: () async => wiped++,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('نسيت الرمز؟'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('مسح بيانات التطبيق'));
        await tester.pumpAndSettle();

        // The button stays disabled until the word is typed.
        await tester.tap(find.text('مسح كل البيانات'));
        await tester.pumpAndSettle();
        expect(wiped, 0);
        await tester.enterText(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(TextField),
          ),
          'مسح',
        );
        await tester.pump();
        await tester.tap(find.text('مسح كل البيانات'));
        await tester.pumpAndSettle();

        expect(wiped, 1);
        expect(find.text('مُسحت بيانات التطبيق من هذا الجهاز'), findsOneWidget);
        // The lock is not lifted over the old screens: the app restarts.
        expect(unlocked, isFalse);
      },
    );

    testWidgets('a wrong account password keeps the lock', (tester) async {
      var unlocked = false;
      final tried = <String>[];
      await tester.pumpWidget(
        _app(
          AppLockScreen(
            onUnlocked: () => unlocked = true,
            hasAccountSession: () => true,
            verifyPassword: (password) async {
              tried.add(password);
              return password == 'account-password'
                  ? AccountPasswordResult.success
                  : AccountPasswordResult.wrongPassword;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('نسيت الرمز؟'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField).last, 'guess');
      await tester.tap(find.text('إلغاء القفل'));
      await tester.pumpAndSettle();
      expect(find.text('كلمة المرور غير صحيحة'), findsOneWidget);
      expect(unlocked, isFalse);

      await tester.enterText(find.byType(TextField).last, 'account-password');
      await tester.tap(find.text('إلغاء القفل'));
      await tester.pumpAndSettle();
      expect(tried, ['guess', 'account-password']);
      expect(unlocked, isTrue);
    });
  });
}
