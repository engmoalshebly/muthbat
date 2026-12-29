import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/features/customer/data/customer_local_store.dart';
import 'package:muthbat/features/customer/data/customer_repository.dart';
import 'package:muthbat/features/customer/data/models/customer_summary_model.dart';
import 'package:muthbat/features/customer/presentation/screens/customer_account_ledger_screen.dart';

class LedgerRepository extends CustomerRepository {
  final offsets = <int>[];
  @override
  String? get userId => 'test-owner';
  @override
  Future<List<Map<String, dynamic>>> fetchLedgerPage({
    required String businessCustomerId,
    required String currency,
    required int offset,
  }) async {
    expect(businessCustomerId, 'relationship-a');
    expect(currency, 'YER');
    offsets.add(offset);
    return List.generate(
      offset == 0 ? 50 : 1,
      (i) => {
        'id': 'entry-${offset + i}',
        'business_customer_id': 'relationship-a',
        'entry_type': 'debt',
        'direction': 'debit',
        'amount': 20,
        'currency_code': 'YER',
        'description': 'حركة ${offset + i}',
        'occurred_at': '2026-09-08T12:00:00Z',
        'confirmation_status': 'pending',
        'dispute_status': 'none',
        'is_reversed': false,
      },
    );
  }
}

/// A statement already complete on the device.
class SavedLedgerStore extends CustomerLocalStore {
  SavedLedgerStore(this.snapshot);
  final CustomerReadSnapshot snapshot;
  @override
  Future<CustomerReadSnapshot?> ledger(
    String owner,
    String relationship,
    String currency,
  ) async => snapshot;
  @override
  Future<void> saveLedger(
    String owner,
    CustomerReadSnapshot snapshot, {
    required String relationship,
    required String currency,
  }) async {}
}

class SavedLedgerRepository extends CustomerRepository {
  SavedLedgerRepository(this.snapshot);
  final CustomerReadSnapshot snapshot;
  @override
  String? get userId => 'test-owner';
  @override
  // ignore: overridden_fields
  late final CustomerLocalStore local = SavedLedgerStore(snapshot);
  @override
  Future<CustomerReadSnapshot> fetchCompleteLedger({
    required String businessCustomerId,
    required String currency,
  }) async => snapshot;
}

Map<String, dynamic> savedEntry(
  String id,
  String at,
  num amount, {
  bool credit = false,
  String? due,
}) => {
  'id': id,
  'business_customer_id': 'relationship-a',
  'entry_type': credit ? 'payment' : 'debt',
  'direction': credit ? 'credit' : 'debit',
  'amount': amount,
  'currency_code': 'YER',
  'description': 'حركة $id',
  'occurred_at': at,
  'due_date': due,
  'dispute_status': 'none',
  'is_reversed': false,
};

Widget savedLedger(
  List<Map<String, dynamic>> entries,
  double balance, {
  String? focus,
}) {
  final summary = CustomerBusinessSummary(
    businessCustomerId: 'relationship-a',
    businessId: 'shop-a',
    businessName: 'بقالتي',
    currencyCode: 'YER',
    currentBalance: balance,
    entryCount: entries.length,
  );
  return ProviderScope(
    child: MaterialApp(
      home: CustomerAccountLedgerScreen(
        repository: SavedLedgerRepository(
          CustomerReadSnapshot(
            customerId: null,
            updatedAt: '2026-12-28T12:00:00Z',
            summaries: [summary],
            requests: const [],
            entries: entries,
          ),
        ),
        summary: summary,
        focusEntryId: focus,
      ),
    ),
  );
}

void main() {
  testWidgets(
    'a complete statement shows totals, day sums, balances and dues',
    (tester) async {
      await tester.pumpWidget(
        savedLedger([
          savedEntry('c', '2026-12-27T10:00:00Z', 500, due: '2027-01-15'),
          savedEntry('b', '2026-12-27T09:00:00Z', 150, credit: true),
          savedEntry('a', '2026-12-20T09:00:00Z', 300),
        ], 650),
      );
      await tester.pumpAndSettle();
      expect(find.text('إجمالي عليك'), findsOneWidget);
      expect(find.text('800'), findsOneWidget);
      expect(find.text('إجمالي لك'), findsOneWidget);
      expect(find.text('150'), findsOneWidget);
      final list = find.byType(Scrollable).first;
      await tester.scrollUntilVisible(
        find.text('حركة a'),
        300,
        scrollable: list,
      );
      // The day of c and b adds 350; each entry shows the balance after it.
      expect(find.text('\u2066+350\u2069 ر.ي'), findsOneWidget);
      expect(find.text('الرصيد \u2066650\u2069'), findsOneWidget);
      expect(find.text('الرصيد \u2066150\u2069'), findsOneWidget);
      expect(find.text('الرصيد \u2066300\u2069'), findsOneWidget);
      expect(find.text('يستحق 2027/01/15'), findsOneWidget);
    },
  );

  testWidgets('totals stay hidden when the entries do not add up', (
    tester,
  ) async {
    await tester.pumpWidget(
      savedLedger([savedEntry('a', '2026-12-20T09:00:00Z', 300)], 999),
    );
    await tester.pumpAndSettle();
    expect(find.text('إجمالي عليك'), findsNothing);
  });

  testWidgets('the page opens at the entry it was asked for', (tester) async {
    await tester.pumpWidget(
      savedLedger(
        [
          for (var i = 60; i > 0; i--)
            savedEntry(
              'e$i',
              '2026-${(i ~/ 28 + 1).toString().padLeft(2, '0')}-${(i % 28 + 1).toString().padLeft(2, '0')}T10:00:00Z',
              10,
            ),
        ]..sort(
          (a, b) => '${b['occurred_at']}'.compareTo('${a['occurred_at']}'),
        ),
        600,
        focus: 'e3',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('حركة e3').hitTestable(), findsOneWidget);
    expect(find.text('الحركة التي فتحتها مظلّلة أدناه.'), findsNothing);
  });

  testWidgets(
    'ledger requests only the selected relationship and currency and loads older pages',
    (tester) async {
      final repository = LedgerRepository();
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: CustomerAccountLedgerScreen(
              repository: repository,
              summary: const CustomerBusinessSummary(
                businessCustomerId: 'relationship-a',
                businessId: 'shop-a',
                businessName: 'بقالتي',
                currencyCode: 'YER',
                currentBalance: 100,
                entryCount: 51,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(repository.offsets, [0]);
      final older = find.text('تحميل حركات أقدم');
      await tester.scrollUntilVisible(
        older,
        600,
        maxScrolls: 30,
        scrollable: find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pumpAndSettle();
      await tester.tap(older);
      await tester.pumpAndSettle();
      expect(repository.offsets, [0, 50]);
      expect(find.text('تحميل حركات أقدم'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
