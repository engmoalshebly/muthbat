import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/core/services/app_version_gate.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const policy = AppVersionPolicy(
    minBuild: 6105,
    latestBuild: 6110,
    updateUrl: 'https://example.test/muthbat-6110.apk',
    message: 'حدّث الآن',
  );
  Map<String, Object?> answer({
    int min = 6105,
    int latest = 6110,
    String? url = 'https://example.test/muthbat-6110.apk',
    String? message = 'حدّث الآن',
  }) => {
    'minBuild': min,
    'latestBuild': latest,
    'updateUrl': url,
    'message': message,
  };

  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('the decision', () {
    test('a build below the minimum must update', () {
      expect(appVersionStatus(6104, policy), AppVersionStatus.updateRequired);
      expect(appVersionStatus(1, policy), AppVersionStatus.updateRequired);
    });

    test('the minimum itself is accepted, and hears of the newer build', () {
      expect(appVersionStatus(6105, policy), AppVersionStatus.updateAvailable);
      expect(appVersionStatus(6109, policy), AppVersionStatus.updateAvailable);
    });

    test('the newest build and anything above it have nothing to do', () {
      expect(appVersionStatus(6110, policy), AppVersionStatus.ok);
      expect(appVersionStatus(7000, policy), AppVersionStatus.ok);
    });

    test('an unknown build is never too old', () {
      expect(appVersionStatus(0, policy), AppVersionStatus.ok);
      expect(appVersionStatus(-1, policy), AppVersionStatus.ok);
    });

    test('without a policy nothing is asked', () {
      expect(appVersionStatus(6104, null), AppVersionStatus.ok);
    });

    test('the policy as shipped asks nothing of any build', () {
      const shipped = AppVersionPolicy(minBuild: 0, latestBuild: 0);
      expect(appVersionStatus(1, shipped), AppVersionStatus.ok);
      expect(appVersionStatus(6109, shipped), AppVersionStatus.ok);
    });
  });

  group('reading the server answer', () {
    test('a full answer is kept as given', () {
      expect(AppVersionPolicy.tryParse(answer()), policy);
      expect(
        policy.updateUri,
        Uri.parse('https://example.test/muthbat-6110.apk'),
      );
    });

    test('empty text and a missing link are nothing', () {
      final parsed = AppVersionPolicy.tryParse(
        answer(url: null, message: '  '),
      )!;
      expect(parsed.updateUrl, isNull);
      expect(parsed.updateUri, isNull);
      expect(parsed.message, isNull);
    });

    test('only an https link is ever opened', () {
      for (final link in [
        'http://example.test/muthbat.apk',
        'market://details?id=com.muthbat.muthbat',
        'javascript:alert(1)',
        'https://',
        'not a link',
      ]) {
        expect(
          AppVersionPolicy.tryParse(answer(url: link))!.updateUri,
          isNull,
          reason: link,
        );
      }
    });

    test('an over-long message is cut, not refused', () {
      final parsed = AppVersionPolicy.tryParse(answer(message: 'ت' * 400))!;
      expect(parsed.message, hasLength(300));
    });

    test('anything that is not a policy is no policy', () {
      expect(AppVersionPolicy.tryParse(null), isNull);
      expect(AppVersionPolicy.tryParse('6105'), isNull);
      expect(AppVersionPolicy.tryParse(const <Object?>[]), isNull);
      expect(AppVersionPolicy.tryParse({'minBuild': 6105}), isNull);
      expect(
        AppVersionPolicy.tryParse({'minBuild': '6105', 'latestBuild': 6110}),
        isNull,
      );
      expect(AppVersionPolicy.tryParse(answer(min: -1)), isNull);
    });
  });

  group('the gate', () {
    var now = DateTime.utc(2026, 12, 24, 8);
    var calls = 0;
    final platforms = <String>{};
    Object? served;
    Object? failure;

    AppVersionGate gate({int build = 6104, bool Function()? hasSession}) {
      final gate = AppVersionGate.forTesting(
        build: build,
        now: () => now,
        hasSession: hasSession,
        fetch: (platform) async {
          calls++;
          platforms.add(platform);
          if (failure != null) throw failure!;
          return served;
        },
      );
      addTearDown(gate.dispose);
      return gate;
    }

    setUp(() {
      now = DateTime.utc(2026, 12, 24, 8);
      calls = 0;
      platforms.clear();
      served = answer();
      failure = null;
    });

    test(
      'knows nothing, and blocks nothing, before the first answer',
      () async {
        final fresh = gate();
        await fresh.load();
        expect(fresh.policy, isNull);
        expect(fresh.status, AppVersionStatus.ok);
        expect(fresh.syncBlocked, isFalse);
        expect(fresh.showRequiredPage, isFalse);
        expect(fresh.showUpdateNotice, isFalse);
      },
    );

    test(
      'an answer is remembered for the next start without internet',
      () async {
        final online = gate();
        var changes = 0;
        online.addListener(() => changes++);
        await online.refresh();
        expect(platforms, {'android'});
        expect(online.policy, policy);
        expect(online.status, AppVersionStatus.updateRequired);
        expect(changes, greaterThan(0));

        final prefs = await SharedPreferences.getInstance();
        expect(
          jsonDecode(prefs.getString(AppVersionGate.policyKey)!),
          answer(),
        );

        // The next start: no internet, the same decision.
        failure = const SocketException('Failed host lookup');
        final offline = gate();
        await offline.load();
        expect(offline.policy, policy);
        expect(offline.syncBlocked, isTrue);
        expect(offline.showRequiredPage, isTrue);
      },
    );

    test('the server is asked at most once every 6 hours', () async {
      final current = gate(build: 6109);
      await current.refresh();
      expect(calls, 1);

      now = now.add(const Duration(hours: 5, minutes: 59));
      await current.refresh();
      expect(calls, 1);

      now = now.add(const Duration(minutes: 1));
      await current.refresh();
      expect(calls, 2);
    });

    test('the 6 hours also hold across a restart', () async {
      await gate(build: 6109).refresh();
      expect(calls, 1);

      now = now.add(const Duration(hours: 3));
      await gate(build: 6109).refresh();
      expect(calls, 1);

      now = now.add(const Duration(hours: 3));
      await gate(build: 6109).refresh();
      expect(calls, 2);
    });

    test('a clock set back does not postpone the next read', () async {
      final current = gate(build: 6109);
      await current.refresh();
      now = now.subtract(const Duration(days: 2));
      await current.refresh();
      expect(calls, 2);
    });

    test(
      'a refused build asks again after 15 minutes, to be let back in',
      () async {
        final refused = gate();
        await refused.refresh();
        expect(refused.syncBlocked, isTrue);

        now = now.add(const Duration(minutes: 14));
        await refused.refresh();
        expect(calls, 1);

        served = answer(min: 6000);
        now = now.add(const Duration(minutes: 1));
        await refused.refresh();
        expect(calls, 2);
        expect(refused.syncBlocked, isFalse);
        expect(refused.status, AppVersionStatus.updateAvailable);
      },
    );

    test('a failed read is silent and keeps the remembered answer', () async {
      final current = gate();
      await current.refresh();
      now = now.add(AppVersionGate.refreshInterval);

      for (final error in <Object>[
        const SocketException('Failed host lookup'),
        TimeoutException('slow'),
        StateError('unexpected'),
      ]) {
        failure = error;
        now = now.add(AppVersionGate.retryAfterFailure);
        await expectLater(current.refresh(), completes);
        expect(current.policy, policy, reason: '$error');
      }
      expect(calls, 4);
    });

    test('a failed read is tried again after 5 minutes, not 6 hours', () async {
      failure = const SocketException('Failed host lookup');
      final current = gate();
      await current.refresh();
      expect(calls, 1);
      expect(current.policy, isNull);

      now = now.add(const Duration(minutes: 4));
      await current.refresh();
      expect(calls, 1);

      failure = null;
      now = now.add(const Duration(minutes: 1));
      await current.refresh();
      expect(calls, 2);
      expect(current.policy, policy);
    });

    test('an answer that is not a policy changes nothing', () async {
      final current = gate();
      await current.refresh();
      served = {'error': 'unexpected'};
      now = now.add(AppVersionGate.refreshInterval);
      await current.refresh();
      expect(calls, 2);
      expect(current.policy, policy);
      expect(current.syncBlocked, isTrue);
    });

    test('nothing is asked without a session', () async {
      final signedOut = gate(hasSession: () => false);
      await signedOut.refresh(force: true);
      expect(calls, 0);
      expect(signedOut.status, AppVersionStatus.ok);
    });

    test('an unknown build is never judged and never asks', () async {
      SharedPreferences.setMockInitialValues({
        AppVersionGate.policyKey: jsonEncode(answer(min: 9999, latest: 9999)),
      });
      final unknown = gate(build: 0);
      await unknown.load();
      await unknown.refresh(force: true);
      expect(calls, 0);
      expect(unknown.status, AppVersionStatus.ok);
      expect(unknown.syncBlocked, isFalse);
    });

    test('a damaged saved policy is ignored', () async {
      SharedPreferences.setMockInitialValues({
        AppVersionGate.policyKey: '{not json',
        AppVersionGate.checkedAtKey: now.millisecondsSinceEpoch,
      });
      final current = gate();
      await current.load();
      expect(current.policy, isNull);
      expect(current.status, AppVersionStatus.ok);
      // And it is replaced at the first chance.
      await current.refresh();
      expect(calls, 1);
      expect(current.policy, policy);
    });

    test(
      'passing the update page lasts for this run and never frees sync',
      () async {
        final refused = gate();
        await refused.refresh();
        expect(refused.showRequiredPage, isTrue);

        refused.continueWithoutSync();
        expect(refused.showRequiredPage, isFalse);
        expect(refused.syncBlocked, isTrue);

        // A new run shows the page again.
        final restarted = gate();
        await restarted.load();
        expect(restarted.showRequiredPage, isTrue);
      },
    );

    test(
      'the newer-build notice is shown once for each newest build',
      () async {
        final current = gate(build: 6109);
        await current.refresh();
        expect(current.status, AppVersionStatus.updateAvailable);
        expect(current.showUpdateNotice, isTrue);
        expect(current.syncBlocked, isFalse);

        await current.dismissUpdateNotice();
        expect(current.showUpdateNotice, isFalse);

        // Closed for good, also after a restart.
        final restarted = gate(build: 6109);
        await restarted.load();
        expect(restarted.status, AppVersionStatus.updateAvailable);
        expect(restarted.showUpdateNotice, isFalse);

        // A newer build still is news.
        served = answer(latest: 6111);
        now = now.add(AppVersionGate.refreshInterval);
        await restarted.refresh();
        expect(restarted.showUpdateNotice, isTrue);
      },
    );

    test(
      'an updated app is let in at once from the remembered policy',
      () async {
        await gate().refresh();
        final updated = gate(build: 6110);
        await updated.load();
        expect(updated.status, AppVersionStatus.ok);
        expect(updated.syncBlocked, isFalse);
        expect(updated.showUpdateNotice, isFalse);
      },
    );
  });
}
