import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/app/theme/app_theme.dart';
import 'package:muthbat/features/auth/presentation/controllers/auth_controller.dart';
import 'package:muthbat/features/customer/data/models/customer_summary_model.dart';
import 'package:muthbat/features/customer/presentation/controllers/customer_controller.dart';
import 'package:muthbat/features/customer/presentation/screens/customer_home_screen.dart';
import 'package:muthbat/features/customer/presentation/screens/customer_requests_screen.dart';
import 'package:muthbat/features/payment_notices/my_payments_screen.dart';
import 'package:muthbat/features/profiles/data/profile_sharing.dart';
import 'package:muthbat/features/profiles/presentation/profile_sharing_card.dart';

const _question = 'هل تريد أن تعرفك متاجرك؟';
const _box = 'سيرى المتجر اسمك وصورتك ومدينتك';
const _setting = 'إظهار بياناتي للمتاجر المربوطة';

class _Access implements ProfileSharingAccess {
  _Access(this.value, {this.log});
  ProfileSharing? value;
  final List<String>? log;
  final sets = <bool>[];
  int reads = 0;

  /// The server's answer to a choice; at once when null.
  Completer<void>? sending;
  @override
  Future<ProfileSharing?> saved() async => value;
  @override
  Future<void> refresh() async => reads++;
  @override
  Future<String?> set(bool shared) async {
    sets.add(shared);
    log?.add('sharing:$shared');
    value = ProfileSharing(answered: true, shared: shared);
    await sending?.future;
    return null;
  }
}

class _Auth extends StateNotifier<AuthState> implements AuthController {
  _Auth()
    : super(
        const AuthState(
          status: AuthStatus.localOnly,
          userId: 'u1',
          customerDisplayName: 'أحمد',
        ),
      );
  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

class _Customer extends StateNotifier<CustomerHomeState>
    implements CustomerController {
  _Customer(super.state, this.log);
  final List<String> log;
  void synced(String at) => state = state.copyWith(updatedAt: at);
  @override
  Future<bool> respondToLinkRequest(String requestId, bool accept) async {
    log.add('answer:$accept');
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => Future<void>.value();
}

class _Pushes extends NavigatorObserver {
  final names = <String?>[];
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) =>
      names.add(route.settings.name);
}

const _summary = CustomerBusinessSummary(
  businessCustomerId: 'c1',
  businessId: 'b1',
  businessName: 'بقالة المدينة',
  currencyCode: 'YER',
  currentBalance: 0,
  entryCount: 0,
);
const _request = CustomerLinkRequestModel(
  id: 'r1',
  status: 'pending',
  businessName: 'بقالة الأمانة',
  businessCity: 'صنعاء',
  businessType: 'مواد غذائية',
  localDisplayName: '',
);
const _unanswered = ProfileSharing(answered: false, shared: false);
const _yes = ProfileSharing(answered: true, shared: true);
const _no = ProfileSharing(answered: true, shared: false);

void main() {
  late List<String> log;
  late _Pushes pushes;
  setUp(() {
    log = [];
    pushes = _Pushes();
  });

  Future<_Access> open(
    WidgetTester tester,
    ProfileSharing? sharing, {
    bool linked = true,
    bool requested = false,
    int tab = 0,
    bool page = true,
    Size size = const Size(400, 2400),
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final access = _Access(sharing, log: log);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          profileSharingAccessProvider.overrideWithValue(access),
          openPaymentNoticesProvider.overrideWith((_) => 2),
          authControllerProvider.overrideWith((_) => _Auth()),
          customerControllerProvider.overrideWith(
            (_) => _Customer(
              CustomerHomeState(
                hasCustomerAccount: true,
                updatedAt: '2026-12-26T00:00:00Z',
                summaries: [if (linked) _summary],
                linkRequests: [if (requested) _request],
              ),
              log,
            ),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          builder: (_, child) =>
              Directionality(textDirection: TextDirection.rtl, child: child!),
          navigatorObservers: [pushes],
          // Requests are answered on their own page, one tap from the home
          // page; that tap is guarded by the account, so the page is opened
          // here directly.
          home: page && tab == 0
              ? const CustomerRequestsScreen()
              : CustomerHomeScreen(initialTab: tab),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return access;
  }

  testWidgets('the home page shows one line, not the requests themselves', (
    tester,
  ) async {
    await open(tester, _unanswered, requested: true, page: false);
    expect(find.text('طلبان بانتظار ردك'), findsOneWidget);
    expect(
      find.text('ربط من بقالة الأمانة • سؤال عن ظهور بياناتك'),
      findsOneWidget,
    );
    expect(find.text('قبول الربط'), findsNothing);
    expect(find.text(_question), findsNothing);
    await tester.tap(find.text('طلبان بانتظار ردك'));
    await tester.pumpAndSettle();
    expect(pushes.names.last, '/account-screen');
  });

  testWidgets('the payments button shows how many are not settled', (
    tester,
  ) async {
    await open(tester, _yes, page: false);
    expect(find.text('سداداتي'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
  });

  testWidgets('the home page fits a narrow phone', (tester) async {
    await open(
      tester,
      _unanswered,
      requested: true,
      page: false,
      size: const Size(320, 2400),
    );
    expect(tester.takeException(), isNull);
    expect(find.text('طلبان بانتظار ردك'), findsOneWidget);
  });

  testWidgets('the line takes no room when nothing waits', (tester) async {
    await open(tester, _yes, page: false);
    expect(find.textContaining('بانتظار ردك'), findsNothing);
    expect(find.byIcon(Icons.inbox_outlined), findsNothing);
  });

  testWidgets('the page says so once everything was answered', (tester) async {
    await open(tester, _unanswered);
    await tester.tap(find.text('موافق'));
    await tester.pumpAndSettle();
    expect(find.text('لا توجد طلبات بانتظار ردك'), findsOneWidget);
  });

  testWidgets('the card asks once: «ليس الآن» saves a no and hides it', (
    tester,
  ) async {
    final access = await open(tester, _unanswered);
    expect(find.text(_question), findsOneWidget);
    await tester.tap(find.text('ليس الآن'));
    await tester.pumpAndSettle();
    expect(access.sets, [false]);
    expect(find.text(_question), findsNothing);
  });

  testWidgets('«موافق» on the card saves a yes', (tester) async {
    final access = await open(tester, _unanswered);
    await tester.tap(find.text('موافق'));
    await tester.pumpAndSettle();
    expect(access.sets, [true]);
    expect(find.text(_question), findsNothing);
  });

  testWidgets('the card is hidden until the answer was read from the server', (
    tester,
  ) async {
    await open(tester, null);
    expect(find.text(_question), findsNothing);
  });

  testWidgets('the card is not shown without a linked store or once answered', (
    tester,
  ) async {
    await open(tester, _unanswered, linked: false);
    expect(find.text(_question), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await open(tester, _no);
    expect(find.text(_question), findsNothing);
  });

  testWidgets('the settings switch is off for an unanswered customer', (
    tester,
  ) async {
    final access = await open(tester, _unanswered, tab: 3);
    expect(find.text(_setting), findsOneWidget);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(access.sets, [true]);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
    await tester.tap(find.text(_setting));
    await tester.pumpAndSettle();
    expect(access.sets, [true, false]);
  });

  testWidgets('an unknown choice is not shown as off, and is read again', (
    tester,
  ) async {
    final access = await open(tester, null, tab: 3);
    expect(tester.widget<Switch>(find.byType(Switch)).onChanged, isNull);
    expect(find.textContaining('لم نقرأ اختيارك بعد'), findsOneWidget);
    await tester.tap(find.text(_setting));
    await tester.pumpAndSettle();
    expect(access.sets, isEmpty);

    // The next successful sync reads it.
    final before = access.reads;
    access.value = _yes;
    final home =
        ProviderScope.containerOf(
              tester.element(find.byType(CustomerHomeScreen)),
            ).read(customerControllerProvider.notifier)
            as _Customer;
    home.synced('2026-12-26T01:00:00Z');
    await tester.pumpAndSettle();
    expect(access.reads, before + 1);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
  });

  testWidgets('a choice not sent yet says stores still see the old one', (
    tester,
  ) async {
    await open(
      tester,
      const ProfileSharing(answered: true, shared: false, waiting: true),
      tab: 3,
    );
    expect(find.textContaining('عند توفر الإنترنت'), findsOneWidget);
  });

  testWidgets('a slow server does not hold back accepting the link', (
    tester,
  ) async {
    final access = await open(tester, _unanswered, requested: true);
    access.sending = Completer<void>();
    await tester.tap(find.text('قبول الربط'));
    await tester.pump();
    expect(log, ['sharing:true', 'answer:true']);
    access.sending!.complete();
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('a refused choice says why in the settings', (tester) async {
    await open(
      tester,
      const ProfileSharing(answered: true, shared: false, refusal: 'غير مسموح'),
      tab: 3,
    );
    expect(find.textContaining('غير مسموح'), findsOneWidget);
  });

  testWidgets('the request shows who is asking', (tester) async {
    await open(tester, _unanswered, requested: true);
    expect(find.text('بقالة الأمانة'), findsOneWidget);
    expect(find.text('مواد غذائية • صنعاء'), findsOneWidget);
    expect(find.textContaining('الربط لا يعني الإقرار'), findsOneWidget);
    expect(
      find.text('يسري هذا الاختيار على كل متاجرك المربوطة'),
      findsOneWidget,
    );
  });

  testWidgets('accepting a request saves the ticked choice, then the answer', (
    tester,
  ) async {
    await open(tester, _unanswered, requested: true, linked: false);
    expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
    await tester.tap(find.text('قبول الربط'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 5)); // the notice goes
    expect(log, ['sharing:true', 'answer:true']);
  });

  testWidgets('unticking before accepting saves a no', (tester) async {
    await open(tester, _unanswered, requested: true, linked: false);
    await tester.tap(find.text(_box));
    await tester.pumpAndSettle();
    await tester.tap(find.text('قبول الربط'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 5)); // the notice goes
    expect(log, ['sharing:false', 'answer:true']);
  });

  testWidgets('a customer who said no before finds the box unticked', (
    tester,
  ) async {
    await open(tester, _no, requested: true);
    expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isFalse);
    await tester.tap(find.text('قبول الربط'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 5)); // the notice goes
    // Sent again: another phone may have changed it since it was read.
    expect(log, ['sharing:false', 'answer:true']);
  });

  testWidgets('rejecting a request changes no permission', (tester) async {
    await open(tester, _unanswered, requested: true);
    await tester.tap(find.text('رفض'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 5)); // the notice goes
    expect(log, ['answer:false']);
  });

  testWidgets('before the first read no box is guessed and nothing is saved', (
    tester,
  ) async {
    await open(tester, null, requested: true);
    expect(find.byType(Checkbox), findsNothing);
    await tester.tap(find.text('قبول الربط'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 5)); // the notice goes
    expect(log, ['answer:true']);
  });

  testWidgets('a yes given before stays ticked', (tester) async {
    await open(tester, _yes, requested: true);
    expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
  });

  testWidgets('large text on a narrow phone does not overflow', (tester) async {
    tester.view
      ..physicalSize = const Size(320, 2400)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          profileSharingAccessProvider.overrideWithValue(_Access(_unanswered)),
          authControllerProvider.overrideWith((_) => _Auth()),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(2)),
            child: Directionality(
              textDirection: TextDirection.rtl,
              child: child!,
            ),
          ),
          home: Scaffold(
            body: ListView(
              children: [
                LinkRequestCard(
                  request: _request,
                  busy: false,
                  onAnswer: (_) {},
                ),
                const ProfileSharingCard(),
                const ProfileSharingOption(),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(_setting), findsOneWidget);
    expect(find.text(_question), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('a request saved by an older version, without logo or type, opens', () {
    final old = CustomerLinkRequestModel.fromMap({
      'id': 'r1',
      'status': 'pending',
      'business_name': 'بقالة',
    });
    expect((old.businessType, old.businessLogoPath), (null, null));
    final kept = CustomerLinkRequestModel.fromMap(
      const CustomerLinkRequestModel(
        id: 'r1',
        status: 'pending',
        businessName: 'بقالة',
        businessType: 'تموينات',
        businessLogoPath: 'b1/logo.png',
        localDisplayName: '',
      ).toMap(),
    );
    expect(
      (kept.businessType, kept.businessLogoPath),
      ('تموينات', 'b1/logo.png'),
    );
  });
}
