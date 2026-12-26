import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/database/app_database.dart';
import '../../../core/database/pending_settings.dart';
import '../../../core/database/saved_pages.dart';
import '../../../core/sync/settings_sync.dart';

/// Whether the customer lets linked stores see their name, photo and city.
///
/// The server decides what stores see; this is its last answer with a choice
/// still waiting to be sent on top of it.
class ProfileSharing {
  const ProfileSharing({
    required this.answered,
    required this.shared,
    this.refusal,
  });

  /// Version of the text the person agrees to.
  static const textVersion = '2026-12-26';
  static const _page = 'profile-sharing';
  static const _timeout = Duration(seconds: 15);

  final bool answered;
  final bool shared;

  /// Why the server refused the last choice; the values above are its own.
  final String? refusal;

  /// Null while neither the server nor the person has answered here.
  static Future<ProfileSharing?> saved() async {
    final owner = AppDatabase.instance.accountId;
    if (owner == null) return null;
    final page = await SavedPages.read(_page);
    final change = await const PendingSettings().read(
      owner,
      SettingsSync.sharingKey,
    );
    if (change != null && !change.refused) {
      return ProfileSharing(
        answered: true,
        shared: change.fields['p_shared'] == true,
      );
    }
    if (page?['answered'] is! bool) return null;
    return ProfileSharing(
      answered: page!['answered'] == true,
      shared: page['shared'] == true,
      refusal: change?.error,
    );
  }

  static Future<void> refresh(SupabaseClient client) async {
    final owner = AppDatabase.instance.accountId;
    // Read again when a change was sent meanwhile: the answer may predate it.
    for (var attempt = 0; attempt < 3; attempt++) {
      final edits = PendingSettings.changes.value;
      final answer = await client.rpc('my_profile_sharing').timeout(_timeout);
      if (edits != PendingSettings.changes.value) continue;
      await SavedPages.write(
        owner,
        _page,
        Map<String, dynamic>.from(answer as Map),
      );
      return;
    }
  }

  /// Saved on this device at once and sent when there is internet. Returns
  /// the reason when the server refuses, or null.
  static Future<String?> set(bool shared) async {
    final owner = AppDatabase.instance.accountId;
    if (owner == null) return 'سجّل الدخول أولًا.';
    return SettingsSync.saveAndSend(owner, SettingsSync.sharingKey, {
      'p_shared': shared,
      'p_text_version': textVersion,
    });
  }

  /// Keeps a choice the server accepted.
  static Future<void> remember(String owner, bool shared) =>
      SavedPages.write(owner, _page, {'answered': true, 'shared': shared});
}
