import 'dart:async';
import 'dart:io';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../security/cloud_session.dart';

/// Whether [error] means the server could not be reached.
bool isNetworkError(Object error) {
  if (error is SocketException ||
      error is TimeoutException ||
      error is HttpException ||
      error is TlsException ||
      error is AuthRetryableFetchException ||
      error is FunctionsFetchException) {
    return true;
  }
  final message = error is AuthException ? error.message : error.toString();
  return message.contains('Failed host lookup') ||
      message.contains('SocketException') ||
      message.contains('ClientException') ||
      message.contains('Connection refused') ||
      message.contains('Connection reset') ||
      message.contains('Connection closed') ||
      message.contains('Connection failed') ||
      message.contains('Connection timed out');
}

/// Nothing was refused: the server could not be reached, or the session waits
/// to be renewed. Saved data stays on screen and no error is shown for it.
bool isWaitingForConnection(Object error) =>
    isNetworkError(error) ||
    error is CloudSessionRequired ||
    (error is StorageException &&
        (error.statusCode == '401' ||
            error.message.toLowerCase().contains('jwt') ||
            error.message.contains('"exp" claim'))) ||
    (error is PostgrestException &&
        (error.code == 'PGRST301' ||
            error.code == 'PGRST303' ||
            error.message.contains('JWT expired')));

/// Converts server/network failures of online-only features to Arabic text.
///
/// [known] maps a fragment of the server's exception message to the Arabic
/// explanation shown to the user; the first matching fragment wins.
String cloudErrorText(
  Object error, {
  Map<String, String> known = const {},
  String fallback = 'تعذر إتمام العملية. أعد المحاولة.',
}) {
  if (error is SocketException ||
      error is TimeoutException ||
      error is HttpException) {
    return 'تعذر الاتصال بالخادم. تحقق من الإنترنت وأعد المحاولة.';
  }
  final message = switch (error) {
    PostgrestException e => '${e.message} ${e.details ?? ''} ${e.hint ?? ''}',
    AuthException e => e.message,
    _ => error.toString(),
  };
  for (final item in known.entries) {
    if (message.contains(item.key)) return item.value;
  }
  if (message.contains('store_suspended')) {
    return 'المتجر موقوف مؤقتًا من إدارة المنصة. تواصل مع الدعم.';
  }
  if (message.contains('plan_feature_unavailable')) {
    return 'هذه الميزة غير متاحة في خطة المتجر الحالية. يمكن لمالك المتجر الترقية من «خطتي».';
  }
  if (message.contains('plan_limit_reached') ||
      (error is PostgrestException && error.code == 'PLN01')) {
    return 'وصلت إلى حد خطتك الحالية. يمكنك الترقية من «خطتي» لإضافة المزيد.';
  }
  if (message.contains('Authentication required') ||
      message.contains('JWT') ||
      message.contains('42501') ||
      message.contains('Not authorized')) {
    return 'لا تملك صلاحية تنفيذ هذا الإجراء، أو انتهت الجلسة. أعد تسجيل الدخول.';
  }
  if (message.contains('Failed host lookup') ||
      message.contains('ClientException') ||
      message.contains('Connection')) {
    return 'تعذر الاتصال بالخادم. تحقق من الإنترنت وأعد المحاولة.';
  }
  return fallback;
}
