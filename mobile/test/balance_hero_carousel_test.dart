import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/app/theme/app_theme.dart';
import 'package:muthbat/shared/widgets/home_components.dart';

void main() {
  BalanceHeroPage page(String code, double amount) => BalanceHeroPage(
    currencyCode: code,
    label: 'إجمالي المستحق لك',
    amount: amount,
    stats: const [],
  );

  Widget host(List<BalanceHeroPage> pages) => MaterialApp(
    theme: AppTheme.lightTheme,
    home: Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        body: BalanceHeroCarousel(
          title: 'المتجر',
          icon: Icons.storefront,
          pages: pages,
        ),
      ),
    ),
  );

  testWidgets('switching to a store with more currencies starts at the first '
      'card and peeks the next one', (tester) async {
    await tester.pumpWidget(host([page('USD', 5)]));
    await tester.pumpWidget(
      host([page('YER', 100), page('SAR', 0), page('USD', 0)]),
    );
    await tester.pumpAndSettle();

    final view = tester.widget<PageView>(find.byType(PageView));
    expect(view.controller!.viewportFraction, .9);
    expect(view.controller!.page, 0);
    expect(find.text('ريال يمني'), findsOneWidget);
    // The next card peeks in from the side.
    expect(find.text('ريال سعودي'), findsOneWidget);
  });
}
