import 'dart:io';

import 'package:file_saver/file_saver.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Saves a file where the user chooses, through the system "save to" screen
/// (Downloads, Drive, ...).
///
/// On Android this goes through MainActivity's `muthbat/file_save` channel
/// rather than `FileSaver`: `FileSaver.saveFile` writes to the app's hidden
/// folder, and `FileSaver.saveAs` can report a saved file as cancelled and
/// ignores write errors.
class FileExportService {
  FileExportService._();

  static const _channel = MethodChannel('muthbat/file_save');

  /// Lets tests take the Android path on any host.
  @visibleForTesting
  static bool debugUseSaveChannel = false;

  /// Returns the saved file's name, or null when the user backed out.
  /// Throws when the file could not be written.
  static Future<String?> saveToDevice({
    required Uint8List bytes,
    required String fileName,
    required String mimeType,
  }) async {
    if (Platform.isAndroid || debugUseSaveChannel) {
      final saved = await _channel.invokeMethod<String>('saveDocument', {
        'name': fileName,
        'mimeType': mimeType,
        'bytes': bytes,
      });
      if (saved == null) return null;
      return saved.isEmpty ? fileName : saved;
    }
    final dot = fileName.lastIndexOf('.');
    final path = await FileSaver.instance.saveAs(
      name: dot > 0 ? fileName.substring(0, dot) : fileName,
      bytes: bytes,
      fileExtension: dot > 0 ? fileName.substring(dot + 1) : '',
      mimeType: MimeType.custom,
      customMimeType: mimeType,
    );
    return path == null || path.isEmpty ? null : fileName;
  }
}
