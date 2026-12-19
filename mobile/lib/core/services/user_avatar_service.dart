import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import 'package:muthbat/app/theme/app_colors.dart';
import 'package:muthbat/core/config/supabase_config.dart';

/// إدارة الصورة الرمزية للمستخدم على مخزن `avatars` الخاص مع كاش محلي.
class UserAvatarService {
  UserAvatarService._();

  static const int maxBytes = 5 * 1024 * 1024;
  static const _allowed = {'jpg', 'jpeg', 'png', 'webp'};
  static const _uuid = Uuid();

  static String _normalizeExt(String ext) {
    final lower = ext.trim().toLowerCase().replaceAll('.', '');
    return _allowed.contains(lower) ? lower : 'jpg';
  }

  static String _contentType(String ext) => switch (ext) {
    'png' => 'image/png',
    'webp' => 'image/webp',
    _ => 'image/jpeg',
  };

  static Future<Directory> _cacheDir() async {
    final support = await getApplicationSupportDirectory();
    final dir = Directory(p.join(support.path, 'avatars'));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  static String _safeKey(String userId, String avatarPath) {
    final hash = avatarPath.hashCode.toUnsigned(32).toRadixString(16);
    final ext = _normalizeExt(p.extension(avatarPath));
    return '${userId}_$hash.$ext';
  }

  /// Removes every cached avatar image of [userId] from this device.
  static Future<void> clearCachedFiles(String userId) async {
    try {
      final dir = await _cacheDir();
      await for (final entity in dir.list()) {
        if (entity is File &&
            p.basename(entity.path).startsWith('${userId}_')) {
          await entity.delete();
        }
      }
    } catch (_) {
      // A leftover cache file is retried on the next deletion of this id.
    }
  }

  static Future<File?> cachedFile(String userId, String? avatarPath) async {
    if (avatarPath == null || avatarPath.trim().isEmpty) return null;
    try {
      final dir = await _cacheDir();
      final file = File(p.join(dir.path, _safeKey(userId, avatarPath)));
      return await file.exists() ? file : null;
    } catch (_) {
      return null;
    }
  }

  static Future<File?> resolveAvatarFile(
    String userId,
    String? avatarPath,
  ) async {
    if (avatarPath == null || avatarPath.trim().isEmpty) return null;
    final existing = await cachedFile(userId, avatarPath);
    if (existing != null) return existing;
    if (!SupabaseConfig.cloudReady) return null;
    try {
      final client = Supabase.instance.client;
      if (client.auth.currentUser?.id != userId) return null;
      final signedUrl = await client.storage
          .from('avatars')
          .createSignedUrl(avatarPath, 3600)
          .timeout(const Duration(seconds: 12));
      final resp = await http
          .get(Uri.parse(signedUrl))
          .timeout(const Duration(seconds: 15));
      if (resp.statusCode != 200 || resp.bodyBytes.isEmpty) return null;
      final dir = await _cacheDir();
      final file = File(p.join(dir.path, _safeKey(userId, avatarPath)));
      await file.writeAsBytes(resp.bodyBytes, flush: true);
      return file;
    } catch (_) {
      return null;
    }
  }

  static Future<String> uploadAvatar({
    required String userId,
    required Uint8List bytes,
    required String extension,
  }) async {
    if (bytes.isEmpty) throw ArgumentError('الملف فارغ');
    if (bytes.length > maxBytes) {
      throw StateError('حجم الصورة يتجاوز الحد المسموح (5 ميجابايت).');
    }
    final safeExt = _normalizeExt(extension);
    final path = '$userId/avatar-${_uuid.v4()}.$safeExt';
    final client = Supabase.instance.client;
    await client.storage
        .from('avatars')
        .uploadBinary(
          path,
          bytes,
          fileOptions: FileOptions(
            upsert: false,
            contentType: _contentType(safeExt),
          ),
        )
        .timeout(const Duration(seconds: 25));

    await client
        .from('profiles')
        .update({'avatar_path': path})
        .eq('id', userId)
        .timeout(const Duration(seconds: 15));

    try {
      final dir = await _cacheDir();
      final file = File(p.join(dir.path, _safeKey(userId, path)));
      await file.writeAsBytes(bytes, flush: true);
    } catch (_) {}

    // The earlier photos are no longer shown anywhere: remove them from
    // storage and from this device. Best effort, the new photo is saved.
    try {
      final bucket = client.storage.from('avatars');
      final files = await bucket.list(path: userId);
      final stale = [
        for (final f in files)
          if ('$userId/${f.name}' != path) '$userId/${f.name}',
      ];
      if (stale.isNotEmpty) await bucket.remove(stale);
      final dir = await _cacheDir();
      final keep = _safeKey(userId, path);
      await for (final entity in dir.list()) {
        final name = p.basename(entity.path);
        if (entity is File && name.startsWith('${userId}_') && name != keep) {
          await entity.delete();
        }
      }
    } catch (_) {}

    return path;
  }
}

/// عارض الصورة الشخصية للمستخدم مع زر اختياري للتغيير.
class UserAvatarWidget extends StatefulWidget {
  const UserAvatarWidget({
    super.key,
    required this.userId,
    required this.avatarPath,
    this.radius = 22,
    this.onTap,
  });

  final String? userId;
  final String? avatarPath;
  final double radius;
  final VoidCallback? onTap;

  @override
  State<UserAvatarWidget> createState() => _UserAvatarWidgetState();
}

class _UserAvatarWidgetState extends State<UserAvatarWidget> {
  File? _file;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant UserAvatarWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.userId != widget.userId ||
        oldWidget.avatarPath != widget.avatarPath) {
      _file = null;
      _load();
    }
  }

  Future<void> _load() async {
    final uid = widget.userId;
    final path = widget.avatarPath;
    if (uid == null || path == null || path.trim().isEmpty) return;
    final file = await UserAvatarService.resolveAvatarFile(uid, path);
    if (mounted &&
        widget.userId == uid &&
        widget.avatarPath == path &&
        file != null) {
      setState(() => _file = file);
    }
  }

  @override
  Widget build(BuildContext context) {
    final avatar = CircleAvatar(
      radius: widget.radius,
      backgroundColor: AppColors.summaryTile,
      backgroundImage: _file != null ? FileImage(_file!) : null,
      child: _file == null
          ? Icon(
              Icons.person_outline_rounded,
              color: AppColors.white,
              size: widget.radius,
            )
          : null,
    );
    if (widget.onTap == null) return avatar;
    return InkWell(
      onTap: widget.onTap,
      customBorder: const CircleBorder(),
      child: avatar,
    );
  }
}
