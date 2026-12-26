import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/core/database/account_local_store.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/core/database/pending_settings.dart';
import 'package:muthbat/core/database/saved_pages.dart';
import 'package:muthbat/core/sync/settings_sync.dart';
import 'package:muthbat/features/profiles/data/profile_sharing.dart';

import 'profiles_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final server = ProfilesServer();
  const store = PendingSettings();

  setUpAll(server.start);
  setUp(() async {
    await AppDatabase.instance.bindAccount(profilesUser);
    await store.forget(profilesUser, SettingsSync.sharingKey);
    await SavedPages.write(profilesUser, 'profile-sharing', {});
    server.calls.clear();
    server.answer = (_) async => ProfilesServer.reply(true);
  });

  Future<void> flush() =>
      SettingsSync.flush(profilesUser, client: server.client);

  test('nothing is known before the first read', () async {
    expect(await ProfileSharing.saved(), isNull);
  });

  test('the server answer is kept for opening offline', () async {
    server.answer = (_) async =>
        ProfilesServer.reply({'answered': false, 'shared': false});
    await ProfileSharing.refresh(server.client);
    final saved = await ProfileSharing.saved();
    expect((saved?.answered, saved?.shared), (false, false));
    expect(server.calls.single.url.path, endsWith('/rpc/my_profile_sharing'));
  });

  test('turning it on offline is shown at once and sent later', () async {
    expect(await ProfileSharing.set(true), isNull);
    var saved = await ProfileSharing.saved();
    expect((saved?.answered, saved?.shared), (true, true));

    server.answer = (_) async => throw const SocketException('offline');
    await flush();
    expect((await ProfileSharing.saved())?.shared, isTrue);

    server.answer = (_) async => ProfilesServer.reply(true);
    server.calls.clear();
    await flush();
    await flush();
    expect(server.calls, hasLength(1));
    expect(server.calls.single.url.path, endsWith('/rpc/set_profile_sharing'));
    expect(jsonDecode(server.calls.single.body), {
      'p_shared': true,
      'p_text_version': '2026-12-26',
      'p_seconds_ago': inInclusiveRange(0, 60),
    });
    saved = await ProfileSharing.saved();
    expect((saved?.answered, saved?.shared), (true, true));
    expect(await store.read(profilesUser, SettingsSync.sharingKey), isNull);
  });

  test(
    'a refused change goes back to the server value and keeps the reason',
    () async {
      server.answer = (_) async =>
          ProfilesServer.reply({'answered': true, 'shared': false});
      await ProfileSharing.refresh(server.client);
      await ProfileSharing.set(true);
      server.answer = (_) async => ProfilesServer.refused();
      await flush();
      final saved = await ProfileSharing.saved();
      expect((saved?.answered, saved?.shared), (true, false));
      expect(saved?.refusal, isNotEmpty);
    },
  );

  test('only the last of two offline choices is sent', () async {
    await ProfileSharing.set(true);
    await ProfileSharing.set(false);
    server.answer = (_) async => ProfilesServer.reply(false);
    await flush();
    expect(server.calls, hasLength(1));
    expect(jsonDecode(server.calls.single.body)['p_shared'], isFalse);
    expect((await ProfileSharing.saved())?.shared, isFalse);
  });

  test('an old choice the server passes over takes the newer answer', () async {
    await ProfileSharing.set(true);
    final waiting = await store.read(profilesUser, SettingsSync.sharingKey);
    // Chosen two days ago; another phone said no since.
    final db = await accountLocalDatabase(profilesUser);
    await db.update('pending_settings', {
      'revision': waiting!.revision - const Duration(days: 2).inMicroseconds,
    });
    server.answer = (_) async => ProfilesServer.reply(false);
    await flush();
    expect(
      jsonDecode(server.calls.single.body)['p_seconds_ago'],
      inInclusiveRange(172800, 172860),
    );
    final saved = await ProfileSharing.saved();
    expect((saved?.answered, saved?.shared), (true, false));
  });

  test('a choice not sent yet says so', () async {
    await ProfileSharing.set(false);
    expect((await ProfileSharing.saved())?.waiting, isTrue);
    server.answer = (_) async => ProfilesServer.reply(false);
    await flush();
    expect((await ProfileSharing.saved())?.waiting, isFalse);
  });

  test('the choice goes before other settings that may be stuck', () async {
    await store.save(profilesUser, SettingsSync.profileKey, {'city': 'عدن'});
    await ProfileSharing.set(false);
    server.answer = (_) async => throw const SocketException('offline');
    await flush();
    expect(server.calls.first.url.path, endsWith('/rpc/set_profile_sharing'));
    await store.forget(profilesUser, SettingsSync.profileKey);
  });

  test('without a session nothing is read', () async {
    await expectLater(
      ProfileSharing.refresh(server.signedOut),
      throwsStateError,
    );
    expect(server.calls, isEmpty);
  });

  test(
    'a read that started before a change does not bring the old value back',
    () async {
      server.answer = (request) async {
        if (request.url.path.endsWith('my_profile_sharing') &&
            server.calls.length == 1) {
          await ProfileSharing.set(true);
          await store.forget(profilesUser, SettingsSync.sharingKey);
          return ProfilesServer.reply({'answered': false, 'shared': false});
        }
        return ProfilesServer.reply({'answered': true, 'shared': true});
      };
      await ProfileSharing.refresh(server.client);
      expect((await ProfileSharing.saved())?.shared, isTrue);
    },
  );
}
