import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/features/auth/presentation/widgets/auth_role_tabs.dart';

void main() {
  Future<List<bool>> pumpTabs(WidgetTester tester, bool customer) async {
    final changes = <bool>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            body: Center(
              child: SizedBox(
                width: 360,
                child: AuthRoleTabs(
                  customerSelected: customer,
                  onChanged: changes.add,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return changes;
  }

  testWidgets('a tap anywhere on the other half switches', (tester) async {
    final changes = await pumpTabs(tester, true);
    final box = tester.getRect(find.byType(AuthRoleTabs));
    // Merchant is the left half in Arabic; tap its far edge, off the label.
    await tester.tapAt(Offset(box.left + 12, box.center.dy));
    expect(changes, [false]);
  });

  testWidgets('tapping the selected side does nothing', (tester) async {
    final changes = await pumpTabs(tester, true);
    await tester.tap(find.text('حساب زبون'));
    expect(changes, isEmpty);
  });

  testWidgets('a swipe towards a side selects it', (tester) async {
    final changes = await pumpTabs(tester, true);
    await tester.fling(find.byType(AuthRoleTabs), const Offset(-200, 0), 800);
    expect(changes, [false]);
  });
}
