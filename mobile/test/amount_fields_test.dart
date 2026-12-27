import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/app/theme/app_theme.dart';
import 'package:muthbat/features/merchant/data/merchant_repository.dart';
import 'package:muthbat/features/merchant/data/models/business_customer_model.dart';
import 'package:muthbat/features/merchant/presentation/controllers/merchant_controller.dart';
import 'package:muthbat/features/merchant/presentation/screens/add_customer_screen.dart';
import 'package:muthbat/features/merchant/presentation/widgets/create_ledger_entry_sheet.dart';
import 'package:muthbat/features/subscription/data/subscription_repository.dart';
import 'package:muthbat/features/subscription/presentation/payment_sheets.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _customer = BusinessCustomerModel(
  id: 'c1',
  businessId: 'b1',
  localDisplayName: 'أحمد',
);

class _Merchant extends MerchantController {
  _Merchant() : super(MerchantRepository(), requestSync: () {}) {
    state = const MerchantDashboardState(
      businessId: 'b1',
      currencyCode: 'SAR',
      supportedCurrencies: ['SAR'],
    );
  }

  /// The limit of each customer added, null for none.
  final limits = <double?>[];

  @override
  Future<void> loadDashboard({String? userId, bool silent = false}) async {}

  @override
  Future<BusinessCustomerModel?> addCustomer({
    required String name,
    String? phone,
    String? note,
    double? creditLimit,
    int? dueDays,
  }) async {
    limits.add(creditLimit);
    return _customer;
  }
}

class _Payments extends SubscriptionRepository {
  _Payments()
    : super(
        client: SupabaseClient(
          'http://localhost',
          'test',
          authOptions: const AuthClientOptions(autoRefreshToken: false),
        ),
      );

  final amounts = <double>[];

  @override
  Future<String> submitPayment({
    required String planCode,
    required String billingPeriod,
    required String methodCode,
    required double amount,
    required String currencyCode,
    required String transferReference,
    required String clientRequestId,
    String? note,
  }) async {
    amounts.add(amount);
    return 'payment-1';
  }
}

void main() {
  late _Merchant merchant;
  setUp(() => merchant = _Merchant());

  Future<void> show(WidgetTester tester, Widget home) async {
    await tester.binding.setSurfaceSize(const Size(420, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [merchantControllerProvider.overrideWith((_) => merchant)],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => Material(child: home),
                    ),
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  group('the credit limit of a new customer', () {
    final limit = find.widgetWithText(
      TextFormField,
      'الحد الائتماني (اختياري)',
    );

    Future<void> submit(WidgetTester tester, String text) async {
      await show(tester, const AddCustomerScreen());
      await tester.enterText(find.byType(TextFormField).first, 'أحمد علي');
      await tester.enterText(
        find.widgetWithText(TextFormField, 'رقم الهاتف *'),
        '+967770000001',
      );
      await tester.enterText(limit, text);
      await tester.pump();
      await tester.tap(find.text('حفظ العميل وفتح الحساب'));
      await tester.pumpAndSettle();
    }

    for (final (text, value) in [
      ('٥٠٠٠', 5000.0),
      ('٧٬٥٠٠٫٥', 7500.5),
      ('5,000', 5000.0),
      ('12,5', 12.5),
      ('5000', 5000.0),
      ('', null),
    ]) {
      testWidgets('takes "$text"', (tester) async {
        await submit(tester, text);
        expect(merchant.limits, [value]);
      });
    }

    testWidgets('refuses what could mean two amounts', (tester) async {
      await submit(tester, '1250,500');
      expect(find.text('أدخل مبلغًا صحيحًا غير سالب'), findsOneWidget);
      expect(merchant.limits, isEmpty);
    });
  });

  testWidgets('an item price typed with a comma keeps its fraction', (
    tester,
  ) async {
    await show(tester, const CreateLedgerEntrySheet(customer: _customer));
    await tester.tap(find.text('إضافة صنف'));
    await tester.pumpAndSettle();
    final fields = find.byType(TextField);
    final count = fields.evaluate().length;
    await tester.enterText(fields.at(count - 3), 'سكر');
    await tester.enterText(fields.at(count - 2), '2');
    await tester.enterText(fields.at(count - 1), '12,5');
    await tester.pump();
    expect(find.text('25'), findsOneWidget);
    expect(find.text('250'), findsNothing);
  });

  testWidgets('a transferred amount takes Arabic digits and a comma', (
    tester,
  ) async {
    final payments = _Payments();
    await show(
      tester,
      PayByWalletSheet(
        repository: payments,
        plans: [
          PlanOption.fromMap(const {
            'code': 'pro',
            'name_ar': 'محترف',
            'limits': <String, dynamic>{},
            'prices': {
              'USD': {'month': 3},
            },
          }),
        ],
        methods: const [
          PaymentMethod(
            code: 'wallet',
            nameAr: 'محفظة',
            accountName: 'مُثبَت',
            accountNumber: '1',
          ),
        ],
      ),
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'المبلغ المحوّل'),
      '١٢،٥',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'رقم العملية'),
      'REF-1',
    );
    await tester.tap(find.text('أرسل للتحقق'));
    await tester.pumpAndSettle();
    expect(payments.amounts, [12.5]);
  });
}
