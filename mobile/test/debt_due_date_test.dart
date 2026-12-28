import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:muthbat/app/theme/app_theme.dart';
import 'package:muthbat/features/merchant/data/merchant_api_exception.dart';
import 'package:muthbat/features/merchant/data/merchant_repository.dart';
import 'package:muthbat/features/merchant/data/models/business_customer_model.dart';
import 'package:muthbat/features/merchant/data/models/ledger_entry_item_model.dart';
import 'package:muthbat/features/merchant/data/models/ledger_entry_model.dart';
import 'package:muthbat/features/merchant/presentation/controllers/merchant_controller.dart';
import 'package:muthbat/features/merchant/presentation/widgets/create_ledger_entry_sheet.dart';

/// Records what the form sends, and refuses it so that the form stays open.
class _RecordingRepository extends MerchantRepository {
  final sent = <(String, String?)>[];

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
    sent.add((entryType, dueDate));
    throw const MerchantApiException(code: 'refused', message: 'refused');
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

const _empty = 'تاريخ الاستحقاق (اختياري)';

Future<_RecordingRepository> _open(WidgetTester tester) async {
  tester.view.physicalSize = const Size(360, 760);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final repository = _RecordingRepository();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        merchantControllerProvider.overrideWith((ref) => _Merchant(repository)),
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
  return repository;
}

Future<void> _tapInView(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
}

Future<void> _save(WidgetTester tester, String button) async {
  await tester.tap(find.text(button));
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() => initializeDateFormatting('ar'));

  testWidgets('the due date is in sight, optional and reaches the entry', (
    tester,
  ) async {
    final repository = await _open(tester);
    // Below the main fields, without opening the extra details.
    expect(find.text(_empty).hitTestable(), findsOneWidget);
    double top(String text) => tester.getTopLeft(find.text(text)).dy;
    expect(top(_empty), greaterThan(top('الأصناف')));
    expect(top(_empty), lessThan(top('تفاصيل إضافية')));

    await tester.enterText(find.byType(TextFormField).at(0), '100');
    await tester.enterText(find.byType(TextFormField).at(1), 'Goods');
    await _save(tester, 'حفظ الدين');
    expect(repository.sent.last, ('debt', null));

    await _tapInView(tester, find.text(_empty));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(find.textContaining('يستحق في'), findsOneWidget);
    await _save(tester, 'حفظ الدين');
    final day = DateTime.now().add(const Duration(days: 30));
    expect(repository.sent.last, (
      'debt',
      DateTime(day.year, day.month, day.day).toIso8601String().split('T')[0],
    ));

    await _tapInView(tester, find.byTooltip('إزالة تاريخ الاستحقاق'));
    await tester.pumpAndSettle();
    expect(find.text(_empty), findsOneWidget);
    await _save(tester, 'حفظ الدين');
    expect(repository.sent.last, ('debt', null));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a date picked for a debt is not sent with a payment', (
    tester,
  ) async {
    final repository = await _open(tester);
    await _tapInView(tester, find.text(_empty));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    await _tapInView(tester, find.textContaining('سداد').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('يستحق في'), findsNothing);

    await tester.enterText(find.byType(TextFormField).at(0), '100');
    await tester.enterText(find.byType(TextFormField).at(1), 'Cash');
    await _save(tester, 'حفظ السداد');
    expect(repository.sent.single, ('payment', null));
  });
}
