import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/core/formatting/entry_description.dart';
import 'package:muthbat/features/customer/data/customer_repository.dart';
import 'package:muthbat/features/customer/data/models/customer_summary_model.dart';
import 'package:muthbat/features/customer/presentation/controllers/customer_controller.dart';
import 'package:muthbat/features/customer/presentation/screens/customer_entry_details_screen.dart';
import 'package:muthbat/features/merchant/data/models/ledger_entry_item_model.dart';
import 'package:muthbat/features/merchant/data/models/ledger_entry_model.dart';
import 'package:muthbat/features/merchant/presentation/widgets/amend_entry_sheet.dart';

/// As resolve_dispute writes it on the server.
const _fromServer = 'قيمة مصححة للعملية c7afb9d8-2624-413f-87e1-4b781d406785';

const _row = <String, dynamic>{
  'id': 'e1970000-0000-4000-8000-000000000001',
  'business_id': 'business',
  'business_customer_id': 'customer',
  'entry_type': 'debt',
  'direction': 'debit',
  'amount': 1200,
  'currency_code': 'YER',
  'description': _fromServer,
  'occurred_at': '2026-12-24T10:42:23Z',
  'client_request_id': 'a1970000-0000-4000-8000-000000000001',
};

class _Customer extends CustomerRepository {
  @override
  String? get userId => 'customer-owner';
  @override
  Future<List<Map<String, dynamic>>> pendingActions() async => [];
}

class _Amendments extends LedgerAmendmentRepository {
  _Amendments() : super(sync: () async {}, syncing: () => false);
  @override
  Future<List<LedgerEntryItemModel>> fetchItems(String entryId) async =>
      const [];
}

void main() {
  test('only the server\'s own correction text is replaced', () {
    expect(readableEntryDescription(_fromServer), correctedEntryDescription);
    expect(
      readableEntryDescription(' ${_fromServer.toUpperCase()} '),
      correctedEntryDescription,
    );
    for (final own in [
      'بضاعة',
      '',
      ' نقد ',
      'قيمة مصححة للعملية رقم 12',
      '$_fromServer حسب الاتفاق',
      'c7afb9d8-2624-413f-87e1-4b781d406785',
    ]) {
      expect(readableEntryDescription(own), own);
    }
    expect(readableEntryDescription(null), '');
  });

  test('the merchant and the customer read the same description', () {
    expect(
      LedgerEntryModel.fromMap(_row).description,
      correctedEntryDescription,
    );
    expect(
      CustomerPendingEntry.fromMap(_row).description,
      correctedEntryDescription,
    );
  });

  testWidgets('the customer\'s entry page shows it without the id', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [customerRepositoryProvider.overrideWithValue(_Customer())],
        child: const MaterialApp(
          home: CustomerEntryDetailsScreen(businessName: 'متجر', entry: _row),
        ),
      ),
    );
    expect(find.text(correctedEntryDescription), findsOneWidget);
    expect(find.textContaining('للعملية'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('amending a corrected entry starts from the readable text', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AmendEntrySheet(
            entry: LedgerEntryModel.fromMap(_row),
            repository: _Amendments(),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text(correctedEntryDescription), findsOneWidget);
    expect(find.textContaining('للعملية'), findsNothing);
  });
}
