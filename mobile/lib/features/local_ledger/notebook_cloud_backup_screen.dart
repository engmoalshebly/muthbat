import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../../app/theme/app_colors.dart';
import '../../app/theme/app_decorations.dart';
import '../../app/theme/app_scale.dart';
import '../../app/theme/app_typography.dart';
import '../../core/formatting/arabic_elapsed.dart';
import '../../core/services/cloud_error_text.dart';
import '../../shared/widgets/account_components.dart';
import '../../shared/widgets/form_sheet_components.dart';
import '../../shared/widgets/home_components.dart';
import '../../shared/widgets/offline_note.dart';
import '../../shared/widgets/top_notice.dart';
import 'local_ledger_store.dart';
import 'notebook_cloud_backup.dart';

/// Turning cloud copies of the device notebooks on or off, and restoring one.
/// Pops with the restore result when a copy was opened.
class NotebookCloudBackupScreen extends StatefulWidget {
  const NotebookCloudBackupScreen({
    super.key,
    required this.backup,
    required this.onSignIn,
  });

  final NotebookCloudBackup backup;

  /// Opens sign-in and completes when the person comes back.
  final Future<void> Function() onSignIn;

  @override
  State<NotebookCloudBackupScreen> createState() =>
      _NotebookCloudBackupScreenState();
}

class _NotebookCloudBackupScreenState extends State<NotebookCloudBackupScreen> {
  NotebookCloudBackup get backup => widget.backup;

  CloudBackupState? _state;
  List<CloudNotebookCopy>? _copies;
  String? _thisDevice;
  bool _offline = false;
  String? _listError;
  String? _working;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final state = await backup.state();
    final device = await backup.deviceId();
    if (!mounted) return;
    setState(() {
      _state = state;
      _thisDevice = device;
    });
    if (backup.account == null) return;
    try {
      final copies = await backup.copies();
      if (!mounted) return;
      setState(() {
        _copies = copies;
        _offline = false;
        _listError = null;
      });
    } catch (e) {
      if (!mounted) return;
      final waiting = isWaitingForConnection(e);
      setState(() {
        _offline = waiting;
        _listError = waiting ? null : NotebookCloudBackup.errorText(e);
      });
    }
  }

  void _say(String text, {bool error = false}) =>
      TopNotice.of(context).showSnackBar(
        SnackBar(
          content: Text(text),
          backgroundColor: error ? AppColors.error : null,
        ),
      );

  Future<void> _run(String label, Future<void> Function() step) async {
    if (_working != null) return;
    if (!await requireInternet(context) || !mounted) return;
    setState(() => _working = label);
    try {
      await step();
    } catch (e) {
      if (mounted) {
        isWaitingForConnection(e)
            ? showConnectionWait(context, e)
            : _say(NotebookCloudBackup.errorText(e), error: true);
      }
    } finally {
      if (mounted) setState(() => _working = null);
    }
    if (mounted) await _reload();
  }

  Future<bool> _confirm(
    String title,
    String text,
    String action, {
    bool destructive = false,
  }) async =>
      await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(title),
          content: Text(text),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              style: destructive
                  ? FilledButton.styleFrom(backgroundColor: AppColors.error)
                  : null,
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(action),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _toggle(bool on) async {
    if (_working != null) return;
    if (!on) {
      if (!await _confirm(
        'إيقاف النسخ السحابي',
        'لن تُرفع نسخ جديدة. النسخ المحفوظة تبقى في حسابك حتى تحذفها.',
        'إيقاف',
      )) {
        return;
      }
      await backup.disable();
      if (mounted) await _reload();
      return;
    }
    if (!await _confirm(
          'تفعيل النسخ السحابي',
          'ستُرفع نسخة من دفاتر هذا الجهاز إلى خادم مُثبَت وتُحفظ مشفّرة في '
              'حسابك. تشمل أسماء العملاء وأرقامهم ومبالغهم، وما سجّلته '
              'في «مصروفاتي». تتجدد النسخة '
              'تلقائيًا عند توفر الإنترنت، ويمكنك إيقافها أو حذفها متى شئت.',
          'تفعيل',
        ) ||
        !mounted) {
      return;
    }
    await backup.enable();
    if (!mounted) return;
    await _reload();
    if (mounted) await _backUpNow();
  }

  Future<void> _backUpNow() => _run('جارٍ حفظ النسخة…', () async {
    final outcome = await backup.backUp();
    if (!mounted) return;
    _say(switch (outcome) {
      CloudBackupOutcome.saved => 'حُفظت نسخة من دفاترك في حسابك.',
      CloudBackupOutcome.upToDate => 'آخر نسخة تشمل كل عملياتك.',
      CloudBackupOutcome.nothingToSave =>
        'لا توجد عمليات بعد. تُحفظ أول نسخة بعد تسجيل عميل أو حركة.',
      CloudBackupOutcome.skipped => 'تغير الحساب. أعد تفعيل النسخ السحابي.',
    });
  });

  Future<void> _restore(CloudNotebookCopy copy) async {
    if (_working != null) return;
    if (!await _confirm(
          'استعادة هذه النسخة',
          'نسخة ${_when(copy.savedAt)}. دفاترك الحالية على الجهاز تبقى كما هي، '
              'وما يختلف عنها يُفتح دفترًا منفصلًا.',
          'استعادة',
        ) ||
        !mounted) {
      return;
    }
    LocalRestoreResult? result;
    await _run('جارٍ استعادة النسخة…', () async {
      result = await backup.restore(copy.id);
    });
    if (result != null && mounted) Navigator.pop(context, result);
  }

  Future<void> _deleteAll() async {
    if (_working != null) return;
    final on = _state?.enabled == true;
    if (!await _confirm(
      'حذف النسخ السحابية',
      'تُحذف كل النسخ المحفوظة في حسابك من كل الأجهزة ولا يمكن استرجاعها. '
          'دفاترك على هذا الجهاز لا تتأثر.'
          '${on ? ' ويتوقف النسخ السحابي على هذا الجهاز.' : ''}',
      'حذف النسخ',
      destructive: true,
    )) {
      return;
    }
    await _run('جارٍ الحذف…', () async {
      // Off first: a copy must not be sent again right after the deletion.
      await backup.disable();
      await backup.deleteAll();
      if (mounted) _say('حُذفت النسخ السحابية.');
    });
  }

  String _when(DateTime at) => DateFormat('yyyy/MM/dd HH:mm').format(at);

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: AppColors.backgroundLight,
    appBar: AppBar(
      backgroundColor: AppColors.backgroundLight,
      foregroundColor: AppColors.textPrimary,
      title: const Text('النسخ السحابي'),
    ),
    body: _state == null
        ? const Center(child: CircularProgressIndicator())
        : RefreshIndicator(
            onRefresh: _reload,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.all(AppSpace.lg),
              children: backup.account == null ? _signedOut() : _signedIn(),
            ),
          ),
  );

  List<Widget> _signedOut() => [
    const FormNote(
      icon: Icons.cloud_outlined,
      text:
          'النسخ السحابي يحفظ دفاتر هذا الجهاز في حسابك، فتستعيدها على هاتف '
          'جديد إن ضاع هذا الهاتف. يحتاج حسابًا لتبقى النسخ لك وحدك.',
    ),
    const SizedBox(height: AppSpace.lg),
    FilledButton(
      onPressed: () async {
        await widget.onSignIn();
        if (mounted) await _reload();
      },
      child: const Text('الدخول إلى الحساب'),
    ),
  ];

  List<Widget> _signedIn() {
    final state = _state!;
    final last = state.lastSavedAt;
    final copies = _copies;
    return [
      Container(
        decoration: BoxDecoration(
          color: AppColors.white,
          borderRadius: AppDecorations.roundedMedium,
          border: Border.all(color: AppColors.borderLight),
        ),
        child: Material(
          type: MaterialType.transparency,
          child: SwitchListTile(
            value: state.enabled,
            onChanged: _working == null ? _toggle : null,
            title: Text(
              'نسخ تلقائي إلى حسابك',
              style: AppTypography.titleSmall(color: AppColors.textPrimary),
            ),
            subtitle: Text(
              !state.enabled
                  ? 'متوقف، ودفاترك محفوظة على هذا الجهاز فقط'
                  : last == null
                  ? 'مفعّل، ولم تُحفظ نسخة من هذا الجهاز بعد'
                  : 'آخر نسخة ${arabicSince(DateTime.now().difference(last))}',
              style: AppTypography.caption(color: AppColors.textMuted),
            ),
          ),
        ),
      ),
      const SizedBox(height: AppSpace.sm),
      if (_working != null) ...[
        const LinearProgressIndicator(),
        const SizedBox(height: 6),
        Text(_working!, style: AppTypography.caption()),
        const SizedBox(height: AppSpace.sm),
      ],
      if (state.enabled && state.error != null) ...[
        FormNote(
          icon: Icons.info_outline_rounded,
          color: AppColors.warning,
          text: 'لم تُحفظ آخر محاولة: ${state.error}',
        ),
        const SizedBox(height: AppSpace.sm),
      ],
      if (_offline)
        const OfflineNote(
          'تُحفظ النسخة وتظهر القائمة عند توفر الإنترنت. دفترك يعمل كالمعتاد.',
        ),
      if (state.enabled) ...[
        OutlinedButton.icon(
          onPressed: _working == null ? _backUpNow : null,
          icon: const Icon(Icons.cloud_upload_outlined, size: 20),
          label: const Text('حفظ نسخة الآن'),
        ),
        const SizedBox(height: AppSpace.lg),
      ],
      if (_listError != null)
        EmptyStateInline(_listError!)
      else if (copies == null && !_offline)
        const Padding(
          padding: EdgeInsets.all(AppSpace.xxl),
          child: Center(child: CircularProgressIndicator()),
        )
      else if (copies != null && copies.isEmpty)
        const EmptyStateInline('لا توجد نسخ في حسابك بعد.')
      else if (copies != null) ...[
        AccountOptionGroup(
          title: 'النسخ المحفوظة',
          note:
              'تُحفظ نسخة واحدة لكل يوم، وتبقى آخر سبع نسخ لكل جهاز. اختر نسخة لاستعادتها.',
          children: [
            for (final copy in copies)
              AccountOption(
                icon: Icons.cloud_done_outlined,
                title: _when(copy.savedAt),
                subtitle: [
                  if (copy.deviceId == _thisDevice)
                    'هذا الجهاز'
                  else if (copy.deviceName.isNotEmpty)
                    copy.deviceName,
                  arabicCount(
                    copy.notebookCount,
                    one: 'دفتر واحد',
                    two: 'دفتران',
                    few: 'دفاتر',
                    many: 'دفترًا',
                  ),
                  '${copy.entryCount} حركة',
                ].join('، '),
                onTap: _working == null ? () => _restore(copy) : null,
              ),
          ],
        ),
        AccountOptionGroup(
          children: [
            AccountOption(
              icon: Icons.delete_outline_rounded,
              title: 'حذف كل النسخ السحابية',
              subtitle: 'دفاترك على هذا الجهاز لا تتأثر',
              destructive: true,
              onTap: _working == null ? _deleteAll : null,
            ),
          ],
        ),
      ],
    ];
  }
}
