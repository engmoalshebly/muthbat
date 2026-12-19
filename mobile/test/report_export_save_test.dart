import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/core/services/file_export_service.dart';
import 'package:muthbat/features/merchant/data/report_export.dart';
import 'package:muthbat/features/merchant/presentation/widgets/report_export_sheet.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('muthbat/file_save');

  ReportExportData data() => ReportExportData(
    businessName: 'السلام ماركت',
    currency: 'YER',
    days: 30,
    now: DateTime(2026, 12, 19, 12),
    ledgerEntries: const [],
    balances: const [('c1', 150.0)],
    customerNames: const {'c1': 'أحمد'},
  );

  Future<void> openSheet(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => ReportExportSheet.show(context, data()),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Excel (CSV)'));
    await tester.pump();
  }

  setUp(() => FileExportService.debugUseSaveChannel = true);
  tearDown(() {
    FileExportService.debugUseSaveChannel = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  testWidgets('saving closes the sheet and shows the saved file name', (
    tester,
  ) async {
    MethodCall? call;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (c) async {
          call = c;
          return 'saved-report.csv';
        });
    await openSheet(tester);

    await tester.tap(find.text('حفظ في الجهاز'));
    await tester.pumpAndSettle();

    expect(call?.method, 'saveDocument');
    expect((call!.arguments as Map)['mimeType'], 'text/csv');
    expect(find.byType(ReportExportSheet), findsNothing);
    expect(find.text('تم حفظ التقرير: saved-report.csv'), findsOneWidget);

    await tester.pump(const Duration(seconds: 5));
    expect(find.textContaining('تم حفظ التقرير'), findsNothing);
  });

  testWidgets('backing out of the save screen keeps the sheet open', (
    tester,
  ) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => null);
    await openSheet(tester);

    await tester.tap(find.text('حفظ في الجهاز'));
    await tester.pumpAndSettle();

    expect(find.byType(ReportExportSheet), findsOneWidget);
    expect(find.textContaining('تم حفظ التقرير'), findsNothing);
  });

  testWidgets('a failed write shows an error and keeps the sheet open', (
    tester,
  ) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          channel,
          (_) async => throw PlatformException(code: 'write_failed'),
        );
    await openSheet(tester);

    await tester.tap(find.text('حفظ في الجهاز'));
    await tester.pumpAndSettle();

    expect(find.byType(ReportExportSheet), findsOneWidget);
    expect(find.text('تعذر إنشاء التقرير. حاول مرة أخرى.'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
  });
}
