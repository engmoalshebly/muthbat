import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/app/theme/app_theme.dart';
import 'package:muthbat/shared/widgets/custom_button.dart';
import 'package:muthbat/features/customer/data/models/customer_summary_model.dart';
import 'package:muthbat/features/customer/presentation/screens/customer_balance_overview.dart';

void main() {
  testWidgets('narrow RTL totals and pending action at double text size', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.lightTheme,
        home: Scaffold(
          body: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 800),
              textScaler: TextScaler.linear(2),
            ),
            child: Directionality(
              textDirection: TextDirection.rtl,
              child: ListView(
                children: [
                  CustomButton(
                    text: 'حفظ العملية المالية',
                    isLoading: true,
                    onPressed: () => taps++,
                  ),
                  CustomerBalanceOverview(
                    summaries: [
                      CustomerBusinessSummary(
                        businessCustomerId: 'c',
                        businessId: 'b',
                        businessName: 'متجر',
                        currencyCode: 'SAR',
                        currentBalance: 12345678.90,
                        entryCount: 1,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.text('\u206612,345,678.9\u2069 ر.س'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('لك')).dy,
      greaterThan(tester.getTopLeft(find.text('عليك')).dy),
    );
    await tester.tap(find.text('حفظ العملية المالية'));
    expect(taps, 0);
    expect(tester.takeException(), isNull);
  });
}
