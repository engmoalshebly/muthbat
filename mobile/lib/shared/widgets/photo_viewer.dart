import 'dart:io';

import 'package:flutter/material.dart';

import '../../app/theme/app_colors.dart';
import '../../app/theme/app_decorations.dart';
import '../../app/theme/app_scale.dart';

/// A picture over the whole screen, which can be zoomed and closed.
abstract final class PhotoViewer {
  /// The photo in [file], all of it.
  static Future<void> open(BuildContext context, File file) => show(
    context,
    Image.file(
      file,
      width: double.infinity,
      fit: BoxFit.contain,
      errorBuilder: (_, _, _) => const Icon(
        Icons.broken_image_outlined,
        color: AppColors.white,
        size: 48,
      ),
    ),
  );

  /// The same viewer for an [image] the caller builds, such as one from the
  /// network.
  static Future<void> show(BuildContext context, Widget image) =>
      showDialog<void>(
        context: context,
        barrierColor: AppColors.black87,
        builder: (dialogContext) => Dialog(
          backgroundColor: AppColors.transparent,
          insetPadding: const EdgeInsets.all(AppSpace.md),
          child: Stack(
            children: [
              InteractiveViewer(
                minScale: 0.8,
                maxScale: 4,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(
                    AppDecorations.radiusMedium,
                  ),
                  child: image,
                ),
              ),
              Positioned(
                top: 8,
                left: 8,
                child: IconButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  style: IconButton.styleFrom(
                    backgroundColor: AppColors.black54,
                    foregroundColor: AppColors.white,
                  ),
                  icon: const Icon(Icons.close_rounded),
                ),
              ),
            ],
          ),
        ),
      );
}
