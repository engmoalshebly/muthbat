import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../features/merchant/data/settings_pages.dart';
import '../../features/shop_requests/data/shop_request_repository.dart';
import '../../features/subscription/data/subscription_repository.dart';
import '../../features/support/presentation/account_services_screen.dart';
import '../database/app_database.dart';
import '../services/cloud_error_text.dart';

/// Reads the settings pages quietly while online, so each one opens offline
/// even if the person never opened it before.
class SavedPagesRefresh {
  SavedPagesRefresh._();

  static const _every = Duration(minutes: 30);
  static String? _lastFor;
  static DateTime? _last;

  static Future<void> run(
    String owner,
    SupabaseClient client, {
    required String? businessId,
    required String? role,
    required bool Function() isCurrent,
  }) async {
    final scope = '$owner:$businessId:$role';
    if (_lastFor == scope &&
        _last != null &&
        DateTime.now().difference(_last!) < _every) {
      return;
    }
    var complete = true;
    Future<void> read(Future<Object?> Function() page) async {
      if (!isCurrent()) {
        complete = false;
        return;
      }
      try {
        await page();
      } catch (e) {
        // A page the server refuses is refused again; only a lost connection
        // is worth another try soon.
        if (isWaitingForConnection(e)) complete = false;
        debugPrint('[SavedPages] refresh deferred: ${e.runtimeType}');
      }
    }

    await read(() => AccountServiceRepository(client: client).list());
    if (businessId != null && role != null) {
      var serverId = businessId;
      await read(
        () async => serverId =
            await AppDatabase.instance.getServerId(businessId) ?? businessId,
      );
      // A store made offline is not on the server yet.
      if (!serverId.startsWith('biz-')) {
        final plans = SubscriptionRepository(client: client);
        final manages = role == 'owner' || role == 'admin';
        await read(() => AutomationPage.refresh(client, serverId));
        await read(() => plans.businessPlan(serverId));
        if (role == 'owner') await read(plans.load);
        if (manages) {
          await read(
            () => ShopRequestRepository(
              client: client,
            ).merchantRequests(serverId),
          );
        }
        if (manages || role == 'accountant') {
          await read(() => AccountingPage.refresh(client, serverId));
        }
      }
    }
    if (complete) {
      _lastFor = scope;
      _last = DateTime.now();
    }
  }
}
