import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/app/theme/app_theme.dart';
import 'package:muthbat/features/merchant/data/merchant_api_exception.dart';
import 'package:muthbat/features/merchant/data/merchant_repository.dart';
import 'package:muthbat/features/merchant/data/models/business_customer_model.dart';
import 'package:muthbat/features/merchant/data/models/ledger_entry_item_model.dart';
import 'package:muthbat/features/merchant/data/models/ledger_entry_model.dart';
import 'package:muthbat/features/merchant/presentation/controllers/merchant_controller.dart';
import 'package:muthbat/features/merchant/presentation/widgets/create_ledger_entry_sheet.dart';

const _reason =
    'هذا الدين يتجاوز الحد الائتماني للعميل (5000.00 YER). '
    'المتاح الآن 500.00 YER. ارفع الحد من ملف العميل أو سجّل مبلغًا أقل.';

class _RefusingRepository extends MerchantRepository {
  int attempts = 0;

  @override
  Future<LedgerEntryModel> createLedgerEntry({
    required String businessId,
    required String businessCustomerId,
    required String entryType,
    required double amount,
    required String description,
    required String currencyCode,
    String category = 'goods',
    String paymentMethod = 'cash',
    String? referenceNumber,
    String? bankOrAgentName,
    String? attachmentPath,
    String? dueDate,
    String? externalReference,
    List<LedgerEntryItemModel>? items,
    String? clientRequestId,
  }) async {
    attempts++;
    throw const MerchantApiException(
      code: 'credit_limit_exceeded',
      message: _reason,
    );
  }
}

class _Merchant extends MerchantController {
  _Merchant(super.repository) : super(requestSync: () {}) {
    state = const MerchantDashboardState(
      businessId: 'b1',
      currencyCode: 'YER',
      supportedCurrencies: ['YER'],
    );
  }
  @override
  Future<void> loadDashboard({String? userId, bool silent = false}) async {}
}

void main() {
  testWidgets('a refused debt says why, above the save button', (tester) async {
    // A small phone with the keyboard open.
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    tester.view.viewInsets = const FakeViewPadding(bottom: 260);
    addTearDown(tester.view.reset);
    final repository = _RefusingRepository();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          merchantControllerProvider.overrideWith(
            (ref) => _Merchant(repository),
          ),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: const Directionality(
            textDirection: TextDirection.rtl,
            child: CreateLedgerEntrySheet(
              customer: BusinessCustomerModel(
                id: '1',
                businessId: 'b1',
                localDisplayName: 'Test customer',
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final amount = find.byType(TextFormField).first;
    await tester.enterText(amount, '6000');
    await tester.tap(find.text('حفظ الدين'));
    await tester.pumpAndSettle();
    // The description is required: its error is brought into view.
    expect(repository.attempts, 0);
    expect(
      find.text('اكتب بيانًا من حرفين على الأقل').hitTestable(),
      findsOneWidget,
    );

    final description = find.ancestor(
      of: find.text('اكتب بيانًا من حرفين على الأقل'),
      matching: find.byType(TextFormField),
    );
    await tester.enterText(description, 'Goods');
    await tester.tap(find.text('حفظ الدين'));
    await tester.pumpAndSettle();

    expect(repository.attempts, 1);
    expect(find.text(_reason).hitTestable(), findsOneWidget);
    expect(find.byType(CreateLedgerEntrySheet), findsOneWidget);
    expect(find.text('6000'), findsOneWidget, reason: 'the entry is kept');
    expect(tester.takeException(), isNull);

    // Moving the cursor keeps the reason; a new amount clears it.
    final controller = tester.widget<TextFormField>(amount).controller!;
    controller.selection = const TextSelection.collapsed(offset: 1);
    await tester.pump();
    expect(find.text(_reason), findsOneWidget);
    await tester.enterText(amount, '7000');
    await tester.pump();
    expect(find.text(_reason), findsNothing);

    // A second refusal shows it again.
    await tester.tap(find.text('حفظ الدين'));
    await tester.pumpAndSettle();
    expect(repository.attempts, 2);
    expect(find.text(_reason).hitTestable(), findsOneWidget);
  });
}
