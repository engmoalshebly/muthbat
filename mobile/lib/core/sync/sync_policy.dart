const financialSyncCommands = <String>{
  'create_ledger_entry',
  'apply_customer_discount',
  'reverse_ledger_entry',
  amendEntryCommand,
};

/// Replaces a posted entry: one command reverses it and posts the new one.
const amendEntryCommand = 'amend_ledger_entry';

/// Decides a customer's dispute, which may reverse and correct the entry.
const disputeDecisionCommand = 'resolve_dispute';

/// Longest reason for an amendment. The server posts it, after a short label,
/// as the reversal's description, which takes 500 characters.
const maxAmendmentReason = 490;

const discardableSyncCommands = <String>{
  'update_business_profile',
  'upload_attachment',
  'generate_statement',
};

/// A member's reply in a dispute conversation. A refused one changes nothing
/// on the server, so it can be dropped from the device.
const disputeReplyCommand = 'add_dispute_message';

/// Roles the server lets reply in a dispute as the store.
const disputeReplyRoles = <String>{'owner', 'admin', 'accountant', 'collector'};

/// Edits, archives or restores one customer. Discarding one needs its own
/// steps: other work waits on it and the server's values must come back.
const customerProfileCommand = 'mutate_customer_profile';

/// When a business was last downloaded in full. Without it the next download
/// asks for everything instead of only what changed.
String fullSnapshotKey(String businessId) => 'snapshot_full_at:$businessId';

bool isFinancialSyncCommand(String commandType) =>
    financialSyncCommands.contains(commandType);

/// Whether one customer's commands of this kind reach the server in the order
/// they were recorded: each may depend on the balance the earlier ones left.
bool isSentInCustomerOrder(String commandType) =>
    isFinancialSyncCommand(commandType) ||
    commandType == disputeDecisionCommand;

/// Local cache key of a business's `allow_customer_credit_balance` setting.
String overpaymentPolicyKey(String businessId) =>
    'allow_credit_balance:$businessId';

bool canDiscardSyncCommand(String commandType) =>
    discardableSyncCommands.contains(commandType);

/// Creates a customer recorded on this device. Discarding one removes the
/// customer and everything recorded for it, so it needs its own steps.
const customerCreationCommands = <String>{
  'customer_directory',
  'pending_directory',
  'add_business_customer',
};

bool isCustomerCreationCommand(String commandType) =>
    customerCreationCommands.contains(commandType);

class SyncAccountChanged implements Exception {
  const SyncAccountChanged();

  @override
  String toString() => 'sync_account_changed';
}

void assertSyncAccount({required String expected, required String? current}) {
  if (expected != current) throw const SyncAccountChanged();
}

Future<List<T>> collectAllPages<T>({
  required Future<List<T>> Function(int from, int to) fetchPage,
  int pageSize = 500,
}) async {
  if (pageSize <= 0) throw ArgumentError.value(pageSize, 'pageSize');
  final result = <T>[];
  var offset = 0;
  while (true) {
    final page = await fetchPage(offset, offset + pageSize - 1);
    result.addAll(page);
    if (page.length < pageSize) return result;
    offset += pageSize;
  }
}

/// Discounts queued by 0.2.24 and earlier carry no date, and the server would
/// use the day they arrive. [queuedAt] is when the discount was recorded, in
/// the phone's local time unless it names a zone.
Map<String, dynamic> withDiscountDate(
  Map<String, dynamic> payload,
  Object? queuedAt,
) {
  final recorded = DateTime.tryParse('$queuedAt');
  if (payload['p_occurred_at'] != null || recorded == null) return payload;
  return {...payload, 'p_occurred_at': recorded.toUtc().toIso8601String()};
}
