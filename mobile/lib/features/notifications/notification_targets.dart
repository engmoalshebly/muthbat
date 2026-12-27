/// Pure helpers that decide where a stored notification row leads.
///
/// Rows come from `public.notifications` (or the local mirror) and carry
/// `entity_type`, `entity_id` and a `data` JSON object.
library;

Map<String, dynamic> notificationData(Map<String, dynamic> row) {
  final data = row['data'];
  return data is Map ? Map<String, dynamic>.from(data) : const {};
}

/// The store-customer relationship a notification is about, if any.
///
/// Most notifications put it in `data.business_customer_id`. Credit-limit
/// alerts (`entity_type = business_customer`) carry it only as `entity_id`.
String? notificationRelationshipId(Map<String, dynamic> row) {
  final fromData = notificationData(row)['business_customer_id']?.toString();
  if (fromData != null && fromData.isNotEmpty) return fromData;
  if (row['entity_type'] == 'business_customer') {
    final id = row['entity_id']?.toString();
    if (id != null && id.isNotEmpty) return id;
  }
  return null;
}

/// The payment notice a store member is asked to review. The customer's own
/// copy leads to their account instead, where the refusal is shown.
String? notificationPaymentNoticeId(Map<String, dynamic> row) {
  if (row['entity_type'] != 'payment_notice' ||
      notificationData(row)['workspace'] != 'merchant') {
    return null;
  }
  final id = row['entity_id']?.toString();
  return (id != null && id.isNotEmpty) ? id : null;
}

bool isShopRequestNotification(Map<String, dynamic> row) =>
    row['entity_type'] == 'shop_request';

/// Returns the shop request id when [row] targets a `shop_request`.
String? notificationShopRequestId(Map<String, dynamic> row) {
  if (!isShopRequestNotification(row)) return null;
  final id = row['entity_id']?.toString();
  return (id != null && id.isNotEmpty) ? id : null;
}
