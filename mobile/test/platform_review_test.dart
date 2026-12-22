import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:muthbat/core/services/cloud_error_text.dart';
import 'package:muthbat/features/auth/presentation/controllers/auth_controller.dart';
import 'package:muthbat/features/platform_review/platform_review_repository.dart';
import 'package:muthbat/features/platform_review/platform_review_widgets.dart';
import 'package:muthbat/features/sync/presentation/rejected_operations_screen.dart';
import 'package:supabase_flutter/supabase_flutter.dart' hide AuthState;

class _Repository implements PlatformReviewRepository {
  _Repository({this.state, this.failure, this.reports = const []});
  DisputeEscalation? state;
  final Object? failure;
  final List<AbuseReport> reports;
  final sent = <String>[];

  @override
  Future<DisputeEscalation> escalation(String disputeId) async =>
      state ?? (throw Exception('offline'));
  @override
  Future<void> escalate(String disputeId, String message) async {
    if (failure != null) throw failure!;
    sent.add('$disputeId: $message');
    state = DisputeEscalation(
      status: 'open',
      openedBy: 'customer',
      openedAt: DateTime(2026, 12, 22),
    );
  }

  @override
  Future<void> report({
    required String businessCustomerId,
    required String workspace,
    required String reason,
    required String message,
  }) async {
    if (failure != null) throw failure!;
    sent.add('$businessCustomerId $workspace $reason $message');
  }

  @override
  Future<List<AbuseReport>> myReports() async => reports;
  @override
  Future<String?> suspensionMessage(String businessId) async => null;
}

Widget _app(Widget child) => MaterialApp(
  home: Directionality(
    textDirection: TextDirection.rtl,
    child: Scaffold(body: SingleChildScrollView(child: child)),
  ),
);

Widget _section(_Repository repository, {String workspace = 'customer'}) =>
    _app(
      DisputeEscalationSection(
        disputeId: 'd1',
        workspace: workspace,
        repository: repository,
      ),
    );

const _raise = 'رفع إلى إدارة المنصة';

void main() {
  setUpAll(() => initializeDateFormatting('ar'));

  testWidgets('a dispute can be raised once its time has come', (tester) async {
    final repository = _Repository(
      state: DisputeEscalation(status: 'none', availableFrom: DateTime(2026)),
    );
    await tester.pumpWidget(_section(repository));
    await tester.pumpAndSettle();
    await tester.tap(find.text(_raise));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText), 'معي إيصال بالسداد');
    await tester.pumpAndSettle();
    await tester.tap(find.text('رفع الاعتراض'));
    await tester.pumpAndSettle();
    expect(repository.sent, ['d1: معي إيصال بالسداد']);
    expect(find.text('قيد المراجعة لدى إدارة المنصة'), findsOneWidget);
    expect(find.textContaining('رفعته أنت'), findsOneWidget);
    expect(find.text(_raise), findsNothing);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('nothing shows too early, when impossible or offline', (
    tester,
  ) async {
    for (final state in [
      DisputeEscalation(
        status: 'none',
        availableFrom: DateTime.now().add(const Duration(days: 2)),
      ),
      const DisputeEscalation(status: 'none'),
      null,
    ]) {
      await tester.pumpWidget(_section(_Repository(state: state)));
      await tester.pumpAndSettle();
      expect(find.text(_raise), findsNothing);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('both sides read the result', (tester) async {
    await tester.pumpWidget(
      _section(
        _Repository(
          state: const DisputeEscalation(
            status: 'closed',
            openedBy: 'customer',
            outcome: 'سُجّل القيد مرة واحدة.',
          ),
        ),
        workspace: 'merchant',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('نتيجة مراجعة إدارة المنصة'), findsOneWidget);
    expect(find.text('سُجّل القيد مرة واحدة.'), findsOneWidget);
    expect(find.textContaining('ليست حكمًا قانونيًا'), findsOneWidget);
  });

  testWidgets('a review closed without a result promises nothing', (
    tester,
  ) async {
    await tester.pumpWidget(
      _section(_Repository(state: const DisputeEscalation(status: 'closed'))),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('دون نتيجة مكتوبة'), findsOneWidget);
    expect(find.textContaining('ستصلك'), findsNothing);
  });

  Future<void> openReport(
    WidgetTester tester,
    _Repository repository,
    String workspace,
  ) async {
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 2.6;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showAbuseReportSheet(
              context,
              businessCustomerId: 'l1',
              workspace: workspace,
              name: 'بقالة الأمانة',
              repository: repository,
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  testWidgets('a customer reports a store', (tester) async {
    final repository = _Repository();
    await openReport(tester, repository, 'customer');
    expect(find.text('دين وهمي'), findsOneWidget);
    await tester.tap(find.text('إرسال البلاغ'));
    await tester.pumpAndSettle();
    expect(find.textContaining('5 أحرف على الأقل'), findsOneWidget);
    expect(repository.sent, isEmpty);
    await tester.enterText(find.byType(TextField), 'سجل دينًا لم آخذه');
    await tester.tap(find.text('إرسال البلاغ'));
    await tester.pumpAndSettle();
    expect(repository.sent, ['l1 customer fake_debt سجل دينًا لم آخذه']);
    expect(find.text('إرسال البلاغ'), findsNothing);
    await tester.pump(const Duration(seconds: 10));
  });

  testWidgets('a store cannot report a fake debt; a refusal keeps the text', (
    tester,
  ) async {
    await openReport(
      tester,
      _Repository(
        failure: const PostgrestException(message: 'already_reported'),
      ),
      'merchant',
    );
    expect(find.text('دين وهمي'), findsNothing);
    await tester.enterText(find.byType(TextField), 'رسائل مسيئة');
    await tester.tap(find.text('إرسال البلاغ'));
    await tester.pumpAndSettle();
    expect(find.textContaining('لديك بلاغ مفتوح'), findsOneWidget);
    expect(find.text('رسائل مسيئة'), findsOneWidget);
  });

  testWidgets('my reports show the answer', (tester) async {
    await tester.pumpWidget(
      _app(
        MyReportsSection(
          repository: _Repository(
            reports: [
              AbuseReport(
                id: 'r',
                reason: 'harassment',
                message: 'رسائل مسيئة',
                about: 'بقالة الأمانة',
                createdAt: DateTime(2026, 12, 22),
                outcome: 'راجعنا البلاغ.',
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('بلاغ عن بقالة الأمانة'), findsOneWidget);
    expect(find.text('راجعنا البلاغ.'), findsOneWidget);
  });

  test('a suspension is explained in Arabic everywhere', () {
    expect(rejectionReason('store_suspended'), contains('بعد رفع الإيقاف'));
    expect(
      cloudErrorText(const PostgrestException(message: 'store_suspended')),
      contains('المتجر موقوف'),
    );
    expect(
      AuthController.classifyAuthError(
        const AuthApiException(
          'User is banned',
          statusCode: '400',
          code: 'user_banned',
        ),
        fallback: 'x',
      ).message,
      contains('هذا الحساب موقوف'),
    );
  });
}
