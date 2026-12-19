import 'dart:typed_data';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Each immutable request path can safely be retried after a partial success.
Future<String> uploadBusinessLogo(
  SupabaseClient client, {
  required String businessId,
  required String requestId,
  required Uint8List bytes,
  required String extension,
}) async {
  final safeExtension = {'jpg', 'jpeg', 'png', 'webp'}.contains(extension)
      ? extension
      : 'jpg';
  final path = '$businessId/logo/$requestId.$safeExtension';
  try {
    await client.storage
        .from('business-assets')
        .uploadBinary(
          path,
          bytes,
          fileOptions: FileOptions(
            upsert: false,
            contentType: safeExtension == 'png'
                ? 'image/png'
                : safeExtension == 'webp'
                ? 'image/webp'
                : 'image/jpeg',
          ),
        );
  } on StorageException catch (error) {
    if (error.statusCode != '409' && error.error != 'Duplicate') rethrow;
  }
  // A duplicate object alone is not success: RPC validates ownership and path.
  final confirmed = await client.rpc(
    'set_business_logo_idempotent',
    params: {
      'p_business_id': businessId,
      'p_object_path': path,
      'p_request_id': requestId,
    },
  );
  if (confirmed != path) throw StateError('logo_update_unconfirmed');
  return path;
}

/// Deletes the store's earlier logo files: the bucket is public, so a
/// replaced logo stayed reachable. Whatever the store shows now is kept too,
/// in case another device set a newer logo meanwhile. Best effort: the new
/// logo is already saved.
Future<void> removeReplacedLogos(
  SupabaseClient client, {
  required String businessId,
  required String keep,
}) async {
  try {
    final current = await client
        .from('businesses')
        .select('logo_path')
        .eq('id', businessId)
        .maybeSingle();
    final keepPaths = {
      keep,
      if (current?['logo_path'] is String) current!['logo_path'],
    };
    final bucket = client.storage.from('business-assets');
    final files = await bucket.list(path: '$businessId/logo');
    final stale = [
      for (final file in files)
        if (!keepPaths.contains('$businessId/logo/${file.name}'))
          '$businessId/logo/${file.name}',
    ];
    if (stale.isNotEmpty) await bucket.remove(stale);
  } catch (_) {
    // Left for the next logo change.
  }
}
