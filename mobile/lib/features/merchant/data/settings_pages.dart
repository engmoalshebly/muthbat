import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/database/app_database.dart';
import '../../../core/database/pending_settings.dart';
import '../../../core/database/saved_pages.dart';
import '../../../core/sync/settings_sync.dart';

const _timeout = Duration(seconds: 20);

/// The automatic reminder settings of a store: the server's last answer with
/// the changes still waiting on this device on top.
class AutomationPage {
  const AutomationPage({
    required this.settings,
    required this.rules,
    this.refusals = const [],
  });

  /// Null when the store never changed the defaults.
  final Map<String, dynamic>? settings;
  final List<Map<String, dynamic>> rules;

  /// Changes the server refused: (key, reason).
  final List<(String, String)> refusals;

  static String _key(String businessId) => 'automation:$businessId';

  /// Reads the server and keeps the answer for the next opening offline.
  static Future<void> refresh(SupabaseClient client, String businessId) async {
    final owner = AppDatabase.instance.accountId;
    // Read again when a change was sent meanwhile: the answer may predate it.
    for (var attempt = 0; attempt < 3; attempt++) {
      final edits = PendingSettings.changes.value;
      final results = await Future.wait<dynamic>([
        client
            .from('business_automation_settings')
            .select()
            .eq('business_id', businessId)
            .maybeSingle()
            .timeout(_timeout),
        client
            .from('automation_rules')
            .select()
            .eq('business_id', businessId)
            .order('created_at')
            .timeout(_timeout),
      ]);
      await SavedPages.write(owner, _key(businessId), {
        'settings': results[0],
        'rules': results[1],
      });
      if (edits == PendingSettings.changes.value) return;
    }
  }

  /// Null until the page was read from the server once: defaults must not be
  /// edited, they would replace what the store really has.
  static Future<AutomationPage?> saved(String businessId) async {
    final owner = AppDatabase.instance.accountId;
    final page = await SavedPages.read(_key(businessId));
    if (owner == null || page == null) return null;
    var settings = page['settings'] == null
        ? null
        : Map<String, dynamic>.from(page['settings'] as Map);
    final rules = SavedPages.rows(page['rules']);
    final refusals = <(String, String)>[];
    for (final item in await const PendingSettings().list(owner)) {
      final general = item.key == SettingsSync.automationKey(businessId);
      final id = item.key.startsWith('rule:') ? item.key.substring(5) : null;
      final index = id == null ? -1 : rules.indexWhere((r) => r['id'] == id);
      final here = item.fields['business_id'] == businessId;
      if (!general && index < 0 && !here) continue;
      if (item.refused) {
        refusals.add((item.key, item.error!));
      } else if (general) {
        settings = {...?settings, ...item.fields};
      } else if (index >= 0) {
        rules[index] = {...rules[index], ...item.fields};
      } else if (item.fields[SettingsSync.newRule] == true) {
        rules.add({...item.fields, 'id': id});
      }
    }
    return AutomationPage(settings: settings, rules: rules, refusals: refusals);
  }

  /// Puts accepted general settings into the saved copy, so they do not fall
  /// back to the old values before the next successful read.
  static Future<void> remember(
    String businessId, {
    required Map<String, dynamic> settings,
  }) => _change(
    businessId,
    (page) => {
      ...page,
      'settings': {...?(page['settings'] as Map?), ...settings},
    },
  );

  /// The same for one reminder rule; [rule] carries its `business_id`.
  static Future<void> rememberRule(Map<String, dynamic> rule) async {
    final businessId = rule['business_id'] as String?;
    if (businessId == null) return;
    await _change(businessId, (page) {
      final rules = SavedPages.rows(page['rules']);
      final index = rules.indexWhere((r) => r['id'] == rule['id']);
      if (index >= 0) {
        rules[index] = {...rules[index], ...rule};
      } else {
        rules.add(rule);
      }
      return {...page, 'rules': rules};
    });
  }

  static Future<void> _change(
    String businessId,
    Map<String, dynamic> Function(Map<String, dynamic> page) change,
  ) async {
    final owner = AppDatabase.instance.accountId;
    final page = await SavedPages.read(_key(businessId));
    if (page != null) {
      await SavedPages.write(owner, _key(businessId), change(page));
    }
  }
}

/// The advanced accounting reports, kept for reading without internet.
class AccountingPage {
  const AccountingPage({
    required this.trialBalance,
    required this.reconciliation,
    required this.journals,
    required this.accounts,
    required this.periods,
  });

  factory AccountingPage._fromMap(Map<String, dynamic> map) => AccountingPage(
    trialBalance: SavedPages.rows(map['trial']),
    reconciliation: SavedPages.rows(map['reconciliation']),
    journals: SavedPages.rows(map['journals']),
    accounts: SavedPages.rows(map['accounts']),
    periods: SavedPages.rows(map['periods']),
  );

  static const pageSize = 40;
  static bool _supportsReversal = true;
  static const _journalColumns =
      'id, entry_number, source_type, source_reference, entry_date, '
      'description, status, posted_at, currency_code, ';
  static const _lineColumns =
      'journal_entry_lines(line_number, account_id, description, debit_amount, credit_amount)';

  final List<Map<String, dynamic>> trialBalance,
      reconciliation,
      journals,
      accounts,
      periods;

  static String _key(String businessId) => 'accounting:$businessId';

  static Future<AccountingPage?> saved(String businessId) async {
    final page = await SavedPages.read(_key(businessId));
    return page == null ? null : AccountingPage._fromMap(page);
  }

  static Future<AccountingPage> refresh(
    SupabaseClient client,
    String businessId,
  ) async {
    final owner = AppDatabase.instance.accountId;
    Future<dynamic> table(String name, {String? order, bool newest = false}) {
      final query = client.from(name).select().eq('business_id', businessId);
      return order == null
          ? query.timeout(_timeout)
          : query.order(order, ascending: !newest).timeout(_timeout);
    }

    final results = await Future.wait<dynamic>([
      table('account_trial_balance', order: 'account_code'),
      table('accounting_reconciliation'),
      journalPage(client, businessId, offset: 0),
      table('chart_of_accounts', order: 'account_code'),
      table('accounting_periods', order: 'period_end', newest: true),
    ]);
    final map = {
      'trial': results[0],
      'reconciliation': results[1],
      'journals': results[2],
      'accounts': results[3],
      'periods': results[4],
    };
    await SavedPages.write(owner, _key(businessId), map);
    return AccountingPage._fromMap(map);
  }

  static Future<List<Map<String, dynamic>>> journalPage(
    SupabaseClient client,
    String businessId, {
    required int offset,
  }) async {
    Future<List<Map<String, dynamic>>> run(String columns) => client
        .from('journal_entries')
        .select(columns)
        .eq('business_id', businessId)
        .order('entry_number', ascending: false)
        .range(offset, offset + pageSize - 1)
        .timeout(_timeout);

    if (_supportsReversal) {
      try {
        return await run(
          '${_journalColumns}reversal_of_journal_entry_id, $_lineColumns',
        );
      } on PostgrestException catch (e) {
        if (!e.message.contains('reversal_of_journal_entry_id')) rethrow;
        _supportsReversal = false;
      }
    }
    return run('$_journalColumns$_lineColumns');
  }
}
