import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/app/router/back_cover.dart';
import 'package:muthbat/features/app_lock/app_lock_overlay.dart';
import 'package:muthbat/features/app_lock/app_lock_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late GlobalKey<NavigatorState> navigator;
  var exits = 0;

  Future<void> open(WidgetTester tester, {required bool locked}) async {
    exits = 0;
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({
      if (locked) 'app_lock_pin_hash_v1': 'configured',
    });
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'SystemNavigator.pop') exits++;
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      BackCoverGuard(
        navigatorKey: navigator,
        child: MaterialApp(
          navigatorKey: navigator,
          builder: (_, child) => AppLockOverlay(child: child!),
          home: const Scaffold(body: Text('home')),
        ),
      ),
    );
    navigator.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('page')),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(AppLockScreen), locked ? findsOneWidget : findsNothing);
  }

  /// Android's back swipe, as the engine reports it.
  Future<void> swipe(WidgetTester tester) async {
    Future<void> send(String method, [Object? arguments]) =>
        tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          'flutter/backgesture',
          const StandardMethodCodec().encodeMethodCall(
            MethodCall(method, arguments),
          ),
          (_) {},
        );
    await send('startBackGesture', {
      'touchOffset': [5.0, 300.0],
      'progress': 0.0,
      'swipeEdge': 0,
    });
    await tester.pump();
    await send('commitBackGesture');
    await tester.pumpAndSettle();
  }

  testWidgets('back on the lock keeps the hidden page and the app open', (
    tester,
  ) async {
    await open(tester, locked: true);
    for (var i = 0; i < 3; i++) {
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    }
    expect(navigator.currentState!.canPop(), isTrue);
    expect(find.byType(AppLockScreen), findsOneWidget);
    expect(exits, 0);
  });

  testWidgets('the back swipe on the lock keeps the hidden page', (
    tester,
  ) async {
    await open(tester, locked: true);
    await swipe(tester);
    await swipe(tester);
    expect(navigator.currentState!.canPop(), isTrue);
    expect(exits, 0);
  });

  testWidgets('back closes a dialog of the lock, not the lock', (tester) async {
    await open(tester, locked: true);
    showDialog<void>(
      context: tester.element(find.byType(AppLockScreen)),
      builder: (_) => const AlertDialog(content: Text('lock dialog')),
    );
    await tester.pumpAndSettle();
    expect(find.text('lock dialog'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('lock dialog'), findsNothing);
    expect(find.byType(AppLockScreen), findsOneWidget);
    expect(navigator.currentState!.canPop(), isTrue);
  });

  testWidgets(
    'without a lock, back and the swipe work as usual',
    (tester) async {
      await open(tester, locked: false);
      await swipe(tester);
      expect(navigator.currentState!.canPop(), isFalse);
      await tester.binding.handlePopRoute();
      expect(exits, 1);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}
