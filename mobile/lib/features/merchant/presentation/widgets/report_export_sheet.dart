import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';

import '../../../../app/theme/app_colors.dart';
import '../../../../app/theme/app_decorations.dart';
import '../../../../app/theme/app_typography.dart';
import '../../../../core/services/file_export_service.dart';
import '../../../../shared/widgets/home_components.dart';
import '../../../../shared/widgets/top_notice.dart';
import '../../data/report_export.dart';

/// Pick how much to export and in which format, then share the file.
class ReportExportSheet extends StatefulWidget {
  const ReportExportSheet({super.key, required this.data});

  final ReportExportData data;

  static Future<void> show(BuildContext context, ReportExportData data) =>
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (_) => ReportExportSheet(data: data),
      );

  @override
  State<ReportExportSheet> createState() => _ReportExportSheetState();
}

class _ReportExportSheetState extends State<ReportExportSheet> {
  ReportLevel _level = ReportLevel.balances;
  ReportFormat _format = ReportFormat.pdf;

  /// Which button is working: true = save, false = share, null = idle.
  bool? _busySaving;
  bool get _busy => _busySaving != null;

  Future<void> _export({required bool save}) async {
    setState(() => _busySaving = save);
    final data = widget.data;
    try {
      final bytes = _format == ReportFormat.pdf
          ? await buildReportPdf(data, _level)
          : buildReportCsv(data, _level);
      if (!mounted) return;
      final name = data.fileName(_level, _format);
      final mimeType = _format == ReportFormat.pdf
          ? 'application/pdf'
          : 'text/csv';
      if (save) {
        final saved = await FileExportService.saveToDevice(
          bytes: bytes,
          fileName: name,
          mimeType: mimeType,
        );
        if (saved == null || !mounted) return;
        final messenger = TopNotice.of(context);
        Navigator.of(context).pop();
        messenger.showSnackBar(
          SnackBar(
            content: Text('تم حفظ التقرير: $saved'),
            backgroundColor: AppColors.success,
          ),
        );
        return;
      }
      final box = context.findRenderObject() as RenderBox?;
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile.fromData(bytes, name: name, mimeType: mimeType)],
          fileNameOverrides: [name],
          subject: 'تقرير ${data.businessName}',
          sharePositionOrigin: box == null
              ? null
              : box.localToGlobal(Offset.zero) & box.size,
        ),
      );
      if (mounted) Navigator.of(context).pop();
    } catch (_) {
      if (!mounted) return;
      TopNotice.of(context).showSnackBar(
        const SnackBar(
          content: Text('تعذر إنشاء التقرير. حاول مرة أخرى.'),
          backgroundColor: AppColors.error,
        ),
      );
    } finally {
      if (mounted) setState(() => _busySaving = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = widget.data;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: Container(
              width: 40,
              height: 4,
              margin: const EdgeInsets.only(bottom: 14),
              decoration: BoxDecoration(
                color: AppColors.borderLight,
                borderRadius: BorderRadius.circular(AppDecorations.radiusPill),
              ),
            ),
          ),
          Text('تصدير التقرير', style: AppTypography.titleMedium()),
          const SizedBox(height: 4),
          Text(
            '${data.currencyName} • ${data.periodLabel}',
            style: AppTypography.bodySmall(),
          ),
          const SizedBox(height: 16),
          Text('مستوى التقرير', style: AppTypography.titleSmall()),
          const SizedBox(height: 8),
          for (final level in ReportLevel.values)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: _LevelOption(
                level: level,
                selected: level == _level,
                onTap: () => setState(() => _level = level),
              ),
            ),
          const SizedBox(height: 8),
          Text('صيغة الملف', style: AppTypography.titleSmall()),
          const SizedBox(height: 8),
          SegmentedPills<ReportFormat>(
            options: const [
              (ReportFormat.pdf, 'PDF للطباعة والمشاركة'),
              (ReportFormat.excel, 'Excel (CSV)'),
            ],
            selected: _format,
            onSelected: (f) => setState(() => _format = f),
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: _busy ? null : () => _export(save: true),
                  icon: _busySaving == true
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: AppColors.white,
                          ),
                        )
                      : const Icon(Icons.download_rounded),
                  label: const Text('حفظ في الجهاز'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _busy ? null : () => _export(save: false),
                  icon: _busySaving == false
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.ios_share_rounded),
                  label: const Text('مشاركة'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _LevelOption extends StatelessWidget {
  const _LevelOption({
    required this.level,
    required this.selected,
    required this.onTap,
  });

  final ReportLevel level;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final icon = switch (level) {
      ReportLevel.summary => Icons.insights_outlined,
      ReportLevel.balances => Icons.people_alt_outlined,
      ReportLevel.detailed => Icons.receipt_long_outlined,
    };
    return Material(
      color: selected ? AppColors.primaryContainer : AppColors.white,
      borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
            border: Border.all(
              color: selected ? AppColors.primary : AppColors.borderLight,
            ),
          ),
          child: Row(
            children: [
              Icon(
                icon,
                color: selected ? AppColors.primary : AppColors.textSecondary,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      level.title,
                      style: AppTypography.bodyMedium(
                        color: AppColors.textPrimary,
                      ).copyWith(fontWeight: FontWeight.w500),
                    ),
                    const SizedBox(height: 2),
                    Text(level.description, style: AppTypography.caption()),
                  ],
                ),
              ),
              Icon(
                selected
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_off_rounded,
                color: selected ? AppColors.primary : AppColors.textMuted,
                size: 20,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
