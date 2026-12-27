import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:muthbat/app/theme/app_theme.dart';
import 'package:muthbat/core/services/network_status.dart';
import 'package:muthbat/features/assistant/assistant_controller.dart';
import 'package:muthbat/features/assistant/data/assistant_channel.dart';
import 'package:muthbat/features/assistant/presentation/assistant_bubble.dart';
import 'package:muthbat/features/assistant/presentation/assistant_mark.dart';
import 'package:muthbat/features/assistant/presentation/assistant_view.dart';
import 'package:muthbat/features/auth/presentation/controllers/auth_controller.dart';
import 'package:muthbat/features/customer/presentation/controllers/customer_controller.dart';
import 'package:muthbat/features/customer/presentation/screens/customer_home_screen.dart';
import 'package:muthbat/features/merchant/presentation/controllers/merchant_controller.dart';
import 'package:muthbat/features/merchant/presentation/screens/merchant_home_screen.dart';
import 'package:muthbat/shared/widgets/muthbat_bottom_nav.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'assistant_fakes.dart';

class _Auth extends StateNotifier<AuthState> implements AuthController {
  _Auth()
    : super(
        const AuthState(
          status: AuthStatus.authenticated,
          userId: 'a5600000-0000-0000-0000-000000000001',
        ),
      );
  @override
  bool get canRenewSession => false;
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

class _Merchant extends StateNotifier<MerchantDashboardState>
    implements MerchantController {
  _Merchant() : super(const MerchantDashboardState(businessName: 'بقالتي'));
  @override
  bool get hasLocalReport => true;
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

class _Customer extends StateNotifier<CustomerHomeState>
    implements CustomerController {
  _Customer() : super(const CustomerHomeState());
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

void main() {
  late FakeService service;
  setUpAll(() async {
    await initializeDateFormatting('ar');
    // The real font: the test font is twice as wide and overflows anywhere.
    await (FontLoader('Tajawal')
          ..addFont(rootBundle.load('assets/fonts/Tajawal-Regular.ttf'))
          ..addFont(rootBundle.load('assets/fonts/Tajawal-Bold.ttf')))
        .load();
  });
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    service = FakeService();
  });
  tearDown(() => NetworkStatus.debugOnline = null);

  Future<void> show(
    WidgetTester tester,
    Widget home, {
    bool offered = true,
    Size size = const Size(360, 780),
    double textScale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          assistantChannelProvider.overrideWithValue(
            offered ? testChannel : null,
          ),
          assistantProvider.overrideWith(
            (_) => testAssistant(service)..connect(),
          ),
          authControllerProvider.overrideWith((_) => _Auth()),
          merchantControllerProvider.overrideWith((_) => _Merchant()),
          customerControllerProvider.overrideWith((_) => _Customer()),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          builder: (_, child) =>
              Directionality(textDirection: TextDirection.rtl, child: child!),
          home: home,
          onGenerateRoute: (settings) => MaterialPageRoute(
            settings: settings,
            builder: (_) => AssistantScreen(
              audience: settings.arguments! as AssistantAudience,
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 60));
  }

  const page = Scaffold(
    body: AssistantView(audience: AssistantAudience.merchant),
  );

  testWidgets('a suggested question goes out and its answer appears', (
    tester,
  ) async {
    await show(tester, page);
    expect(find.text('أهلًا بك، أنا ثابت'), findsOneWidget);
    service.client.ready();
    await tester.pump();
    expect(find.textContaining('· متصل'), findsOneWidget);
    await tester.tap(find.text('كيف أسجل سداد عميل؟'));
    await tester.pump();
    expect(find.byType(AssistantTyping), findsNothing);
    service.client.accept(service.client.sent.single.$1);
    await tester.pump();
    expect(find.byType(AssistantTyping), findsOneWidget);
    service.client.reply('r1', 'اضغط **تسجيل سداد** ثم اختر العميل.');
    await tester.pump();
    expect(find.byType(AssistantTyping), findsNothing);
    expect(
      find.text('اضغط تسجيل سداد ثم اختر العميل.', findRichText: true),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    await close(tester);
  });

  testWidgets('one conversation, which can be deleted from the phone', (
    tester,
  ) async {
    await show(tester, page);
    service.client.ready();
    await tester.pump();
    final delete = find.byTooltip('حذف المحادثة من الجوال');
    expect(find.byTooltip('محادثة جديدة'), findsNothing);
    expect(delete, findsNothing, reason: 'there is nothing to delete yet');
    await tester.tap(find.text('كيف أسجل سداد عميل؟'));
    await tester.pump();
    service.client.accept(service.client.sent.single.$1);
    service.client.reply('r1', 'اختر العميل ثم سجّل السداد.');
    await tester.pump();

    await tester.tap(delete);
    await tester.pumpAndSettle();
    expect(find.textContaining('من هذا الجوال فقط'), findsOneWidget);
    await tester.tap(find.text('إلغاء'));
    await tester.pumpAndSettle();
    expect(find.text('اختر العميل ثم سجّل السداد.'), findsOneWidget);

    await tester.tap(delete);
    await tester.pumpAndSettle();
    await tester.tap(find.text('حذف من الجوال'));
    await tester.pumpAndSettle();
    expect(find.text('اختر العميل ثم سجّل السداد.'), findsNothing);
    expect(find.text('أهلًا بك، أنا ثابت'), findsOneWidget);
    expect(delete, findsNothing);
    expect(service.clients, hasLength(1));
    expect(tester.takeException(), isNull);
    await close(tester);
  });

  testWidgets('what the field accepts is sent, not dropped', (tester) async {
    await show(tester, page);
    // Each counts as one in the field and as two in the text's length.
    final question = '😀' * 600;
    await tester.enterText(find.byType(TextField), question);
    await tester.pump();
    await tester.tap(find.byTooltip('إرسال'));
    await tester.pump();
    expect(service.client.sent.single.$2, question);
    await close(tester);
  });

  testWidgets('offline, a question is kept and says when it will go', (
    tester,
  ) async {
    NetworkStatus.debugOnline = () async => false;
    await show(tester, page);
    service.client.fail();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      find.text('اكتب سؤالك الآن، ويُرسل عند عودة الإنترنت.'),
      findsOneWidget,
    );
    await tester.enterText(find.byType(TextField), 'سؤال');
    await tester.pump();
    await tester.tap(find.byTooltip('إرسال'));
    await tester.pump();
    expect(find.text('تُرسل عند عودة الإنترنت'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'سؤال'), findsNothing);
    await close(tester);
  });

  testWidgets('a refused question offers to send it again', (tester) async {
    await show(tester, page);
    service.client.ready();
    await tester.enterText(find.byType(TextField), 'سؤال');
    await tester.pump();
    await tester.tap(find.byTooltip('إرسال'));
    await tester.pump();
    service.client.refuse(service.client.sent.single.$1);
    await tester.pump();
    await tester.tap(find.text('أعد الإرسال'));
    await tester.pump();
    expect(service.client.sent, hasLength(2));
    expect(find.text('أعد الإرسال'), findsNothing);
    await close(tester);
  });

  testWidgets('the page fits a small phone at double text size', (
    tester,
  ) async {
    await show(tester, page, size: const Size(320, 640), textScale: 2);
    expect(tester.takeException(), isNull);
    service.client.ready();
    await tester.enterText(find.byType(TextField), 'سؤال طويل ' * 12);
    await tester.pump();
    await tester.tap(find.byTooltip('إرسال'));
    await tester.pump();
    service.client.accept(service.client.sent.single.$1);
    await tester.pump();
    expect(tester.takeException(), isNull);
    await close(tester);
  });

  for (final (name, home, before, after) in [
    ('merchant', const MerchantHomeScreen(), 'العملاء', 'التقارير'),
    ('customer', const CustomerHomeScreen(), 'بقالاتي', 'القيود'),
  ]) {
    Finder item(String label) => find.descendant(
      of: find.byType(MuthbatBottomNav),
      matching: find.bySemanticsLabel(RegExp('^$label')),
    );

    testWidgets('$name: the assistant sits in the middle of the bar', (
      tester,
    ) async {
      await show(tester, home, size: const Size(390, 900));
      final middle = tester.getCenter(item('المساعد')).dx;
      expect(middle, closeTo(195, 2));
      expect(tester.getCenter(item(before)).dx, greaterThan(middle));
      expect(tester.getCenter(item(after)).dx, lessThan(middle));
      expect(service.clients, hasLength(1), reason: 'connected on launch');

      await tester.tap(item(after));
      await tester.pump(const Duration(milliseconds: 300));

      Future<void> openAssistant() async {
        await tester.tap(item('المساعد'));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
      }

      await openAssistant();
      expect(
        tester.widget<AssistantView>(find.byType(AssistantView)).audience.name,
        name,
      );
      expect(
        find.byType(MuthbatBottomNav),
        findsNothing,
        reason: 'the conversation has the whole screen',
      );
      expect(service.clients, hasLength(1));
      service.client.ready();
      await tester.enterText(find.byType(TextField), 'مسودة');
      await tester.tap(find.byTooltip('رجوع'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(AssistantView), findsNothing);
      expect(
        tester
            .widget<MuthbatBottomNav>(find.byType(MuthbatBottomNav))
            .currentIndex,
        2,
        reason: 'back to the page it was opened from',
      );

      // The conversation goes on after the page is closed.
      service.client.reply('r1', 'جواب');
      await tester.pump();
      expect(service.client.closed, isFalse);
      expect(find.bySemanticsLabel('المساعد، رد جديد'), findsOneWidget);
      await openAssistant();
      expect(find.widgetWithText(TextField, 'مسودة'), findsOneWidget);
      await tester.tap(find.byTooltip('رجوع'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.bySemanticsLabel('المساعد، رد جديد'), findsNothing);
      expect(tester.takeException(), isNull);
      await close(tester);
      expect(service.client.closed, isTrue);
    });

    testWidgets('$name: no channel, no assistant', (tester) async {
      await show(tester, home, offered: false, size: const Size(390, 900));
      expect(find.byType(MuthbatBottomNav), findsOneWidget);
      expect(item('المساعد'), findsNothing);
      expect(tester.takeException(), isNull);
      await close(tester);
    });
  }

  Widget shell({Widget body = const SizedBox.expand(), VoidCallback? onAsk}) =>
      Scaffold(
        extendBody: true,
        body: body,
        bottomNavigationBar: MuthbatBottomNav(
          currentIndex: 0,
          onTap: (_) {},
          items: [
            for (final label in [
              'الرئيسية',
              'العملاء',
              'التقارير',
              'الإعدادات',
            ])
              MuthbatNavItem(
                icon: Icons.home_outlined,
                selectedIcon: Icons.home,
                label: label,
              ),
          ],
          action: MuthbatNavAction(
            label: 'المساعد',
            emblem: const AssistantMark(),
            onTap: onAsk ?? () {},
          ),
        ),
      );

  testWidgets('every label fits the narrowest phone at the largest text', (
    tester,
  ) async {
    await show(tester, shell(), size: const Size(320, 640), textScale: 2);
    final labels = find.descendant(
      of: find.byType(MuthbatBottomNav),
      matching: find.byType(Text),
    );
    expect(labels, findsNWidgets(4));
    expect({
      for (var i = 0; i < 4; i++) tester.getCenter(labels.at(i)).dy.round(),
    }, hasLength(1));
    expect(tester.takeException(), isNull);
    await close(tester);
  });

  testWidgets('lists end clear of the floating bar, touchable beside it', (
    tester,
  ) async {
    final tapped = <int>[];
    var asked = 0;
    await show(
      tester,
      shell(
        onAsk: () => asked++,
        body: Builder(
          builder: (context) => ListView.builder(
            padding: EdgeInsets.only(
              bottom: MuthbatBottomNav.clearanceOf(context),
            ),
            itemCount: 30,
            itemExtent: 60,
            itemBuilder: (_, i) => GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => tapped.add(i),
            ),
          ),
        ),
      ),
    );
    // Under the bar's edge the content is still there and answers.
    final bar = tester.getRect(find.byType(MuthbatBottomNav));
    await tester.tapAt(Offset(180, bar.top + 4));
    expect(tapped, hasLength(1));
    await tester.tapAt(tester.getCenter(find.byType(AssistantMark)));
    expect((tapped.length, asked), (1, 1));

    await tester.drag(find.byType(ListView), const Offset(0, -4000));
    await tester.pump(const Duration(seconds: 1));
    await tester.tapAt(Offset(180, bar.top - 4));
    expect(tapped.last, 29);
    await close(tester);
  });
}
