import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:muthbat/core/config/supabase_config.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/features/merchant/data/models/ledger_entry_item_model.dart';
import 'package:muthbat/features/merchant/data/models/ledger_entry_model.dart';
import 'package:muthbat/features/merchant/presentation/widgets/amend_entry_sheet.dart';
import 'package:muthbat/features/sync/presentation/rejected_operations_screen.dart';

const _entry = LedgerEntryModel(
  id: 'e1960000-0000-4000-8000-000000000001',
  businessId: 'business',
  businessCustomerId: 'customer',
  entryType: 'debt',
  direction: 'debit',
  amount: 100,
  description: 'مواد غذائية',
  occurredAt: '2026-10-20T00:00:00Z',
  clientRequestId: 'a1960000-0000-4000-8000-000000000001',
);

class _Repository extends LedgerAmendmentRepository {
  _Repository({this.items = const [], this.itemsError})
    : super(sync: () async {}, syncing: () => false);
  final List<LedgerEntryItemModel> items;
  final Object? itemsError;
  Object? refusal;
  AmendmentOutcome outcome = AmendmentOutcome.saved;
  final sent = <Map<String, dynamic>>[];
  final discarded = <String>[];
  List<LedgerAmendment> local = const [];
  Object? remoteError;
  List<LedgerAmendment> remote = const [];

  @override
  Future<String> resolveServerId(String entryId) async => entryId;

  @override
  Future<List<LedgerEntryItemModel>> fetchItems(String entryId) async {
    if (itemsError != null) throw itemsError!;
    return items;
  }

  @override
  Future<AmendmentOutcome> amend({
    required String entryId,
    required double amount,
    required String description,
    required String reason,
    required String requestId,
    required String reversalRequestId,
    required String expectedRequestId,
    List<Map<String, dynamic>>? items,
    List<Map<String, dynamic>>? localItems,
  }) async {
    sent.add({
      'amount': amount,
      'request': requestId,
      'reversal': reversalRequestId,
      'items': items,
      'localItems': localItems,
    });
    if (refusal != null) throw refusal!;
    return outcome;
  }

  @override
  Future<void> discard(String requestId) async => discarded.add(requestId);

  @override
  Future<List<LedgerAmendment>> localAmendmentsFor(String entryId) async =>
      local;

  @override
  Future<List<LedgerAmendment>> amendmentsFor(String entryId) async {
    if (remoteError != null) throw remoteError!;
    return remote;
  }

  @override
  Future<List<LedgerEntryEvent>> events(String entryId) async {
    if (remoteError != null) throw remoteError!;
    return [LedgerEntryEvent('created', DateTime(2026, 10, 20))];
  }
}

LedgerAmendment _amendment(String id, String status) => LedgerAmendment(
  id: id,
  reason: 'سبب $id',
  createdAt: DateTime(2026, 10, 21),
  before: const {'amount': 100, 'description': 'قبل'},
  after: const {'amount': 70, 'description': 'بعد'},
  originalEntryId: _entry.id,
  replacementEntryId: 'other',
  syncStatus: status,
);

Widget _app(Widget child) => MaterialApp(
  home: Directionality(
    textDirection: TextDirection.rtl,
    child: Scaffold(body: SingleChildScrollView(child: child)),
  ),
);

void main() {
  setUpAll(() => initializeDateFormatting('ar'));

  group('amendment form', () {
    late Object? closedWith;

    Future<void> open(WidgetTester tester, _Repository repository) async {
      await tester.binding.setSurfaceSize(const Size(480, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      closedWith = 'open';
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async =>
                  closedWith = await showModalBottomSheet<AmendmentOutcome>(
                    context: context,
                    isScrollControlled: true,
                    builder: (_) =>
                        AmendEntrySheet(entry: _entry, repository: repository),
                  ),
              child: const Text('فتح'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('فتح'));
      await tester.pumpAndSettle();
    }

    Future<void> submit(WidgetTester tester, {String amount = '70'}) async {
      await tester.enterText(
        find.widgetWithText(TextFormField, 'المبلغ الصحيح'),
        amount,
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'سبب التعديل'),
        'خطأ في الإدخال',
      );
      await tester.tap(find.text('حفظ التعديل'));
      await tester.pumpAndSettle();
    }

    testWidgets('closes with what became of the amendment', (tester) async {
      final repository = _Repository();
      await open(tester, repository);
      expect(find.textContaining('لم تُنزَّل على جهازك'), findsNothing);
      await submit(tester);
      expect(closedWith, AmendmentOutcome.saved);
      expect(repository.sent.single['amount'], 70);
      expect(repository.sent.single['items'], isNull);
    });

    testWidgets('a comma in the corrected amount keeps its fraction', (
      tester,
    ) async {
      final repository = _Repository();
      await open(tester, repository);
      await submit(tester, amount: '12,5');
      expect(repository.sent.single['amount'], 12.5);
    });

    testWidgets('a refusal stays on screen and can be sent again as new', (
      tester,
    ) async {
      final repository = _Repository()
        ..refusal = const AmendmentRefused(
          'Only the author can amend this entry',
          '42501',
        );
      await open(tester, repository);
      await submit(tester);
      expect(closedWith, 'open');
      expect(
        find.text('لا يمكن تعديل هذا القيد إلا من الشخص الذي سجّله.'),
        findsOneWidget,
      );
      expect(repository.discarded, [repository.sent.single['request']]);

      repository
        ..refusal = null
        ..outcome = AmendmentOutcome.posted;
      await submit(tester);
      expect(closedWith, AmendmentOutcome.posted);
      expect(repository.sent, hasLength(2));
      expect(
        repository.sent.last['request'],
        isNot(repository.sent.first['request']),
      );
      expect(
        repository.sent.last['reversal'],
        isNot(repository.sent.first['reversal']),
      );
    });

    testWidgets('a check on this device keeps the same request', (
      tester,
    ) async {
      final repository = _Repository()
        ..refusal = const FormatException('الحد الائتماني لا يسمح');
      await open(tester, repository);
      await submit(tester);
      expect(find.text('الحد الائتماني لا يسمح'), findsOneWidget);
      expect(repository.discarded, isEmpty);
      await submit(tester);
      expect(repository.sent.last['request'], repository.sent.first['request']);
    });

    testWidgets('says when the items could not be checked', (tester) async {
      await open(
        tester,
        _Repository(itemsError: const SocketException('offline')),
      );
      expect(find.textContaining('لم تُنزَّل على جهازك'), findsOneWidget);
    });

    testWidgets('sends edited items to the server and to this device', (
      tester,
    ) async {
      final repository = _Repository(
        items: const [
          LedgerEntryItemModel(
            lineNo: 1,
            itemName: 'سكر',
            quantity: 2,
            unitPrice: 50,
            lineTotal: 100,
          ),
        ],
      );
      await open(tester, repository);
      await tester.enterText(find.widgetWithText(TextField, 'الكمية'), '1');
      await tester.enterText(
        find.widgetWithText(TextFormField, 'سبب التعديل'),
        'خطأ في الكمية',
      );
      await tester.tap(find.text('حفظ التعديل'));
      await tester.pumpAndSettle();
      final sent = repository.sent.single;
      expect(sent['amount'], 50);
      expect((sent['items'] as List).single['name'], 'سكر');
      expect(
        (sent['localItems'] as List).single['entry_id'],
        'entry-${sent['request']}',
      );
    });
  });

  group('entry history', () {
    setUp(() => SupabaseConfig.cloudReady = true);
    tearDown(() => SupabaseConfig.cloudReady = false);

    Future<void> show(
      WidgetTester tester,
      _Repository repository, {
      bool synced = true,
    }) async {
      await tester.pumpWidget(
        _app(
          EntryHistorySection(
            entryId: _entry.id,
            isSynced: synced,
            repository: repository,
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('without internet shows what is here and a light note', (
      tester,
    ) async {
      await show(
        tester,
        _Repository()
          ..local = [
            _amendment('waiting', 'pending'),
            _amendment('refused', 'dead_letter'),
          ]
          ..remoteError = const SocketException('offline'),
      );
      expect(find.text('السبب: سبب waiting'), findsOneWidget);
      expect(
        find.text('محفوظ على جهازك، ويُرسل عند توفر الإنترنت.'),
        findsOneWidget,
      );
      expect(find.textContaining('رفضه الخادم'), findsOneWidget);
      expect(
        find.text('يكتمل سجل القيد عند الاتصال بالإنترنت.'),
        findsOneWidget,
      );
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });

    testWidgets('online merges both copies without repeating any', (
      tester,
    ) async {
      await show(
        tester,
        _Repository()
          ..local = [
            _amendment('shared', 'pending'),
            _amendment('waiting', 'pending'),
          ]
          ..remote = [_amendment('shared', 'synced')],
      );
      expect(find.text('السبب: سبب shared'), findsOneWidget);
      expect(find.text('السبب: سبب waiting'), findsOneWidget);
      expect(
        find.text('محفوظ على جهازك، ويُرسل عند توفر الإنترنت.'),
        findsOneWidget,
      );
      expect(find.text('أُنشئ القيد'), findsOneWidget);
    });

    testWidgets('a real failure is not described as missing internet', (
      tester,
    ) async {
      await show(tester, _Repository()..remoteError = StateError('broken'));
      expect(find.textContaining('تعذر تحميل سجل القيد'), findsOneWidget);
      expect(find.textContaining('الاتصال بالإنترنت'), findsNothing);
    });

    testWidgets('an entry not sent yet shows only this device\'s history', (
      tester,
    ) async {
      await show(
        tester,
        _Repository()..local = [_amendment('waiting', 'pending')],
        synced: false,
      );
      expect(find.text('السبب: سبب waiting'), findsOneWidget);
      expect(find.text('الخط الزمني للقيد'), findsNothing);
    });

    testWidgets('nothing is shown without a cloud or an account', (
      tester,
    ) async {
      SupabaseConfig.cloudReady = false;
      expect(AppDatabase.instance.accountId, isNull);
      await tester.pumpWidget(_app(const EntryHistorySection(entryId: 'x')));
      await tester.pumpAndSettle();
      expect(find.byType(Text), findsNothing);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });
  });

  testWidgets('refused corrections are named, explained and can be dropped', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: RejectedOperationsScreen(
          loadOperations: () async => [
            {
              'client_request_id': 'a1960000-0000-4000-8000-000000000011',
              'command_type': 'amend_ledger_entry',
              'payload_json': '{"p_amount":70}',
              'last_error': 'Accounting period is closed for 2026-10-20',
              'last_error_code': '55000',
              'customer_name': 'سالم',
            },
            {
              'client_request_id': 'a1960000-0000-4000-8000-000000000012',
              'command_type': 'resolve_dispute',
              'payload_json':
                  '{"p_resolution":"partially_accepted","p_corrected_amount":60}',
              'last_error': 'Dispute is already resolved',
              'last_error_code': '55000',
            },
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('تعديل قيد مرفوض'), findsOneWidget);
    expect(find.textContaining('فلا يمكن تعديله'), findsOneWidget);
    expect(find.text('تصحيح مبلغ بعد اعتراض مرفوض'), findsOneWidget);
    expect(find.text('حُسم هذا الاعتراض بقرار آخر.'), findsOneWidget);
    expect(find.text('حذف من هذا الجهاز'), findsNothing);
    await tester.tap(find.text('حذف القرار'));
    await tester.pumpAndSettle();
    expect(find.text('حذف القرار المرفوض؟'), findsOneWidget);
    await tester.tap(find.text('إلغاء'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('حذف التعديل'));
    await tester.pumpAndSettle();
    expect(find.textContaining('بقي القيد الأصلي والرصيد'), findsOneWidget);
  });
}
