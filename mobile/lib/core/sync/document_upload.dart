import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:supabase_flutter/supabase_flutter.dart';

String documentMimeType(String path) =>
    switch (p.extension(path).toLowerCase()) {
      '.png' => 'image/png',
      '.webp' => 'image/webp',
      '.pdf' => 'application/pdf',
      _ => 'image/jpeg',
    };

/// The hash the server keeps of a file it holds (`files.sha256_hex`).
String documentSha256(List<int> bytes) => sha256.convert(bytes).toString();

/// Sends the file at [path] to the server and attaches it to [entityId].
/// Returns the server's file id.
Future<String?> uploadDocument(
  SupabaseClient client, {
  required String entityType,
  required String entityId,
  required String path,
  String? filename,
  String? mimeType,
}) async {
  final type = mimeType ?? documentMimeType(path);
  final file = File(path);
  if (!await file.exists()) throw StateError('attachment_file_missing');
  final bytes = await file.readAsBytes();
  final sessionResponse = await client.functions.invoke(
    'signed-document-upload',
    body: {
      'entityType': entityType,
      'entityId': entityId,
      'filename': filename ?? p.basename(path),
      'mimeType': type,
      'sizeBytes': bytes.length,
      'sha256Hex': documentSha256(bytes),
    },
  );
  final session = sessionResponse.data as Map;
  final signedUrl = session['signedUrl']?.toString();
  final uploadSessionId = session['uploadSessionId']?.toString();
  if (signedUrl == null || uploadSessionId == null) {
    throw StateError('signed_upload_session_missing');
  }
  final upload = await http.put(
    Uri.parse(signedUrl),
    headers: {'content-type': type},
    body: bytes,
  );
  if (upload.statusCode < 200 || upload.statusCode >= 300) {
    throw HttpException('attachment_upload_${upload.statusCode}');
  }
  final finalized = await client.functions.invoke(
    'finalize-document-upload',
    body: {'uploadSessionId': uploadSessionId},
  );
  final result = finalized.data;
  return result is Map ? result['fileId']?.toString() : null;
}
