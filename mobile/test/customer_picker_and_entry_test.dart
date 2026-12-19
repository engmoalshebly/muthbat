import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/app/theme/app_theme.dart';
import 'package:muthbat/features/merchant/data/merchant_repository.dart';
import 'package:muthbat/features/merchant/data/models/business_customer_model.dart';
import 'package:muthbat/features/merchant/presentation/controllers/merchant_controller.dart';
import 'package:muthbat/features/merchant/presentation/screens/customer_picker_screen.dart';
import 'package:muthbat/features/merchant/presentation/widgets/create_ledger_entry_sheet.dart';

class _Merchant extends MerchantController {
  _Merchant() : super(MerchantRepository(), requestSync: () {}) {
    state = const MerchantDashboardState(
      businessId: 'b1',
      currencyCode: 'YER',
      supportedCurrencies: ['YER'],
    );
  }
  @override
  Future<void> loadDashboard({String? userId, bool silent = false}) async {}
}

BusinessCustomerModel _customer(String id, String name, double balance) =>
    BusinessCustomerModel(
      id: id,
      businessId: 'b1',
      localDisplayName: name,
      phone: '+96777000000$id',
      currentBalance: balance,
      currencyBalances: {'YER': balance},
    );

Widget _app(Widget home) => ProviderScope(
  overrides: [merchantControllerProvider.overrideWith((ref) => _Merchant())],
  child: MaterialApp(
    theme: AppTheme.lightTheme,
    home: Directionality(textDirection: TextDirection.rtl, child: home),
  ),
);

void main() {
  testWidgets('picker shows balances, searches and returns the tapped '
      'customer', (tester) async {
    final all = [
      _customer('1', 'أحمد علي', 15000),
      _customer('2', 'سعيد', -2000),
    ];
    final queries = <String>[];
    BusinessCustomerModel? picked;
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              picked = await Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => CustomerPickerScreen(
                    businessId: 'b1',
                    isDebt: true,
                    loader: (q, limit, offset) async {
                      queries.add(q);
                      return all
                          .where((c) => c.localDisplayName.contains(q))
                          .toList();
                    },
                  ),
                ),
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('أحمد علي'), findsOneWidget);
    expect(find.text('عليه'), findsOneWidget);
    expect(find.text('له'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'سعيد');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(queries.last, 'سعيد');
    expect(find.text('أحمد علي'), findsNothing);

    await tester.tap(find.text('سعيد').last);
    await tester.pumpAndSettle();
    expect(picked?.id, '2');
  });

  testWidgets('items fill the amount on one compact row each', (tester) async {
    await tester.binding.setSurfaceSize(const Size(400, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _app(CreateLedgerEntrySheet(customer: _customer('1', 'أحمد', 0))),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('إضافة صنف'));
    await tester.pumpAndSettle();
    final fields = find.byType(TextField);
    final count = fields.evaluate().length;
    final name = fields.at(count - 3);
    final qty = fields.at(count - 2);
    final price = fields.at(count - 1);
    // Name, quantity and price sit on the same line.
    expect(tester.getCenter(qty).dy, tester.getCenter(name).dy);
    expect(tester.getCenter(price).dy, tester.getCenter(name).dy);

    await tester.enterText(name, 'سكر');
    await tester.enterText(qty, '2');
    await tester.enterText(price, '1500');
    await tester.pump();
    expect(find.text('3000'), findsOneWidget);
    expect(find.textContaining('المجموع'), findsOneWidget);

    // "Next" on the last price starts another item.
    await tester.testTextInput.receiveAction(TextInputAction.next);
    await tester.pumpAndSettle();
    expect(find.byType(TextField).evaluate().length, count + 3);
  });
}
