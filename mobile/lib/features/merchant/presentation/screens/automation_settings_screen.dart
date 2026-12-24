import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:muthbat/app/theme/app_colors.dart';
import 'package:muthbat/app/theme/app_decorations.dart';
import 'package:muthbat/app/theme/app_typography.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/core/services/cloud_error_text.dart';
import 'package:muthbat/features/auth/presentation/controllers/auth_controller.dart';
import 'package:muthbat/features/merchant/presentation/controllers/merchant_controller.dart';
import 'package:muthbat/features/subscription/data/subscription_repository.dart';
import 'package:muthbat/features/subscription/presentation/plan_gate.dart';
import 'package:muthbat/shared/widgets/top_notice.dart';
import 'package:muthbat/core/database/pending_settings.dart';
import 'package:muthbat/core/security/cloud_session.dart';
import 'package:muthbat/core/sync/settings_sync.dart';
import 'package:muthbat/features/merchant/data/settings_pages.dart';
import 'package:muthbat/shared/widgets/offline_note.dart';
import 'package:uuid/uuid.dart';

/// شاشة إعدادات التذكير التلقائي (`business_automation_settings` + `automation_rules`).
class AutomationSettingsScreen extends ConsumerStatefulWidget {
  const AutomationSettingsScreen({super.key});

  @override
  ConsumerState<AutomationSettingsScreen> createState() =>
      _AutomationSettingsScreenState();
}

class _AutomationSettingsScreenState
    extends ConsumerState<AutomationSettingsScreen> {
  bool _loading = true;
  bool _saving = false;
  bool _offline = false, _signIn = false;
  String? _error;
  String? _serverBusinessId;

  bool _allowPush = true;
  TimeOfDay _sendFrom = const TimeOfDay(hour: 8, minute: 0);
  TimeOfDay _sendUntil = const TimeOfDay(hour: 20, minute: 0);
  String _timezone = 'Asia/Aden';
  List<Map<String, dynamic>> _rules = const [];

  /// Changes the server refused, with the reason.
  List<(String, String)> _refusals = const [];
  PlanAccess _access = PlanAccess.open;

  bool get _canWrite {
    final role = ref.read(authControllerProvider).businessRole;
    return role == 'owner' || role == 'admin';
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  TimeOfDay _parseTime(String? raw, TimeOfDay fallback) {
    if (raw == null || raw.isEmpty) return fallback;
    final parts = raw.split(':');
    if (parts.length < 2) return fallback;
    final h = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    if (h == null || m == null) return fallback;
    return TimeOfDay(hour: h.clamp(0, 23), minute: m.clamp(0, 59));
  }

  String _formatDbTime(TimeOfDay t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}:00';

  String _formatDisplayTime(TimeOfDay t) {
    final hour12 = t.hourOfPeriod == 0 ? 12 : t.hourOfPeriod;
    final period = t.period == DayPeriod.am ? 'ص' : 'م';
    return '$hour12:${t.minute.toString().padLeft(2, '0')} $period';
  }

  int _toMinutes(TimeOfDay t) => t.hour * 60 + t.minute;

  /// Shows what is on this device, with the changes still waiting on top.
  Future<bool> _show(String businessId) async {
    final page = await AutomationPage.saved(businessId);
    if (!mounted || page == null) return false;
    final settings = page.settings;
    setState(() {
      _serverBusinessId = businessId;
      _allowPush = settings?['allow_push'] as bool? ?? true;
      _sendFrom = _parseTime(
        settings?['send_from_local_time']?.toString(),
        const TimeOfDay(hour: 8, minute: 0),
      );
      _sendUntil = _parseTime(
        settings?['send_until_local_time']?.toString(),
        const TimeOfDay(hour: 20, minute: 0),
      );
      _timezone = settings?['timezone']?.toString() ?? 'Asia/Aden';
      _rules = page.rules;
      _refusals = page.refusals;
      _error = null;
      _loading = false;
    });
    return true;
  }

  Future<void> _load() async {
    final bizId = ref.read(merchantControllerProvider).businessId;
    if (bizId.isEmpty) {
      setState(() {
        _loading = false;
        _error = 'لا يوجد متجر محدد حاليًا.';
      });
      return;
    }
    if (_serverBusinessId == null) setState(() => _loading = true);
    unawaited(
      PlanGate.load(bizId).then((access) {
        if (mounted) setState(() => _access = access);
      }),
    );
    final serverBizId = AppDatabase.instance.accountId != null
        ? (await AppDatabase.instance.getServerId(bizId) ?? bizId)
        : bizId;
    var shown = await _show(serverBizId);
    try {
      await openCloudSession();
      await AutomationPage.refresh(Supabase.instance.client, serverBizId);
      shown = await _show(serverBizId) || shown;
      if (mounted) setState(() => _offline = _signIn = false);
    } catch (e) {
      final signIn = await needsSignIn(e);
      if (!mounted) return;
      final waiting = isWaitingForConnection(e);
      setState(() {
        _offline = waiting;
        _signIn = signIn;
        _loading = false;
        if (!shown && !waiting) _error = cloudErrorText(e);
      });
      if (shown && !waiting) {
        TopNotice.of(
          context,
        ).showSnackBar(SnackBar(content: Text(cloudErrorText(e))));
      }
    }
  }

  /// Keeps a change on this device and sends it when there is internet.
  Future<bool> _keep(
    String key,
    Map<String, dynamic> fields,
    String done,
  ) async {
    final owner = AppDatabase.instance.accountId;
    final bizId = _serverBusinessId;
    if (owner == null || bizId == null) return false;
    setState(() => _saving = true);
    try {
      final refusal = await SettingsSync.saveAndSend(
        owner,
        key,
        fields,
        saved: () => _show(bizId),
      );
      final waiting = await const PendingSettings().read(owner, key) != null;
      await _show(bizId);
      if (!mounted) return refusal == null;
      TopNotice.of(context).showSnackBar(
        SnackBar(
          content: Text(
            refusal ??
                (waiting
                    ? (_signIn ? OfflineNote.signIn : OfflineNote.willSync)
                    : done),
          ),
          backgroundColor: refusal != null ? AppColors.error : null,
        ),
      );
      return refusal == null;
    } catch (_) {
      if (mounted) {
        TopNotice.of(context).showSnackBar(
          const SnackBar(
            content: Text('تعذر الحفظ على هذا الجهاز. أعد المحاولة.'),
          ),
        );
      }
      return false;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _saveGeneralSettings({
    bool? allowPush,
    TimeOfDay? from,
    TimeOfDay? until,
  }) async {
    final bizId = _serverBusinessId;
    if (bizId == null || !_canWrite) return;
    final nextFrom = from ?? _sendFrom;
    final nextUntil = until ?? _sendUntil;
    if (_toMinutes(nextFrom) >= _toMinutes(nextUntil)) {
      TopNotice.of(context).showSnackBar(
        const SnackBar(
          content: Text('يجب أن يكون وقت البداية قبل وقت النهاية.'),
          backgroundColor: AppColors.error,
        ),
      );
      return;
    }
    await _keep(SettingsSync.automationKey(bizId), {
      'timezone': _timezone,
      'allow_push': allowPush ?? _allowPush,
      'send_from_local_time': _formatDbTime(nextFrom),
      'send_until_local_time': _formatDbTime(nextUntil),
    }, 'تم حفظ نافذة وإعدادات التذكير التلقائي');
  }

  Future<bool> _updateRule(
    Map<String, dynamic> rule,
    Map<String, dynamic> values,
  ) => _keep(SettingsSync.ruleKey(rule['id'] as String), {
    ...values,
    'business_id': _serverBusinessId,
  }, 'تم تحديث قاعدة التذكير');

  Future<void> _toggleRule(Map<String, dynamic> rule, bool active) async {
    if (_canWrite) await _updateRule(rule, {'is_active': active});
  }

  Future<void> _addBeforeDueRule() async {
    final bizId = _serverBusinessId;
    final uid = AppDatabase.instance.accountId;
    if (bizId == null || uid == null || !_canWrite) return;
    await _keep(SettingsSync.ruleKey(const Uuid().v4()), {
      SettingsSync.newRule: true,
      'business_id': bizId,
      'rule_key': 'default_before_due',
      'trigger_type': 'before_due',
      // process-automation-rules targets debts due on today + offset,
      // so "one day before due" is a positive 1.
      'offset_days': 1,
      'channel': 'push',
      'message_template':
          'مرحبًا {customer_name}، تذكير ودي باقتراب موعد استحقاق لدى {business_name}.',
      'is_active': true,
      'created_by_user_id': uid,
    }, 'أُضيفت قاعدة التذكير');
  }

  String _ruleTitle(String triggerType) => switch (triggerType) {
    'before_due' => 'تذكير قبل موعد الاستحقاق',
    'on_due' => 'تذكير في يوم الاستحقاق',
    'after_due' => 'تذكير بعد تأخر السداد',
    'dispute_sla' => 'تنبيه تأخر معالجة الاعتراض',
    _ => triggerType,
  };

  /// The variables process-automation-rules fills for [triggerType], with
  /// their Arabic names for the chips.
  static Map<String, String> _templateVariables(String triggerType) =>
      triggerType == 'dispute_sla'
      ? const {'{business_name}': 'اسم المتجر', '{sla_days}': 'مدة المهلة'}
      : const {
          '{customer_name}': 'اسم العميل',
          '{business_name}': 'اسم المتجر',
          '{amount}': 'المبلغ المتبقي',
          '{currency}': 'العملة',
          '{due_date}': 'تاريخ الاستحقاق',
        };

  String _ruleSubtitle(Map<String, dynamic> rule) {
    final type = rule['trigger_type']?.toString() ?? '';
    final days = (rule['offset_days'] as num?)?.toInt() ?? 0;
    final period = arabicDays(days.abs());
    return switch (type) {
      'before_due' => 'قبل الاستحقاق بـ$period',
      'on_due' => 'في نفس يوم الاستحقاق',
      'after_due' => 'بعد الاستحقاق بـ$period',
      'dispute_sla' => 'بعد مرور $period على الاعتراض',
      _ => period,
    };
  }

  Future<void> _editRule(Map<String, dynamic> rule) async {
    if (!_canWrite) return;
    final triggerType = rule['trigger_type']?.toString() ?? '';
    final initialDays = ((rule['offset_days'] as num?)?.toInt() ?? 0).abs();
    final daysCtrl = TextEditingController(text: '$initialDays');
    final templateCtrl = TextEditingController(
      text: rule['message_template']?.toString() ?? '',
    );
    String? daysError, templateError;
    final saved = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => StatefulBuilder(
        builder: (sheetCtx, setSheet) => Directionality(
          textDirection: TextDirection.rtl,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              20,
              0,
              20,
              20 + MediaQuery.viewInsetsOf(sheetCtx).bottom,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    _ruleTitle(triggerType),
                    style: AppTypography.titleMedium(
                      color: AppColors.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (triggerType == 'dispute_sla') ...[
                    Text(
                      'تنبيه داخلي للمالك والمديرين: يصل مرة كل يوم ما دام '
                      'اعتراض بلا رد بعد هذه المهلة، ولا يُرسل للعميل.',
                      style: AppTypography.bodySmall(
                        color: AppColors.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],
                  if (triggerType != 'on_due') ...[
                    TextField(
                      controller: daysCtrl,
                      keyboardType: TextInputType.number,
                      decoration: InputDecoration(
                        labelText: triggerType == 'dispute_sla'
                            ? 'مهلة الرد (بالأيام)'
                            : 'عدد الأيام',
                        errorText: daysError,
                      ),
                    ),
                    const SizedBox(height: 12),
                  ],
                  TextField(
                    controller: templateCtrl,
                    minLines: 3,
                    maxLines: 5,
                    maxLength: 1000,
                    decoration: InputDecoration(
                      labelText: 'نص رسالة التذكير',
                      alignLabelWithHint: true,
                      errorText: templateError,
                    ),
                  ),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      // Only what the server fills for this kind of rule.
                      for (final token in _templateVariables(
                        triggerType,
                      ).entries)
                        ActionChip(
                          label: Text(token.value),
                          tooltip: token.key,
                          onPressed: () {
                            final text = templateCtrl.text;
                            templateCtrl.text = text.isEmpty
                                ? token.key
                                : '$text ${token.key}';
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  FilledButton(
                    onPressed: () {
                      // Checked here so a mistake never loses the typed text.
                      final length = templateCtrl.text.trim().length;
                      setSheet(() {
                        // 0 days would duplicate the due-day reminder.
                        daysError =
                            ruleDays(
                                  triggerType,
                                  int.tryParse(daysCtrl.text.trim()),
                                ) ==
                                null
                            ? 'أدخل عددًا من 1 إلى 365.'
                            : null;
                        templateError = length < 1 || length > 1000
                            ? 'اكتب نصًا من 1 إلى 1000 حرف.'
                            : null;
                      });
                      if (daysError == null && templateError == null) {
                        Navigator.pop(sheetCtx, true);
                      }
                    },
                    child: const Text('حفظ القاعدة'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    // The controllers are not disposed here: the sheet is still closing and
    // its fields still use them. Nothing else listens to them, so they are
    // simply collected with the sheet.
    if (saved != true || !mounted) return;
    // The sheet closes only with valid values. The server shifts before_due
    // forward (today + offset) and after_due back (today - offset), so every
    // stored offset is a positive day count.
    final template = templateCtrl.text.trim();
    final days = ruleDays(triggerType, int.tryParse(daysCtrl.text.trim()))!;
    await _updateRule(rule, {
      'offset_days': days,
      'message_template': template,
    });
  }

  String _refusedLabel(String key) {
    final id = key.startsWith('rule:') ? key.substring(5) : null;
    final rule = _rules.where((r) => r['id'] == id).firstOrNull;
    return rule == null
        ? 'إعدادات التذكير'
        : _ruleTitle(rule['trigger_type']?.toString() ?? '');
  }

  Future<void> _dismissRefusal(String key) async {
    final owner = AppDatabase.instance.accountId;
    final bizId = _serverBusinessId;
    if (owner == null || bizId == null) return;
    await const PendingSettings().forget(owner, key);
    await _show(bizId);
  }

  @override
  Widget build(BuildContext context) {
    final hasBeforeDue = _rules.any((r) => r['trigger_type'] == 'before_due');
    return Scaffold(
      backgroundColor: AppColors.backgroundLight,
      appBar: AppBar(
        backgroundColor: AppColors.backgroundLight,
        title: const Text('التذكير التلقائي والمواعيد'),
        actions: [
          IconButton(
            tooltip: 'تحديث',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(_error!, textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    FilledButton(
                      onPressed: _load,
                      child: const Text('إعادة المحاولة'),
                    ),
                  ],
                ),
              ),
            )
          : _serverBusinessId == null
          ? OfflinePlaceholder(onRefresh: _load, signIn: _signIn)
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (_offline)
                  OfflineNote(
                    _signIn
                        ? OfflineNote.signIn
                        : _canWrite
                        ? 'تعمل دون إنترنت. تعديلاتك تُحفظ على جهازك وتُرفع عند الاتصال.'
                        : OfflineNote.savedCopy,
                  ),
                for (final (key, reason) in _refusals)
                  Card(
                    child: ListTile(
                      title: Text('لم يُقبل تعديل ${_refusedLabel(key)}'),
                      subtitle: Text(reason),
                      trailing: TextButton(
                        onPressed: () => _dismissRefusal(key),
                        child: const Text('حسنًا'),
                      ),
                    ),
                  ),
                if (_saving) const LinearProgressIndicator(minHeight: 2),
                if (!_access.allows(PlanFeature.automation.key)) ...[
                  PlanLockedBanner(
                    feature: PlanFeature.automation,
                    access: _access,
                    canUpgrade:
                        ref.read(authControllerProvider).businessRole ==
                        'owner',
                    message:
                        'لا تُرسل التذكيرات لعملائك في الخطة الحالية. تنبيهات الاعتراضات لك تعمل كالمعتاد.',
                  ),
                  const SizedBox(height: 12),
                ],
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: AppColors.white,
                    borderRadius: AppDecorations.roundedMedium,
                    border: Border.all(color: AppColors.borderLight),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        value: _allowPush,
                        onChanged: _canWrite && !_saving
                            ? (v) => _saveGeneralSettings(allowPush: v)
                            : null,
                        title: const Text(
                          'تفعيل التذكير التلقائي',
                          style: TextStyle(fontWeight: FontWeight.w500),
                        ),
                        subtitle: const Text(
                          'يرسل الخادم تذكيرات الاستحقاق والمتأخرات حسب القواعد النشطة. عند إيقافه لا يُرسل أي تذكير للعملاء، وتبقى تنبيهات الاعتراضات المتأخرة تصلك. تصل التذكيرات داخل التطبيق للعملاء الذين ربطوا حساباتهم فقط.',
                        ),
                      ),
                      const Divider(),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: _canWrite && !_saving
                                  ? () async {
                                      final picked = await showTimePicker(
                                        context: context,
                                        initialTime: _sendFrom,
                                      );
                                      if (picked != null) {
                                        await _saveGeneralSettings(
                                          from: picked,
                                        );
                                      }
                                    }
                                  : null,
                              icon: const Icon(
                                Icons.schedule_rounded,
                                size: 18,
                              ),
                              label: Text(
                                'من ${_formatDisplayTime(_sendFrom)}',
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: _canWrite && !_saving
                                  ? () async {
                                      final picked = await showTimePicker(
                                        context: context,
                                        initialTime: _sendUntil,
                                      );
                                      if (picked != null) {
                                        await _saveGeneralSettings(
                                          until: picked,
                                        );
                                      }
                                    }
                                  : null,
                              icon: const Icon(
                                Icons.nightlight_outlined,
                                size: 18,
                              ),
                              label: Text(
                                'إلى ${_formatDisplayTime(_sendUntil)}',
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'قواعد الإشعار التلقائي',
                        style: AppTypography.titleMedium(
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ),
                    if (_canWrite && !hasBeforeDue)
                      TextButton.icon(
                        onPressed: _saving ? null : _addBeforeDueRule,
                        icon: const Icon(Icons.add_rounded, size: 18),
                        label: const Text('تذكير قبل الاستحقاق'),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                for (final rule in _rules)
                  Container(
                    margin: const EdgeInsets.only(bottom: 10),
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: AppColors.white,
                      borderRadius: AppDecorations.roundedMedium,
                      border: Border.all(color: AppColors.borderLight),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    _ruleTitle(
                                      rule['trigger_type']?.toString() ?? '',
                                    ),
                                    style: AppTypography.titleSmall(
                                      color: AppColors.textPrimary,
                                    ),
                                  ),
                                  Text(
                                    _ruleSubtitle(rule),
                                    style: AppTypography.caption(
                                      color: AppColors.textSecondary,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Switch(
                              value: rule['is_active'] as bool? ?? true,
                              onChanged: _canWrite && !_saving
                                  ? (v) => _toggleRule(rule, v)
                                  : null,
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          rule['message_template']?.toString() ?? '',
                          style: AppTypography.bodySmall(
                            color: AppColors.textSecondary,
                          ),
                        ),
                        if (_canWrite) ...[
                          const SizedBox(height: 8),
                          Align(
                            alignment: AlignmentDirectional.centerEnd,
                            child: TextButton.icon(
                              onPressed: _saving ? null : () => _editRule(rule),
                              icon: const Icon(Icons.edit_outlined, size: 17),
                              label: const Text('تعديل التوقيت والرسالة'),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
              ],
            ),
    );
  }
}

/// The day count to store for a rule, or null when [entered] is out of range.
int? ruleDays(String triggerType, int? entered) {
  if (triggerType == 'on_due') return 0;
  return entered == null || entered < 1 || entered > 365 ? null : entered;
}

/// Arabic counts agree with the noun: يوم واحد، يومين، 3 أيام، 11 يومًا.
String arabicDays(int n) => switch (n) {
  1 => 'يوم واحد',
  2 => 'يومين',
  >= 3 && <= 10 => '$n أيام',
  _ => '$n يومًا',
};
