import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/core/services/app_build_info.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('muthbat/app_info');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    AppBuildInfo.debugSetCurrent(AppBuildInfo.unknown);
  });

  test('reads the installed version from the device', () async {
    final asked = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      asked.add(call.method);
      return {'versionName': '0.2.25', 'versionCode': 6109};
    });

    final build = await AppBuildInfo.load();

    expect(asked, ['getBuildInfo']);
    expect(build.buildNumber, 6109);
    expect(build.versionName, '0.2.25');
    expect(build.isKnown, isTrue);
    expect(AppBuildInfo.current, same(build));
    expect(build.requestHeaders, {
      'X-App-Build': '6109',
      'X-App-Version': '0.2.25',
    });
  });

  test('is unknown, not an error, when the device does not answer', () async {
    final build = await AppBuildInfo.load();
    expect(build.buildNumber, 0);
    expect(build.isKnown, isFalse);
    expect(build.requestHeaders, isEmpty);
  });

  test('is unknown when the answer is not a version', () async {
    for (final answer in <Object?>[
      null,
      <String, Object?>{},
      {'versionName': '0.2.25', 'versionCode': '6109'},
      {'versionName': '0.2.25', 'versionCode': -3},
    ]) {
      messenger.setMockMethodCallHandler(channel, (call) async => answer);
      expect((await AppBuildInfo.load()).isKnown, isFalse, reason: '$answer');
    }
  });

  test('other platforms are not asked and stay unknown', () async {
    var asked = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      asked++;
      return {'versionName': '0.2.25', 'versionCode': 6109};
    });
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    try {
      expect((await AppBuildInfo.load()).isKnown, isFalse);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
    expect(asked, 0);
  });

  test('a version name that cannot be a header is left out', () {
    const odd = AppBuildInfo(versionName: 'الإصدار ٢\n', buildNumber: 6109);
    expect(odd.requestHeaders, {'X-App-Build': '6109'});
    const unnamed = AppBuildInfo(versionName: '', buildNumber: 6109);
    expect(unnamed.requestHeaders, {'X-App-Build': '6109'});
    const suffixed = AppBuildInfo(
      versionName: '0.2.25-staging+1',
      buildNumber: 6109,
    );
    expect(suffixed.requestHeaders['X-App-Version'], '0.2.25-staging+1');
  });
}
