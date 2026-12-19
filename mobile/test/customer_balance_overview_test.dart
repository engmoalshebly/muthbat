import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/features/customer/data/models/customer_summary_model.dart';
import 'package:muthbat/features/customer/presentation/screens/customer_balance_overview.dart';

void main() {
  testWidgets('personal overview separates credit and debt across currencies', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CustomerBalanceOverview(
            summaries: [
              for (final row in [
                ('a', 'YER', 100.0),
                ('b', 'YER', -20.0),
                ('a', 'SAR', 5.0),
              ])
                CustomerBusinessSummary(
                  businessCustomerId: row.$1,
                  businessId: row.$1,
                  businessName: row.$1,
                  currencyCode: row.$2,
                  currentBalance: row.$3,
                  entryCount: 1,
                ),
            ],
          ),
        ),
      ),
    );
    expect(find.text('\u2066100\u2069 ر.ي'), findsOneWidget);
    expect(find.text('\u206620\u2069 ر.ي'), findsOneWidget);
    expect(find.text('\u20665\u2069 ر.س'), findsOneWidget);
    // One card per currency: YER owes 100 across 2 shops, and the shop
    // that owes the customer 20 is shown separately.
    expect(find.text('ريال يمني'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('\u206680\u2069 ر.ي'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
