import 'package:darai_chat/darai_chat.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Darai's test server. A production build must never talk to it.
const _developmentHost = 'devdarai.prideidea.com';

/// The assistant's channel for this build, or null when none is configured;
/// the assistant is then not offered anywhere. The three values identify the
/// channel and are not secrets.
DaraiChatConfig? resolveAssistantChannel({
  required String appEnv,
  required String baseUrl,
  required String channelId,
  required String appId,
}) {
  final config = DaraiChatConfig(
    baseUrl: baseUrl,
    cId: channelId,
    appId: appId,
  );
  try {
    config.validate();
  } on FormatException {
    return null;
  }
  if (appEnv == 'prod' && Uri.parse(baseUrl).host == _developmentHost) {
    return null;
  }
  return config;
}

final DaraiChatConfig? assistantChannel = resolveAssistantChannel(
  appEnv: const String.fromEnvironment('APP_ENV', defaultValue: 'dev'),
  baseUrl: const String.fromEnvironment('DARAI_BASE_URL'),
  channelId: const String.fromEnvironment('DARAI_CHANNEL_ID'),
  appId: const String.fromEnvironment('DARAI_APP_ID'),
);

final assistantChannelProvider = Provider<DaraiChatConfig?>(
  (_) => assistantChannel,
);
