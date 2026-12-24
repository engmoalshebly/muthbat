import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/features/local_ledger/local_directory.dart';
import 'package:muthbat/features/local_ledger/local_ledger_store.dart';

void main() {
  Map<String, dynamic> entry(
    String id,
    String type,
    String description, {
    String? reverses,
    String day = '01',
  }) => {
    'id': id,
    'customer_id': 'c1',
    'type': type,
    'minor': 10000,
    'direction': type == 'debt' ? 'debit' : 'credit',
    'description': description,
    'occurred_at': '2026-12-${day}T10:00:00Z',
    'reverses': ?reverses,
  };

  Future<List<JsonMap>> open(
    WidgetTester tester, {
    String state = 'local',
  }) async {
    tester.view.physicalSize = const Size(400, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final asked = <JsonMap>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LocalDirectory(
            document: {
              'currency': 'YER',
              'transfer_state': state,
              'customers': [
                {'id': 'c1', 'name': 'Customer'},
              ],
              'entries': [
                entry('wrong', 'debt', 'wrong debt'),
                entry('undone', 'debt', 'undone debt', day: '02'),
                entry(
                  'back',
                  'reversal',
                  'typed twice',
                  reverses: 'undone',
                  day: '03',
                ),
              ],
            },
            customerId: 'c1',
            onOpen: (_) {},
            onReverse: asked.add,
            onPdf: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return asked;
  }

  /// Opens the entry of that day; its details prove the row is open.
  Future<void> expand(WidgetTester tester, String day, String note) async {
    await tester.tap(find.text('2026-12-$day'));
    await tester.pumpAndSettle();
    expect(find.text(note), findsOneWidget);
  }

  testWidgets('only an entry still in effect can be reversed', (tester) async {
    await open(tester);
    expect(find.text('عكس العملية'), findsNothing);

    await expand(tester, '03', 'typed twice'); // The reversal itself.
    expect(find.text('عكس العملية'), findsNothing);

    await expand(tester, '02', 'undone debt'); // Already reversed.
    expect(find.text('عكس العملية'), findsNothing);
  });

  testWidgets('the button hands over the entry it belongs to', (tester) async {
    final asked = await open(tester);
    await expand(tester, '01', 'wrong debt');
    await tester.tap(find.text('عكس العملية'));
    expect(asked.single['id'], 'wrong');
  });

  testWidgets('a notebook being moved is read only', (tester) async {
    await open(tester, state: 'transferring');
    await expand(tester, '01', 'wrong debt');
    expect(find.text('عكس العملية'), findsNothing);
  });
}
