import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/features/support/data/darai_chat_client.dart';

void main() {
  DaraiChatConfig? resolve(
    String env, {
    String url = '',
    String cId = '',
    String appId = '',
  }) => DaraiChatConfig.resolve(
    appEnv: env,
    baseUrl: url,
    cId: cId,
    appId: appId,
  );

  test('only dev builds fall back to the development support channel', () {
    expect(resolve('dev')?.baseUrl, 'https://devdarai.prideidea.com');
    expect(resolve('staging'), isNull);
    expect(resolve('prod'), isNull);
  });

  test('production uses an injected channel and never the dev server', () {
    final config = resolve(
      'prod',
      url: 'https://support.example.com',
      cId: 'c1',
      appId: 'a1',
    );
    expect(config?.baseUrl, 'https://support.example.com');
    expect(config?.cId, 'c1');
    expect(
      resolve(
        'prod',
        url: 'https://devdarai.prideidea.com',
        cId: 'c1',
        appId: 'a1',
      ),
      isNull,
    );
    expect(
      resolve('prod', url: 'http://support.example.com', cId: 'c', appId: 'a'),
      isNull,
    );
    expect(resolve('prod', url: 'https://support.example.com'), isNull);
  });
}
