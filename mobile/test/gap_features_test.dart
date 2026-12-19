import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:muthbat/app/theme/app_theme.dart';
import 'package:muthbat/core/services/cloud_error_text.dart';
import 'package:muthbat/features/merchant/data/models/ledger_entry_item_model.dart';
import 'package:muthbat/features/merchant/data/rpc_contract.dart';
import 'package:muthbat/features/merchant/presentation/widgets/amend_entry_sheet.dart';
import 'package:muthbat/features/shop_requests/data/shop_request_repository.dart';
import 'package:muthbat/features/shop_requests/presentation/shop_requests_screen.dart';
import 'package:muthbat/features/support/presentation/account_services_screen.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _FakeAccountServiceRepository implements AccountServiceRepository {
  @override
  Future<List<AccountServiceRequest>> list() async => [
    AccountServiceRequest(
      id: 'req-1',
      kind: 'support',
      status: 'completed',
      message: 'مشكلة في تسجيل الدخول',
      response: 'تم حل المشكلة وتحديث الحساب.',
      createdAt: DateTime(2026, 12, 17, 10, 0),
      handledAt: DateTime(2026, 12, 17, 12, 0),
    ),
  ];

  @override
  Future<String> submit(String kind, String message) async => 'req-2';

  @override
  Future<Map<String, dynamic>> exportMyData() async => {
    'format': 'muthbat-personal-data-v1',
  };
}

class _FakeShopRequestRepository implements ShopRequestRepository {
  @override
  String? get userId => 'u-1';

  @override
  Future<List<ShopRequest>> customerRequests({String? businessCustomerId}) async =>
      const [];

  @override
  Future<List<ShopRequest>> merchantRequests(
    String businessId, {
    String? businessCustomerId,
  }) async => const [];

  @override
  Future<int> merchantOpenCount(String businessId) async => 0;

  @override
  Future<ShopRequest?> request(String id) async => null;

  @override
  Future<List<ShopMessage>> messages(String requestId) async => const [];

  @override
  Future<Map<String, ShopLinkedEntry>> entriesByIds(Iterable<String> ids) async =>
      const {};

  @override
  Future<List<ShopLinkedEntry>> recentEntries(String businessCustomerId) async =>
      const [];

  @override
  Future<String> createRequest({
    required String requestId,
    required String messageId,
    required String businessCustomerId,
    required String body,
  }) async => requestId;

  @override
  Future<void> sendMessage({
    required String requestId,
    required String messageId,
    required String workspace,
    required String body,
    String? replyTo,
    String? entryId,
  }) async {}

  @override
  Future<void> changeStatus({
    required String requestId,
    required String messageId,
    required String workspace,
    required String status,
    required String body,
  }) async {}
}

Widget _wrapRtl(Widget child) => MaterialApp(
  theme: AppTheme.lightTheme,
  home: Directionality(textDirection: TextDirection.rtl, child: child),
);

void main() {
  setUpAll(() => initializeDateFormatting('ar'));

  group('LedgerEntryItemModel', () {
    test('computes line totals with currency decimal scale and sums accurately', () {
      expect(
        LedgerEntryItemModel.computeLineTotal(1.5, 1000.333, decimalScale: 2),
        1500.5,
      );
      final items = [
        LedgerEntryItemModel(
          lineNo: 1,
          itemName: 'سكر',
          unit: 'كيس',
          quantity: 2,
          unitPrice: 1500,
          lineTotal: LedgerEntryItemModel.computeLineTotal(2, 1500, decimalScale: 0),
        ),
        LedgerEntryItemModel(
          lineNo: 2,
          itemName: 'أرز',
          quantity: 1.5,
          unitPrice: 1000,
          lineTotal: LedgerEntryItemModel.computeLineTotal(1.5, 1000, decimalScale: 0),
        ),
      ];
      expect(LedgerEntryItemModel.sumLineTotals(items, decimalScale: 0), 4500);
      expect(LedgerEntryItemModel.summarizeItems(items), 'سكر ×2 كيس، أرز ×1.5');
      expect(items.first.toRpcJson(decimalScale: 0), {
        'name': 'سكر',
        'unit': 'كيس',
        'quantity': '2',
        'unit_price': '1500',
      });
    });
  });

  group('RpcContract.createLedgerEntryPayload', () {
    test('omits p_items when null or empty and includes it when non-empty', () {
      final base = RpcContract.createLedgerEntryPayload(
        businessCustomerId: 'bc-1',
        entryType: 'debt',
        amount: 3000,
        description: 'فاتورة',
        category: 'goods',
        paymentMethod: 'cash',
        occurredAt: '2026-12-17T10:00:00Z',
        clientRequestId: 'req-1',
      );
      expect(base.containsKey('p_items'), isFalse);

      final withItems = RpcContract.createLedgerEntryPayload(
        businessCustomerId: 'bc-1',
        entryType: 'debt',
        amount: 3000,
        description: 'فاتورة',
        category: 'goods',
        paymentMethod: 'cash',
        occurredAt: '2026-12-17T10:00:00Z',
        clientRequestId: 'req-1',
        items: const [
          {'name': 'سكر', 'quantity': '2', 'unit_price': '1500'},
        ],
      );
      expect(withItems.containsKey('p_items'), isTrue);
      expect((withItems['p_items'] as List).length, 1);
    });
  });

  group('Arabic cloud error mapping', () {
    test('maps amendment, shop request, and account service errors', () {
      expect(
        LedgerAmendmentRepository.errorText(
          const PostgrestException(message: 'Resolve the active dispute first'),
        ),
        contains('اعتراض مفتوح'),
      );
      expect(
        ShopRequestRepository.errorText(
          const PostgrestException(message: 'Too many messages; retry later'),
        ),
        contains('رسائل كثيرة'),
      );
      expect(
        AccountServiceRepository.errorText(
          const PostgrestException(message: 'Daily request limit reached'),
        ),
        contains('الحد اليومي'),
      );
      expect(cloudErrorText(Exception('other')), contains('تعذر إتمام'));
    });
  });

  group('Gap feature screens', () {
    testWidgets('AccountServicesScreen renders cards and support reply', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrapRtl(
          AccountServicesScreen(repository: _FakeAccountServiceRepository()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('تواصل مع الدعم'), findsOneWidget);
      expect(find.text('صدّر بياناتي'), findsOneWidget);
      expect(find.text('رد فريق الدعم'), findsOneWidget);
      expect(find.text('تم حل المشكلة وتحديث الحساب.'), findsOneWidget);
    });

    testWidgets('ShopRequestsScreen renders customer empty state and filter segments', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrapRtl(
          ShopRequestsScreen.customer(
            targets: const [
              ShopRequestTarget(
                businessCustomerId: 'bc-1',
                name: 'بقالة الخير',
              ),
            ],
            repository: _FakeShopRequestRepository(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('طلباتي للمحلات'), findsOneWidget);
      expect(find.text('المفتوحة (0)'), findsOneWidget);
      expect(find.text('المنتهية (0)'), findsOneWidget);
      expect(find.text('طلب جديد'), findsOneWidget);
    });
  });
}
