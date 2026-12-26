import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/features/merchant/data/customer_profile_facts.dart';
import 'package:muthbat/features/merchant/data/models/dispute_model.dart';
import 'package:muthbat/features/merchant/data/models/ledger_entry_model.dart';

var _next = 0;

LedgerEntryModel entry(
  String type,
  num amount,
  String currency, {
  required String at,
  String? due,
  String? id,
  bool reversed = false,
  String sync = 'synced',
}) => LedgerEntryModel(
  id: id ?? 'e${(_next++).toString().padLeft(4, '0')}',
  businessId: 'b',
  businessCustomerId: 'bc',
  entryType: type,
  direction: type == 'debt' || type == 'opening_balance' ? 'debit' : 'credit',
  amount: amount.toDouble(),
  currencyCode: currency,
  description: type,
  occurredAt: '${at}T10:00:00Z',
  dueDate: due,
  clientRequestId: '',
  isReversed: reversed,
  syncStatus: sync,
);

LedgerEntryModel debt(
  num amount,
  String currency, {
  required String at,
  String? due,
  String? id,
  bool reversed = false,
  String sync = 'synced',
}) => entry(
  'debt',
  amount,
  currency,
  at: at,
  due: due,
  id: id,
  reversed: reversed,
  sync: sync,
);
LedgerEntryModel payment(
  num amount,
  String currency, {
  required String at,
  String? id,
  bool reversed = false,
  String sync = 'synced',
}) => entry(
  'payment',
  amount,
  currency,
  at: at,
  id: id,
  reversed: reversed,
  sync: sync,
);

DisputeModel dispute(String entryId, String status) => DisputeModel(
  id: 'd-$entryId-$status',
  entryId: entryId,
  businessId: 'b',
  customerId: 'c',
  reason: 'other',
  description: 'x',
  status: status,
);

CustomerProfileFacts from(
  List<LedgerEntryModel> entries, {
  List<DisputeModel> disputes = const [],
}) => CustomerProfileFacts.from(
  entries: entries,
  disputes: disputes,
  today: DateTime(2026, 12, 26, 15),
);

Map<String, String> overdue(CustomerProfileFacts facts) =>
    facts.overdue.map((c, m) => MapEntry(c, m.toDecimalString()));

void main() {
  test('a payment settles the oldest debt first, per currency', () {
    final facts = from([
      payment(1200, 'YER', at: '2026-12-10'),
      debt(500, 'YER', at: '2026-11-01', due: '2026-12-01'),
      debt(1000, 'YER', at: '2026-10-01', due: '2026-11-01'),
      debt(50, 'SAR', at: '2026-11-01', due: '2026-12-01'),
    ]);
    expect(overdue(facts), {'YER': '300.0000', 'SAR': '50.0000'});
  });

  test('a debt due today, or without a due date, is not overdue', () {
    expect(
      from([
        debt(100, 'YER', at: '2026-12-01', due: '2026-12-26'),
        debt(100, 'YER', at: '2026-12-01'),
      ]).overdue,
      isEmpty,
    );
    expect(
      overdue(from([debt(100, 'YER', at: '2026-12-01', due: '2026-12-25')])),
      {'YER': '100.0000'},
    );
  });

  test(
    'a payment covers an older debt without a due date before a dated one',
    () {
      final facts = from([
        debt(100, 'YER', at: '2026-10-01'),
        debt(100, 'YER', at: '2026-11-01', due: '2026-11-01'),
        payment(100, 'YER', at: '2026-11-05'),
      ]);
      expect(overdue(facts), {'YER': '100.0000'});
    },
  );

  test('debts at the same moment are settled in the order of their ids', () {
    final facts = from([
      debt(100, 'YER', at: '2026-10-01', id: 'b', due: '2026-11-01'),
      debt(70, 'YER', at: '2026-10-01', id: 'a'),
      payment(70, 'YER', at: '2026-11-05'),
    ]);
    expect(overdue(facts), {'YER': '100.0000'});
  });

  test('reversed, reversal and rejected entries do not count', () {
    final facts = from([
      debt(100, 'YER', at: '2026-10-01', due: '2026-11-01', reversed: true),
      entry('reversal', 100, 'YER', at: '2026-10-02'),
      debt(70, 'YER', at: '2026-10-03', due: '2026-11-01'),
      debt(
        900,
        'YER',
        at: '2026-10-04',
        due: '2026-11-01',
        sync: 'dead_letter',
      ),
      payment(70, 'YER', at: '2026-10-05', reversed: true),
      payment(70, 'YER', at: '2026-10-06', sync: 'dead_letter'),
    ]);
    expect(overdue(facts), {'YER': '70.0000'});
  });

  test(
    'an opening balance past its due date counts, a discount settles it',
    () {
      final facts = from([
        entry(
          'opening_balance',
          100.25,
          'YER',
          at: '2026-10-01',
          due: '2026-11-01',
        ),
        entry('discount', 0.25, 'YER', at: '2026-10-05'),
      ]);
      expect(overdue(facts), {'YER': '100.0000'});
    },
  );

  test('a debt not sent yet counts at once', () {
    expect(
      overdue(
        from([
          debt(
            5,
            'YER',
            at: '2026-10-01',
            due: '2026-11-01',
            sync: 'pending_insert',
          ),
        ]),
      ),
      {'YER': '5.0000'},
    );
  });

  test(
    'the last payment skips a reversed one, a rejected one and a discount',
    () {
      final facts = from([
        payment(10, 'YER', at: '2026-12-01', id: 'kept'),
        payment(9, 'YER', at: '2026-11-01'),
        payment(20, 'YER', at: '2026-12-10', reversed: true),
        payment(20, 'YER', at: '2026-12-11', sync: 'dead_letter'),
        entry('discount', 5, 'YER', at: '2026-12-12'),
      ]);
      expect(facts.lastPayment?.id, 'kept');
      expect(from([debt(1, 'YER', at: '2026-12-01')]).lastPayment, isNull);
    },
  );

  test("counts only disputes on this customer's entries", () {
    final facts = from(
      [debt(1, 'YER', at: '2026-12-01', id: 'mine')],
      disputes: [
        dispute('mine', 'awaiting_customer'),
        dispute('mine', 'rejected'),
        dispute('mine', 'accepted'),
        dispute('someone-else', 'awaiting_merchant'),
      ],
    );
    expect((facts.openDisputes, facts.closedDisputes), (1, 2));
  });
}
