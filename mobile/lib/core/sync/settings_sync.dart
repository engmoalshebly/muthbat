import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../config/supabase_config.dart';
import '../database/app_database.dart';
import '../database/pending_settings.dart';
import '../security/cloud_session.dart';
import '../services/cloud_error_text.dart';
import '../services/user_avatar_service.dart';
import '../../features/merchant/data/settings_pages.dart';
import '../../features/profiles/data/profile_sharing.dart';
import 'sync_engine.dart';

/// Sends setting changes kept in [PendingSettings] when the server is
/// reachable. A lost connection leaves them waiting; a refusal is kept with
/// its reason and never repeated.
class SettingsSync {
  SettingsSync._();

  static const profileKey = 'profile';
  static const avatarKey = 'avatar';
  static const sharingKey = 'profile-sharing';
  static String automationKey(String serverBusinessId) =>
      'automation:$serverBusinessId';
  static String ruleKey(String ruleId) => 'rule:$ruleId';

  /// Marks a rule added on this device that the server does not have yet.
  static const newRule = '_new';

  static const _store = PendingSettings();
  static const _timeout = Duration(seconds: 15);
  static Future<void>? _running;
  static String? _runningOwner;

  /// Saves on this device first, then gives the server a moment to answer so
  /// a refusal can be told at once. [saved] runs in between, to show the
  /// change. Returns the refusal's reason, or null.
  static Future<String?> saveAndSend(
    String owner,
    String key,
    Map<String, dynamic> fields, {
    Map<String, dynamic> previous = const {},
    Future<void> Function()? saved,
  }) async {
    await _store.save(owner, key, fields, previous: previous);
    await saved?.call();
    await flush(owner).timeout(const Duration(seconds: 4), onTimeout: () {});
    if (AppDatabase.instance.accountId != owner) return null;
    return (await _store.read(owner, key))?.error;
  }

  /// Never throws. Joins a run in progress, then sends what it missed.
  static Future<void> flush(String owner, {SupabaseClient? client}) async {
    final running = _running;
    if (running != null) {
      await running;
      if (_runningOwner == owner && !await _hasWaiting(owner)) return;
    }
    if (_running != null) return _running;
    _runningOwner = owner;
    final run = _flush(owner, client);
    _running = run;
    try {
      await run;
    } finally {
      if (identical(_running, run)) _running = null;
    }
  }

  static Future<bool> _hasWaiting(String owner) async {
    try {
      return (await _store.list(owner)).any((item) => !item.refused);
    } catch (_) {
      return false;
    }
  }

  static Future<void> _flush(String owner, SupabaseClient? injected) async {
    try {
      if (injected == null && !SupabaseConfig.cloudReady) return;
      final client = injected ?? Supabase.instance.client;
      bool current() =>
          AppDatabase.instance.accountId == owner &&
          canUseCloudSession(client.auth.currentSession, owner);
      if (!current()) return;
      final items = await _store.list(owner);
      // Consent first: a photo that cannot be sent must not hold it back.
      for (final item in [
        ...items.where((item) => item.key == sharingKey),
        ...items.where((item) => item.key != sharingKey),
      ]) {
        if (item.refused) continue;
        if (!current()) return;
        try {
          await _send(client, owner, item);
          if (AppDatabase.instance.accountId != owner) return;
          await _remember(owner, item);
          await _store.sent(owner, item);
        } catch (e) {
          debugPrint('[SettingsSync] ${item.key.split(':').first}: $e');
          if (isWaitingForConnection(e)) return;
          if (AppDatabase.instance.accountId != owner) return;
          if (_isRefusal(e)) await _refuse(owner, item, cloudErrorText(e));
        }
      }
    } catch (e) {
      debugPrint('[SettingsSync] deferred: $e');
    }
  }

  /// The saved page takes the accepted values before the change is forgotten.
  static Future<void> _remember(String owner, PendingSetting item) async {
    final fields = {...item.fields}..remove(newRule);
    if (item.key.startsWith('automation:')) {
      await AutomationPage.remember(
        item.key.substring('automation:'.length),
        settings: fields,
      );
    } else if (item.key.startsWith('rule:')) {
      final id = item.key.substring('rule:'.length);
      await AutomationPage.rememberRule({...fields, 'id': id});
    }
  }

  static bool _isRefusal(Object e) => e is StorageException
      ? const {'400', '403', '413', '415', '422'}.contains(e.statusCode)
      : classifySyncError(e).kind == SyncErrorClass.permanent;

  static Future<void> _refuse(
    String owner,
    PendingSetting item,
    String reason,
  ) async {
    if (!await _store.refuse(owner, item, reason)) return;
    if (item.key == profileKey || item.key == avatarKey) {
      // The screen goes back to what the server still has.
      await AppDatabase.instance.updateProfileFields(owner, item.previous);
    }
  }

  static Future<void> _send(
    SupabaseClient client,
    String owner,
    PendingSetting item,
  ) async {
    void accepted(List<Map<String, dynamic>> rows) {
      // Row security skips a row silently: no row back is a refusal.
      if (rows.isEmpty) {
        throw const PostgrestException(
          message: 'Not authorized',
          code: '42501',
        );
      }
    }

    if (item.key == profileKey) {
      accepted(
        await client
            .from('profiles')
            .update(item.fields)
            .eq('id', owner)
            .select('id')
            .timeout(_timeout),
      );
    } else if (item.key == avatarKey) {
      await UserAvatarService.uploadSaved(
        client,
        userId: owner,
        path: item.fields['avatar_path'] as String,
      );
    } else if (item.key == sharingKey) {
      final waited = DateTime.now().microsecondsSinceEpoch - item.revision;
      final shared = await client
          .rpc(
            'set_profile_sharing',
            params: {
              ...item.fields,
              'p_seconds_ago': waited > 0
                  ? waited ~/ Duration.microsecondsPerSecond
                  : 0,
            },
          )
          .timeout(_timeout);
      // Not always what was sent: a newer choice from another phone stays.
      await ProfileSharing.remember(owner, shared == true);
    } else if (item.key.startsWith('automation:')) {
      await client
          .from('business_automation_settings')
          .upsert({
            'business_id': item.key.substring('automation:'.length),
            ...item.fields,
          })
          .timeout(_timeout);
    } else if (item.key.startsWith('rule:')) {
      final id = item.key.substring('rule:'.length);
      final fields = {...item.fields};
      if (fields.remove(newRule) == true) {
        try {
          await client
              .from('automation_rules')
              .insert({...fields, 'id': id})
              .timeout(_timeout);
          return;
        } on PostgrestException catch (e) {
          // Stored by an earlier try whose answer was lost, or the store has
          // this kind of rule already: bring that one up to date.
          if (e.code != '23505') rethrow;
        }
        accepted(
          await client
              .from('automation_rules')
              .update({
                for (final k in const [
                  'offset_days',
                  'message_template',
                  'is_active',
                ])
                  k: fields[k],
              })
              .eq('business_id', fields['business_id'] as String)
              .eq('rule_key', fields['rule_key'] as String)
              .select('id')
              .timeout(_timeout),
        );
        return;
      }
      accepted(
        await client
            .from('automation_rules')
            .update(fields..remove('business_id'))
            .eq('id', id)
            .select('id')
            .timeout(_timeout),
      );
    }
  }
}
