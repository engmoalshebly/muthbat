import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/features/merchant/data/merchant_repository.dart';
import 'package:muthbat/features/merchant/data/models/business_customer_model.dart';
import 'package:muthbat/features/merchant/presentation/controllers/merchant_controller.dart';
import 'package:muthbat/features/merchant/presentation/screens/archived_customers_screen.dart';
import 'package:muthbat/features/merchant/presentation/widgets/archive_customer_dialog.dart';

class _Repository extends MerchantRepository {
  _Repository() : super(requestSync: () {});

  @override
  Future<List<BusinessCustomerModel>> getCustomers(
    String businessId, {
    bool archived = false,
    String? searchQuery,
    int? limit,
    int offset = 0,
  }) async {
    expect(businessId, 'shop');
    expect(archived, isTrue);
    return [
      _customer({'YER': 5000, 'USD': -20}),
    ];
  }
}

class _Controller extends MerchantController {
  _Controller(super.repository, super.state) : super.forTesting();
  final restored = <String>[];

  @override
  Future<bool> restoreCustomer(String customerId) async {
    restored.add(customerId);
    return true;
  }
}

BusinessCustomerModel _customer(Map<String, double> balances) =>
    BusinessCustomerModel(
      id: 'c1',
      businessId: 'shop',
      localDisplayName: 'سالم',
      currencyBalances: balances,
      isArchived: true,
    );

void main() {
  Future<bool?> ask(
    WidgetTester tester,
    Map<String, double> balances,
    String answer,
  ) async {
    bool? accepted;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => accepted = await confirmArchiveCustomer(
              context,
              _customer(balances),
              baseCurrency: 'YER',
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    if (balances.values.any((b) => b != 0)) {
      expect(find.text('رصيد هذا العميل غير مسدد'), findsOneWidget);
      expect(find.textContaining('عليه: '), findsOneWidget);
      expect(find.textContaining('له: \u2066'), findsOneWidget);
      expect(find.textContaining('5,000'), findsOneWidget);
    } else {
      expect(find.text('أرشفة العميل؟'), findsOneWidget);
    }
    await tester.tap(find.text(answer));
    await tester.pumpAndSettle();
    return accepted;
  }

  testWidgets('archiving names every open balance first', (tester) async {
    const open = {'YER': 5000.0, 'USD': -20.0, 'SAR': 0.0};
    expect(await ask(tester, open, 'إلغاء'), isFalse);
    expect(await ask(tester, open, 'أرشفة مع الرصيد'), isTrue);
    expect(await ask(tester, {'YER': 0}, 'أرشفة'), isTrue);
  });

  for (final isOwner in [true, false]) {
    testWidgets('archived list, owner: $isOwner', (tester) async {
      final repository = _Repository();
      final controller = _Controller(
        repository,
        MerchantDashboardState(businessId: 'shop', isBusinessOwner: isOwner),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            merchantRepositoryProvider.overrideWithValue(repository),
            merchantControllerProvider.overrideWith((ref) => controller),
          ],
          child: const MaterialApp(home: ArchivedCustomersScreen()),
        ),
      );
      await tester.pump();
      expect(find.text('سالم'), findsOneWidget);
      expect(find.textContaining('5,000'), findsOneWidget);
      if (!isOwner) {
        expect(find.text('استعادة'), findsNothing);
        return;
      }
      await tester.tap(find.text('استعادة'));
      await tester.pump();
      expect(controller.restored, ['c1']);
      expect(find.text('عاد «سالم» إلى قائمة العملاء'), findsOneWidget);
      // Let the notice close.
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    });
  }
}
