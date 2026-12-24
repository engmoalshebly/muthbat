import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/app/theme/app_theme.dart';
import 'package:muthbat/core/services/app_version_gate.dart';
import 'package:muthbat/features/app_lock/app_lock_overlay.dart';
import 'package:muthbat/features/app_lock/app_lock_screen.dart';
import 'package:muthbat/features/app_update/app_update_overlay.dart';
import 'package:muthbat/features/app_update/required_update_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _link = 'https://example.test/muthbat-6110.apk';

/// The app as `MuthbatApp` builds it: Arabic, right to left, the app theme.
Widget _app({
  Widget? home,
  TransitionBuilder? builder,
  GlobalKey<NavigatorState>? navigatorKey,
}) => MaterialApp(
  navigatorKey: navigatorKey,
  locale: const Locale('ar', 'SA'),
  supportedLocales: const [Locale('ar', 'SA')],
  localizationsDelegates: const [
    GlobalMaterialLocalizations.delegate,
    GlobalWidgetsLocalizations.delegate,
    GlobalCupertinoLocalizations.delegate,
  ],
  theme: AppTheme.lightTheme,
  builder: builder,
  home: home ?? const Scaffold(body: Center(child: Text('الدفتر'))),
);

AppVersionGate _gate({
  required int build,
  int min = 6105,
  int latest = 6110,
  String? url = _link,
  String? message,
}) {
  final gate = AppVersionGate.forTesting(
    build: build,
    // Nothing is due: these tests are about what is shown.
    hasSession: () => false,
  );
  addTearDown(gate.dispose);
  gate.debugSetPolicy(
    AppVersionPolicy(
      minBuild: min,
      latestBuild: latest,
      updateUrl: url,
      message: message,
    ),
  );
  return gate;
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  group('the required-update page', () {
    testWidgets('offers the update and the way on, in Arabic', (tester) async {
      final opened = <Uri>[];
      var continued = 0;
      await tester.pumpWidget(
        _app(
          home: RequiredUpdatePage(
            message: null,
            updateLink: Uri.parse(_link),
            installedVersion: '0.2.24 (6104)',
            onContinue: () => continued++,
            openLink: (link) async {
              opened.add(link);
              return true;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('حدّث التطبيق'), findsOneWidget);
      expect(find.text(RequiredUpdatePage.defaultMessage), findsOneWidget);
      expect(find.text('الإصدار المثبّت: 0.2.24 (6104)'), findsOneWidget);
      expect(
        Directionality.of(tester.element(find.text('تحديث الآن'))),
        TextDirection.rtl,
      );

      await tester.tap(find.text('تحديث الآن'));
      await tester.pumpAndSettle();
      expect(opened, [Uri.parse(_link)]);
      expect(continued, 0);

      await tester.ensureVisible(find.text('متابعة بدون مزامنة'));
      await tester.tap(find.text('متابعة بدون مزامنة'));
      await tester.pumpAndSettle();
      expect(continued, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('shows the server message in place of its own text', (
      tester,
    ) async {
      await tester.pumpWidget(
        _app(
          home: RequiredUpdatePage(
            message: 'الإصدار 0.2.26 يصلح خطأ في الأرصدة.',
            updateLink: Uri.parse(_link),
            onContinue: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('الإصدار 0.2.26 يصلح خطأ في الأرصدة.'), findsOneWidget);
      expect(find.text(RequiredUpdatePage.defaultMessage), findsNothing);
    });

    testWidgets('has no update button without a link, and still a way on', (
      tester,
    ) async {
      var continued = 0;
      await tester.pumpWidget(
        _app(
          home: RequiredUpdatePage(
            message: null,
            updateLink: null,
            onContinue: () => continued++,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('تحديث الآن'), findsNothing);
      expect(find.text('متابعة بدون مزامنة'), findsOneWidget);
      await tester.ensureVisible(find.text('متابعة بدون مزامنة'));
      await tester.tap(find.text('متابعة بدون مزامنة'));
      expect(continued, 1);
    });

    testWidgets('says so when the link cannot be opened', (tester) async {
      await tester.pumpWidget(
        _app(
          home: RequiredUpdatePage(
            message: null,
            updateLink: Uri.parse(_link),
            onContinue: () {},
            openLink: (_) async => false,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('تحديث الآن'));
      await tester.pumpAndSettle();
      expect(find.text('تعذر فتح رابط التحديث. أعد المحاولة.'), findsOneWidget);
      expect(find.text('متابعة بدون مزامنة'), findsOneWidget);
    });

    testWidgets('fits a small phone with a long message', (tester) async {
      tester.view.physicalSize = const Size(360, 560);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      var continued = 0;
      await tester.pumpWidget(
        _app(
          home: RequiredUpdatePage(
            message: 'رسالة طويلة من الخادم ' * 13,
            updateLink: Uri.parse(_link),
            installedVersion: '0.2.24 (6104)',
            onContinue: () => continued++,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      // The way on is reached by scrolling, never cut off.
      await tester.ensureVisible(find.text('متابعة بدون مزامنة'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('متابعة بدون مزامنة'));
      expect(continued, 1);
      expect(tester.takeException(), isNull);
    });
  });

  group('the overlay', () {
    testWidgets('covers the app while an update is required, until passed', (
      tester,
    ) async {
      final navigator = GlobalKey<NavigatorState>();
      final gate = _gate(build: 6104, message: 'حدّث لتعود المزامنة.');
      await tester.pumpWidget(
        _app(
          navigatorKey: navigator,
          builder: (context, child) =>
              AppUpdateOverlay(gate: gate, child: child!),
        ),
      );
      await tester.pumpAndSettle();
      final appNavigator = navigator.currentState;

      expect(find.text('حدّث لتعود المزامنة.'), findsOneWidget);
      expect(find.text('تحديث الآن'), findsOneWidget);
      // The app is still there underneath, untouched.
      expect(find.text('الدفتر'), findsOneWidget);

      await tester.ensureVisible(find.text('متابعة بدون مزامنة'));
      await tester.tap(find.text('متابعة بدون مزامنة'));
      await tester.pumpAndSettle();

      expect(find.byType(RequiredUpdatePage), findsNothing);
      expect(find.text('الدفتر'), findsOneWidget);
      expect(navigator.currentState, same(appNavigator));
      // Passing the page does not bring synchronisation back.
      expect(gate.syncBlocked, isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('appears when a policy read on resume refuses the build', (
      tester,
    ) async {
      final gate = _gate(build: 6109);
      await tester.pumpWidget(
        _app(
          builder: (context, child) =>
              AppUpdateOverlay(gate: gate, child: child!),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(RequiredUpdatePage), findsNothing);

      gate.debugSetPolicy(
        const AppVersionPolicy(minBuild: 6110, latestBuild: 6110),
      );
      await tester.pumpAndSettle();
      expect(find.byType(RequiredUpdatePage), findsOneWidget);
      // No link was given: only the way on.
      expect(find.text('تحديث الآن'), findsNothing);
      expect(find.text('متابعة بدون مزامنة'), findsOneWidget);
    });

    testWidgets('stays under the app lock', (tester) async {
      FlutterSecureStorage.setMockInitialValues({
        'app_lock_pin_hash_v1': 'configured',
      });
      final gate = _gate(build: 6104);
      await tester.pumpWidget(
        _app(
          builder: (context, child) => AppLockOverlay(
            child: AppUpdateOverlay(gate: gate, child: child!),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(AppLockScreen), findsOneWidget);
      expect(find.byType(RequiredUpdatePage), findsOneWidget);
      // The lock is what answers a touch where both are drawn.
      final lock = tester.getRect(find.byType(AppLockScreen));
      final result = tester.hitTestOnBinding(lock.center);
      final hit = result.path.map((entry) => entry.target).toSet();
      expect(
        hit.contains(tester.renderObject(find.byType(AppLockScreen))),
        isTrue,
      );
      expect(
        hit.contains(tester.renderObject(find.byType(RequiredUpdatePage))),
        isFalse,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('mentions a newer build once, without covering the app', (
      tester,
    ) async {
      final opened = <Uri>[];
      final gate = _gate(build: 6109);
      await tester.pumpWidget(
        _app(
          builder: (context, child) => AppUpdateOverlay(
            gate: gate,
            openLink: (link) async {
              opened.add(link);
              return true;
            },
            child: child!,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(RequiredUpdatePage), findsNothing);
      expect(find.text('يتوفر إصدار أحدث من مُثبَت'), findsOneWidget);
      expect(find.text('الدفتر'), findsOneWidget);
      // The notice sits above the app, not on top of it.
      expect(
        tester.getBottomLeft(find.byType(UpdateAvailableNotice)).dy,
        lessThanOrEqualTo(tester.getTopLeft(find.byType(Scaffold)).dy),
      );

      await tester.tap(find.text('تحديث'));
      await tester.pumpAndSettle();
      expect(opened, [Uri.parse(_link)]);
      expect(find.text('يتوفر إصدار أحدث من مُثبَت'), findsNothing);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt(AppVersionGate.dismissedBuildKey), 6110);
      expect(tester.takeException(), isNull);
    });

    testWidgets('closing the notice keeps it closed for that build', (
      tester,
    ) async {
      final navigator = GlobalKey<NavigatorState>();
      final gate = _gate(build: 6109, url: null);
      await tester.pumpWidget(
        _app(
          navigatorKey: navigator,
          builder: (context, child) =>
              AppUpdateOverlay(gate: gate, child: child!),
        ),
      );
      await tester.pumpAndSettle();
      final appNavigator = navigator.currentState;
      expect(find.text('يتوفر إصدار أحدث من مُثبَت'), findsOneWidget);
      // Nothing to open without a link.
      expect(find.text('تحديث'), findsNothing);

      final close = find.byIcon(Icons.close_rounded);
      expect(tester.widget<Icon>(close).semanticLabel, 'إغلاق');
      await tester.tap(close);
      await tester.pumpAndSettle();
      expect(find.text('يتوفر إصدار أحدث من مُثبَت'), findsNothing);
      expect(gate.showUpdateNotice, isFalse);
      expect(navigator.currentState, same(appNavigator));

      gate.debugSetPolicy(
        const AppVersionPolicy(minBuild: 6105, latestBuild: 6111),
      );
      await tester.pumpAndSettle();
      expect(find.text('يتوفر إصدار أحدث من مُثبَت'), findsOneWidget);
    });

    testWidgets('shows nothing for a current or an unknown build', (
      tester,
    ) async {
      for (final build in [6110, 0]) {
        final gate = _gate(build: build);
        await tester.pumpWidget(
          _app(
            builder: (context, child) =>
                AppUpdateOverlay(gate: gate, child: child!),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(RequiredUpdatePage), findsNothing);
        expect(find.text('يتوفر إصدار أحدث من مُثبَت'), findsNothing);
        expect(find.text('الدفتر'), findsOneWidget);
      }
    });
  });
}
