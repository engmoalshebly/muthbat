import 'dart:io';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../../app/theme/app_colors.dart';
import '../../../../app/theme/app_decorations.dart';
import '../../../../app/theme/app_scale.dart';
import '../../../../shared/widgets/top_notice.dart';
import '../../data/entry_attachment_repository.dart';
import '../../data/models/ledger_entry_model.dart';

/// The document attached to an entry, fetched from the server when this device
/// has no copy of it.
class EntryAttachmentSection extends StatefulWidget {
  const EntryAttachmentSection({
    super.key,
    required LedgerEntryModel this.entry,
    this.load,
  }) : find = null,
       header = null;

  /// For a page where most entries have no document: nothing is shown until
  /// [find] gives one, and [header] then appears above it.
  const EntryAttachmentSection.whenPresent({
    super.key,
    required Future<String?> Function() this.find,
    this.header,
  }) : entry = null,
       load = null;

  final LedgerEntryModel? entry;

  /// Replaces [EntryAttachmentRepository.load] in tests.
  final Future<String?> Function(LedgerEntryModel entry)? load;

  final Future<String?> Function()? find;
  final Widget? header;

  @override
  State<EntryAttachmentSection> createState() => _EntryAttachmentSectionState();
}

class _EntryAttachmentSectionState extends State<EntryAttachmentSection> {
  late Future<String?> _path = _load();

  Future<String?> _load() =>
      widget.find?.call() ??
      (widget.load ?? EntryAttachmentRepository().load)(widget.entry!);

  @override
  Widget build(BuildContext context) => FutureBuilder<String?>(
    future: _path,
    builder: (context, snapshot) {
      final quiet = widget.find != null;
      final waiting = snapshot.connectionState != ConnectionState.done;
      if (quiet && (waiting || (!snapshot.hasError && snapshot.data == null))) {
        return const SizedBox.shrink();
      }
      final body = _body(snapshot, waiting);
      return widget.header == null
          ? body
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [widget.header!, body],
            );
    },
  );

  Widget _body(AsyncSnapshot<String?> snapshot, bool waiting) {
    if (waiting) {
      return const _Notice(
        leading: SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
        text: 'جارٍ تحميل المرفق...',
      );
    }
    if (snapshot.error is AttachmentUnavailable) {
      return const _Notice(
        leading: Icon(
          Icons.insert_drive_file_outlined,
          color: AppColors.textMuted,
        ),
        text: 'المرفق غير متاح على هذا الجهاز',
      );
    }
    // Not being able to ask is not the same as having no document.
    if (snapshot.hasError) {
      return _Notice(
        leading: const Icon(
          Icons.cloud_off_rounded,
          color: AppColors.textMuted,
        ),
        text:
            'تعذر التحقق من مرفق هذه العملية. اتصل بالإنترنت ثم أعد المحاولة.',
        action: TextButton(
          onPressed: () => setState(() {
            _path = _load();
          }),
          child: const Text('إعادة المحاولة'),
        ),
      );
    }
    final path = snapshot.data;
    if (path == null) {
      return const _Notice(
        leading: Icon(Icons.attach_file_rounded, color: AppColors.textMuted),
        text: 'لا يوجد مرفق لهذه العملية',
      );
    }
    return AttachmentPreview(path: path);
  }
}

class _Notice extends StatelessWidget {
  const _Notice({required this.leading, required this.text, this.action});

  final Widget leading;
  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: AppColors.backgroundLight,
      borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
      border: Border.all(color: AppColors.borderLight),
    ),
    child: Row(
      children: [
        leading,
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: const TextStyle(
              color: AppColors.textSecondary,
              fontSize: AppTypeSize.caption,
            ),
          ),
        ),
        ?action,
      ],
    ),
  );
}

/// A document, by its place on this device or its address: photos open large.
class AttachmentPreview extends StatelessWidget {
  const AttachmentPreview({super.key, required this.path});

  final String path;

  bool get _isRemote => isRemoteAttachment(path);

  bool get _isImage {
    final name = (_isRemote ? (Uri.tryParse(path)?.path ?? path) : path)
        .toLowerCase();
    return const ['.jpg', '.jpeg', '.png', '.webp', '.gif'].any(name.endsWith);
  }

  @override
  Widget build(BuildContext context) {
    if (_isImage) {
      return GestureDetector(
        onTap: () => _showImageViewer(context),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
          child: Stack(
            alignment: Alignment.bottomCenter,
            children: [
              _image(height: 210),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(vertical: 8),
                color: AppColors.black.withValues(alpha: 0.55),
                child: const Text(
                  'اضغط لعرض الصورة كاملة',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: AppColors.white,
                    fontSize: AppTypeSize.caption,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.backgroundLight,
        borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
        border: Border.all(color: AppColors.borderLight),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: AppColors.primary.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
            ),
            child: const Icon(
              Icons.insert_drive_file_outlined,
              color: AppColors.primary,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              (_isRemote ? (Uri.tryParse(path)?.path ?? path) : path)
                  .split(RegExp(r'[\\/]'))
                  .last,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: AppColors.textPrimary,
                fontSize: AppTypeSize.caption,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          IconButton(
            tooltip: 'فتح المرفق',
            onPressed: () => _open(context),
            icon: const Icon(
              Icons.open_in_new_rounded,
              color: AppColors.primary,
              size: 20,
            ),
          ),
        ],
      ),
    );
  }

  Widget _image({double? height}) => _isRemote
      ? Image.network(
          path,
          height: height,
          width: double.infinity,
          fit: BoxFit.cover,
          errorBuilder: (_, _, _) => const _ImageError(),
        )
      : Image.file(
          File(path),
          height: height,
          width: double.infinity,
          fit: BoxFit.cover,
          errorBuilder: (_, _, _) => const _ImageError(),
        );

  void _showImageViewer(BuildContext context) {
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
                child: _image(),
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

  Future<void> _open(BuildContext context) async {
    final uri = _isRemote ? Uri.tryParse(path) : Uri.file(path);
    if (uri == null ||
        !await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      if (context.mounted) {
        TopNotice.of(context).showSnackBar(
          const SnackBar(
            content: Text('تعذر فتح المرفق على هذا الجهاز'),
            backgroundColor: AppColors.warning,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }
}

class _ImageError extends StatelessWidget {
  const _ImageError();

  @override
  Widget build(BuildContext context) => Container(
    height: 150,
    color: AppColors.backgroundLight,
    alignment: Alignment.center,
    child: const Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.broken_image_outlined, color: AppColors.textMuted, size: 32),
        SizedBox(height: 6),
        Text(
          'تعذر عرض الصورة',
          style: TextStyle(
            color: AppColors.textSecondary,
            fontSize: AppTypeSize.caption,
          ),
        ),
      ],
    ),
  );
}
