import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/features/notifications/notification_targets.dart';

void main() {
  test('only the store opens a payment notice for review', () {
    Map<String, dynamic> row(String workspace) => {
      'entity_type': 'payment_notice',
      'entity_id': 'notice-1',
      'data': {'workspace': workspace, 'business_customer_id': 'bc-1'},
    };
    expect(notificationPaymentNoticeId(row('merchant')), 'notice-1');
    expect(notificationPaymentNoticeId(row('customer')), isNull);
    expect(notificationRelationshipId(row('customer')), 'bc-1');
  });

  group('notificationRelationshipId', () {
    test('uses data.business_customer_id when present', () {
      expect(
        notificationRelationshipId({
          'entity_type': 'shop_request',
          'entity_id': 'request-1',
          'data': {'business_customer_id': 'bc-1', 'workspace': 'merchant'},
        }),
        'bc-1',
      );
    });

    test('credit-limit alerts fall back to entity_id', () {
      // Shape produced by private.check_credit_limit on the server.
      expect(
        notificationRelationshipId({
          'entity_type': 'business_customer',
          'entity_id': 'bc-2',
          'data': {
            'workspace': 'merchant',
            'business_id': 'biz-1',
            'currency_code': 'YER',
          },
        }),
        'bc-2',
      );
    });

    test('other entity ids are never treated as a relationship', () {
      expect(
        notificationRelationshipId({
          'entity_type': 'ledger_entry',
          'entity_id': 'entry-1',
          'data': {'workspace': 'customer'},
        }),
        isNull,
      );
    });

    test('tolerates missing or malformed data', () {
      expect(
        notificationRelationshipId({'entity_type': 'business_customer'}),
        isNull,
      );
      expect(
        notificationRelationshipId({
          'entity_type': 'dispute',
          'entity_id': 'd-1',
          'data': 'not a map',
        }),
        isNull,
      );
      expect(
        notificationRelationshipId({
          'entity_type': 'shop_request',
          'data': {'business_customer_id': ''},
        }),
        isNull,
      );
    });
  });

  group('notificationShopRequestId', () {
    test('returns entity_id for shop_request rows', () {
      expect(
        notificationShopRequestId({
          'entity_type': 'shop_request',
          'entity_id': 'req-42',
        }),
        'req-42',
      );
      expect(
        notificationShopRequestId({
          'entity_type': 'business_customer',
          'entity_id': 'bc-2',
        }),
        isNull,
      );
      expect(
        notificationShopRequestId({
          'entity_type': 'shop_request',
          'entity_id': '',
        }),
        isNull,
      );
    });
  });
}
