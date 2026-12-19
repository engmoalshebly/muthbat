import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/shared/widgets/thread_components.dart';

void main() {
  Future<BuildContext> pumpHost(WidgetTester tester) async {
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (c) {
            context = c;
            return const Scaffold();
          },
        ),
      ),
    );
    return context;
  }

  testWidgets('confirming returns the text and closes without errors', (
    tester,
  ) async {
    final context = await pumpHost(tester);
    final result = showThreadTextDialog(
      context,
      title: 'قبول الطلب',
      label: 'رسالة للطرف الآخر',
      confirmLabel: 'قبول',
      initialText: 'تم قبول طلبك',
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '  جاهز للاستلام  ');
    await tester.tap(find.text('قبول'));
    // Runs the whole closing animation; the field must still have a live
    // controller while it fades out.
    await tester.pumpAndSettle();
    expect(await result, 'جاهز للاستلام');
    expect(tester.takeException(), isNull);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('too-short text is refused and cancelling returns null', (
    tester,
  ) async {
    final context = await pumpHost(tester);
    final result = showThreadTextDialog(
      context,
      title: 'تعديل الاعتراض',
      label: 'ماذا تريد أن تقول للتاجر؟',
      confirmLabel: 'إرسال',
      initialText: 'خطاؤ',
      minLength: 5,
      tooShortMessage: '5 أحرف على الأقل',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('إرسال'));
    await tester.pump();
    expect(find.text('5 أحرف على الأقل'), findsOneWidget);
    await tester.tap(find.text('تراجع'));
    await tester.pumpAndSettle();
    expect(await result, isNull);
    expect(tester.takeException(), isNull);
  });
}
