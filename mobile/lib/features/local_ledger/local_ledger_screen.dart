import '../../core/formatting/arabic_elapsed.dart';
import 'package:muthbat/shared/widgets/account_components.dart';
import 'package:muthbat/core/finance/money.dart';
import 'package:muthbat/core/finance/currency_info.dart';
import 'package:muthbat/shared/widgets/empty_state.dart';
import 'package:muthbat/shared/widgets/home_components.dart';
import 'package:muthbat/shared/widgets/legal_support_sheets.dart';

import 'package:muthbat/app/theme/app_decorations.dart';
import 'package:muthbat/app/theme/app_scale.dart';
import '../../app/theme/app_typography.dart';
import 'local_pdf_preview.dart';

import '../../core/security/cloud_session.dart';
import 'package:muthbat/shared/widgets/top_notice.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:file_saver/file_saver.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../app/router/app_routes.dart';
import '../../app/theme/app_colors.dart';
import '../../core/config/supabase_config.dart';
import '../../core/database/db_encryption.dart';
import '../../core/database/app_database.dart';
import '../auth/presentation/controllers/auth_controller.dart';
import '../auth/presentation/validators/auth_validators.dart';
import '../expenses/data/expense_book.dart';
import '../expenses/data/expense_store.dart';
import '../expenses/presentation/expenses_card.dart';
import 'local_ledger_store.dart';
import 'notebook_cloud_backup.dart';
import 'notebook_cloud_backup_screen.dart';
import '../../core/services/cloud_error_text.dart';
import '../../core/services/network_status.dart';
import '../../core/services/push_notification_service.dart';
import '../auth/presentation/workspace_preference.dart';
import '../auth/presentation/widgets/workspace_switcher.dart';
import 'local_transfer_backup.dart';
import 'local_palette.dart';
import '../../app/theme/app_icons.dart';
import 'local_ledger_pdf.dart';
import 'local_analytics.dart';
import 'local_directory.dart';
import 'local_entry_screen.dart';
import 'local_customer_screen.dart';

/// The local route does not instantiate AuthController or wait for the network.
class LocalLedgerScreen extends StatefulWidget {
  const LocalLedgerScreen({super.key, this.store});
  final LocalLedgerStore? store;
  @override
  State<LocalLedgerScreen> createState() => _LocalLedgerScreenState();
}

class _LocalLedgerScreenState extends State<LocalLedgerScreen> {
  ButtonStyle get _headerActionStyle => accountActionStyle;
  LocalLedgerStore get store => widget.store ?? LocalLedgerStore.instance;
  JsonMap? doc;
  LocalBackupStatus? backupStatus;
  String? error;
  bool loading = true;
  bool busy = false;
  String search = '';
  String? selected;
  int tab = 0;

  Future<void> openAccount() async {
    if (!SupabaseConfig.cloudReady) {
      throw StateError('الحساب غير متاح في هذه النسخة. دفتر جهازك محفوظ.');
    }
    final container = ProviderScope.containerOf(context, listen: false);
    await container.read(authControllerProvider.notifier).ready;
    if (!mounted) return;
    final account = container.read(authControllerProvider);
    final transferred =
        doc?['transfer_state'] == 'complete' &&
        doc?['owner_id'] == account.userId;
    if (transferred) {
      final businessId = doc?['server_business_id'] as String?;
      if (businessId == null) {
        throw StateError('معرّف النشاط المنقول غير موجود.');
      }
      if (account.activeBusinessId != businessId ||
          !account.businessAccessChecked) {
        await container
            .read(authControllerProvider.notifier)
            .activateImportedBusiness(businessId);
        if (!mounted) return;
      }
    }
    final route = !account.hasLocalAccess
        ? AppRoutes.login
        : transferred
        ? AppRoutes.merchantHome
        : account.userType == 'customer'
        ? AppRoutes.customerHome
        : account.requiresBusinessSetup
        ? AppRoutes.businessSetup
        : AppRoutes.merchantHome;
    if (route == AppRoutes.customerHome || route == AppRoutes.merchantHome) {
      await WorkspacePreference.save(
        account.userId,
        route == AppRoutes.customerHome ? 'customer' : 'merchant',
      );
      if (!mounted) return;
    }
    await Navigator.pushNamed(context, route);
    await reload();
  }

  late final expenses = ExpenseStore(ledger: store);

  /// A notebook, or personal expenses without one.
  bool get canBackUp => doc != null || (backupStatus?.hasData ?? false);

  Future<void> backup() async {
    final choice = await _promptBackupPassword();
    if (choice == null) return; // dialog dismissed/cancelled
    final copy = await store.backupAll(
      password: choice.password.isEmpty ? null : choice.password,
      includeExpenses: choice.expenses,
    );
    final status = await shareBytes(
      utf8.encode(copy.text),
      'muthbat-backup-${DateTime.now().millisecondsSinceEpoch}.json',
      'application/json',
    );
    // "Success" only means an app was chosen; the file may still have been
    // discarded there. It counts as a backup once the person says it arrived.
    if (status == ShareResultStatus.success) {
      if (!mounted) return;
      final arrived = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('هل وصلت النسخة؟'),
          content: const Text(
            'هل أكملت إرسال الملف أو حفظه في التطبيق الذي اخترته؟ لا تُحسب '
            'النسخة محفوظة إلا إذا وصلت فعلًا.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('لم أكمل'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('نعم، وصلت'),
            ),
          ],
        ),
      );
      if (arrived != true) return;
      await store.markBackedUp(copy.fingerprint);
      if (mounted) {
        TopNotice.of(context).showSnackBar(
          const SnackBar(content: Text('سُجّلت النسخة الاحتياطية.')),
        );
      }
    } else if (status == ShareResultStatus.unavailable && mounted) {
      TopNotice.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'تعذر التأكد من حفظ النسخة. استخدم «حفظ نسخة على الجهاز» لتسجيلها كنسخة مؤكدة.',
          ),
        ),
      );
    }
  }

  Future<void> saveLocalBackup() async {
    final choice = await _promptBackupPassword();
    if (choice == null || !mounted) return;
    final copy = await store.backupAll(
      password: choice.password.isEmpty ? null : choice.password,
      includeExpenses: choice.expenses,
    );
    final path = await FileSaver.instance.saveAs(
      name: 'muthbat-backup-${DateTime.now().millisecondsSinceEpoch}',
      bytes: Uint8List.fromList(utf8.encode(copy.text)),
      fileExtension: 'json',
      mimeType: MimeType.custom,
      customMimeType: 'application/json',
    );
    if (path == null || path.isEmpty) return;
    await store.markBackedUp(copy.fingerprint);
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(
          Icons.check_circle_rounded,
          color: AppColors.success,
          size: 36,
        ),
        title: const Text('تم حفظ النسخة بنجاح', textAlign: TextAlign.center),
        content: const Text(
          'تشمل النسخة كل دفاتر هذا الجهاز. يمكنك الوصول إليها من تطبيق الملفات واستعادتها عند الحاجة. انسخها إلى مكان خارج الهاتف حتى تبقى إن ضاع.',
          textAlign: TextAlign.center,
          style: TextStyle(color: AppColors.textSecondary, height: 1.6),
        ),
        actionsAlignment: MainAxisAlignment.center,
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('حسنًا'),
          ),
        ],
      ),
    );
  }

  Future<void> openSettings() async {
    bool working = false;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (settingsContext) => StatefulBuilder(
          builder: (settingsContext, update) {
            Future<void> action(Future<void> Function() task) async {
              if (working) return;
              update(() => working = true);
              try {
                await run(task);
              } finally {
                if (settingsContext.mounted) update(() => working = false);
              }
            }

            Widget option(
              IconData icon,
              String title,
              String subtitle,
              Future<void> Function()? task,
            ) => AccountOption(
              icon: icon,
              title: title,
              subtitle: subtitle,
              onTap: working || task == null ? null : () => action(task),
            );
            return Scaffold(
              backgroundColor: AppColors.backgroundLight,
              appBar: AppBar(
                backgroundColor: AppColors.backgroundLight,
                foregroundColor: AppColors.textPrimary,
                toolbarHeight: 56,
                titleSpacing: 4,
                title: const Text(
                  'الإعدادات',
                  style: TextStyle(
                    fontSize: AppTypeSize.title,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              body: ListView(
                padding: const EdgeInsets.all(AppSpace.lg),
                children: [
                  if (working) const LinearProgressIndicator(),
                  notebookIdentity(doc),
                  const SizedBox(height: 20),
                  AccountOptionGroup(
                    title: 'دفاتر الحساب',
                    children: [
                      option(
                        Icons.library_books_outlined,
                        'التبديل بين الدفاتر',
                        'فتح الدفتر الأصلي أو أي نسخة مستعادة',
                        () async {
                          final notebooks = await store.notebooks();
                          if (!settingsContext.mounted) return;
                          final id = await showModalBottomSheet<String>(
                            context: settingsContext,
                            isScrollControlled: true,
                            builder: (sheetContext) => SafeArea(
                              child: SizedBox(
                                height:
                                    MediaQuery.sizeOf(sheetContext).height * .6,
                                child: Column(
                                  children: [
                                    const Padding(
                                      padding: EdgeInsets.all(AppSpace.lg),
                                      child: Text(
                                        'دفاتر الحساب',
                                        style: TextStyle(
                                          fontSize: AppTypeSize.title,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                    Expanded(
                                      child: ListView.builder(
                                        itemCount: notebooks.length,
                                        itemBuilder: (_, i) {
                                          final notebook = notebooks[i];
                                          final active =
                                              notebook['id'] == doc?['id'];
                                          return ListTile(
                                            leading: Icon(
                                              active
                                                  ? Icons.check_circle_rounded
                                                  : Icons.book_outlined,
                                              color: AppColors.primary,
                                            ),
                                            title: Text(
                                              notebook['name'].toString(),
                                            ),
                                            subtitle: Text(
                                              '${(notebook['customers'] as List).length} عميل • ${(notebook['entries'] as List).length} حركة • ${CurrencyCatalog.forCode(notebook['currency'].toString()).name}',
                                            ),
                                            trailing: active
                                                ? const Text('الحالي')
                                                : null,
                                            onTap: () => Navigator.pop(
                                              sheetContext,
                                              notebook['id'].toString(),
                                            ),
                                          );
                                        },
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                          if (id == null || !mounted) return;
                          await store.selectNotebook(id);
                          setState(() {
                            selected = null;
                            tab = 0;
                          });
                          await reload();
                        },
                      ),
                    ],
                  ),
                  AccountOptionGroup(
                    title: 'النسخ الاحتياطي والاستعادة',
                    note: doc != null
                        ? 'تُفتح النسخة المستعادة كدفتر منفصل، مع الاحتفاظ بدفترك الحالي.'
                        : canBackUp
                        ? 'تشمل النسخة مصروفاتك الشخصية المحفوظة على الجهاز.'
                        : 'أنشئ دفترًا أو استعد نسخة لتفعيل خيارات الحفظ.',
                    children: [
                      option(
                        Icons.save_alt_rounded,
                        'حفظ نسخة على الجهاز',
                        'اختر مجلدًا على الجهاز لحفظ ملف النسخة',
                        canBackUp ? saveLocalBackup : null,
                      ),
                      option(
                        AppIcons.share,
                        'مشاركة نسخة احتياطية',
                        'إرسال ملف يمكن حمايته بكلمة مرور',
                        canBackUp ? backup : null,
                      ),
                      option(
                        Icons.restore_rounded,
                        'استعادة من ملف',
                        'اختيار نسخة احتياطية بصيغة JSON',
                        restore,
                      ),
                      if (SupabaseConfig.cloudReady)
                        option(
                          Icons.cloud_outlined,
                          'النسخ السحابي',
                          'نسخ تلقائي إلى حسابك واستعادة على أي هاتف',
                          cloudBackup,
                        ),
                    ],
                  ),
                  AccountOptionGroup(
                    title: 'الحماية',
                    children: [
                      option(
                        AppIcons.lock,
                        'قفل التطبيق والبصمة',
                        'إدارة حماية الدخول على هذا الجهاز',
                        () async {
                          await Navigator.pushNamed(
                            settingsContext,
                            AppRoutes.appLockSettings,
                          );
                        },
                      ),
                    ],
                  ),
                  AccountOptionGroup(
                    title: 'المساعدة',
                    children: [
                      option(
                        Icons.support_agent_rounded,
                        'التواصل مع الدعم',
                        'المساعدة الفنية والاستفسارات',
                        () async {
                          await openSupportSheet(settingsContext);
                        },
                      ),
                      option(
                        Icons.privacy_tip_outlined,
                        'سياسة الخصوصية وشروط الاستخدام',
                        'حماية البيانات وضوابط استخدام المنصة',
                        () async {
                          await openLegalAndPrivacySheet(settingsContext);
                        },
                      ),
                    ],
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  /// Returns the chosen password, `''` when the user opted out of
  /// protection, or `null` when the dialog was cancelled/dismissed.
  /// Also whether personal expenses go into the copy, asked only when there
  /// are some beside a notebook.
  Future<({String password, bool expenses})?> _promptBackupPassword() async {
    var askExpenses = false;
    try {
      askExpenses = doc != null && (await expenses.books()).isNotEmpty;
    } catch (_) {
      // Unreadable expenses are not in the copy anyway.
    }
    if (!mounted) return null;
    var include = true;
    final controller = TextEditingController();
    final confirmController = TextEditingController();
    var protect = true;
    String? error;
    final result = await showDialog<({String password, bool expenses})>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) {
          return AlertDialog(
            title: const Text('نسخة احتياطية'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'يمكنك حماية النسخة بكلمة مرور حتى لا يقرأها أحد إن وصلت إلى شخص آخر.',
                  ),
                  const SizedBox(height: 8),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: protect,
                    onChanged: (v) => setDialogState(() => protect = v ?? true),
                    title: const Text('حماية النسخة بكلمة مرور'),
                    controlAffinity: ListTileControlAffinity.leading,
                  ),
                  if (protect) ...[
                    TextField(
                      controller: controller,
                      obscureText: true,
                      decoration: const InputDecoration(
                        labelText: 'كلمة المرور',
                      ),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: confirmController,
                      obscureText: true,
                      decoration: const InputDecoration(
                        labelText: 'تأكيد كلمة المرور',
                      ),
                    ),
                  ],
                  if (askExpenses)
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      value: include,
                      onChanged: (v) =>
                          setDialogState(() => include = v ?? true),
                      title: const Text('تضمين «مصروفاتي»'),
                      subtitle: const Text(
                        'أزل العلامة إن كانت النسخة لشخص آخر.',
                      ),
                      controlAffinity: ListTileControlAffinity.leading,
                    ),
                  if (error != null) ...[
                    const SizedBox(height: 8),
                    Text(error!, style: const TextStyle(color: AppColors.red)),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('إلغاء'),
              ),
              FilledButton(
                onPressed: () {
                  if (!protect) {
                    Navigator.pop(context, (password: '', expenses: include));
                    return;
                  }
                  if (controller.text.length < 6) {
                    setDialogState(
                      () => error = 'كلمة المرور 6 أحرف على الأقل',
                    );
                    return;
                  }
                  if (LocalLedgerStore.passwordDigits(controller.text) !=
                      LocalLedgerStore.passwordDigits(confirmController.text)) {
                    setDialogState(() => error = 'كلمتا المرور غير متطابقتين');
                    return;
                  }
                  Navigator.pop(context, (
                    password: controller.text,
                    expenses: include,
                  ));
                },
                child: const Text('إنشاء النسخة'),
              ),
            ],
          );
        },
      ),
    );
    return result;
  }

  /// What the customers owe and what was paid in advance, in one currency.
  static String balanceLine(JsonMap d, String code) {
    var owed = 0;
    var advance = 0;
    for (final customer in d['customers'] as List) {
      final value = LocalLedgerStore.balance(
        d,
        customer['id'] as String,
        currency: code,
      );
      if (value > 0) owed += value;
      if (value < 0) advance -= value;
    }
    final parts = [
      'لك عند العملاء ${LocalLedgerStore.display(owed, code)}',
      if (advance > 0)
        'مدفوع مقدمًا ${LocalLedgerStore.display(advance, code)}',
    ];
    return parts.join(' • ');
  }

  static String entryCountLine(JsonMap d) {
    final all = (d['entries'] as List).length;
    final active = LocalLedgerStore.activeEntryCount(d);
    return all == active
        ? '$active حركة'
        : '$active حركة سارية • ${all - active} ملغاة أو تصحيح';
  }

  Future<void> editNotebook(JsonMap d) async {
    final id = d['id'] as String;
    final name = TextEditingController(text: d['name'].toString());
    var currency = d['currency'].toString();
    final canChangeCurrency = (d['entries'] as List).isEmpty;
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('تعديل الدفتر'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: name,
                maxLength: 120,
                decoration: const InputDecoration(labelText: 'اسم الدفتر'),
              ),
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                initialValue: currency,
                decoration: const InputDecoration(labelText: 'عملة الدفتر'),
                items: [
                  for (final code in LocalLedgerStore.supportedCurrencies)
                    DropdownMenuItem(
                      value: code,
                      child: Text(CurrencyCatalog.forCode(code).name),
                    ),
                ],
                onChanged: canChangeCurrency
                    ? (value) => update(() => currency = value ?? currency)
                    : null,
              ),
              if (!canChangeCurrency) ...[
                const SizedBox(height: 8),
                const Text(
                  'لا تتغير عملة الدفتر بعد أول حركة. اختر عملة كل قيد جديد عند تسجيله.',
                  style: TextStyle(color: AppColors.textSecondary),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('حفظ'),
            ),
          ],
        ),
      ),
    );
    // Not disposed here: the closing dialog still reads it while it fades.
    final newName = name.text;
    if (saved != true || !mounted) return;
    await run(() async {
      if (newName.trim() != d['name']) await store.rename(id, newName);
      if (currency != d['currency']) await store.changeCurrency(id, currency);
    });
  }

  Future<void> deleteNotebook(JsonMap d) async {
    final name = d['name'].toString();
    final local = d['transfer_state'] == 'local';
    final typed = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('حذف الدفتر من الجهاز'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                local
                    ? 'سيُحذف «$name» بكل عملائه وحركاته من هذا الجهاز، ولا يمكن '
                          'التراجع. احفظ نسخة احتياطية أولًا إن أردت الرجوع إليه.'
                    : 'هذه نسخة محلية من دفتر نُقل إلى حساب التاجر. بياناته '
                          'في الحساب لا تتأثر.',
              ),
              const SizedBox(height: 12),
              Text('اكتب اسم الدفتر للتأكيد: $name'),
              TextField(controller: typed, onChanged: (_) => update(() {})),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: AppColors.error),
              onPressed: typed.text.trim() == name.trim()
                  ? () => Navigator.pop(context, true)
                  : null,
              child: const Text('حذف'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !mounted) return;
    await store.deleteNotebook(d['id'] as String);
    if (!mounted) return;
    setState(() {
      selected = null;
      tab = 0;
    });
    TopNotice.of(
      context,
    ).showSnackBar(SnackBar(content: Text('حُذف «$name» من هذا الجهاز.')));
  }

  /// The green card of the account and settings pages.
  Widget notebookIdentity(JsonMap? d) => AccountIdentity(
    heading: 'دفتر حساب محلي',
    icon: Icons.menu_book_rounded,
    badge: d == null
        ? null
        : LocalLedgerStore.isMultiCurrency(d)
        ? 'متعدد العملات'
        : CurrencyCatalog.forCode(d['currency'].toString()).name,
    title: d?['name']?.toString() ?? 'دفتر حسابي',
    subtitle: switch (d?['transfer_state']) {
      'complete' => 'نسخة محلية محفوظة بعد النقل',
      'transferring' => 'نقل لم يكتمل • للقراءة فقط',
      _ => 'محفوظ على جهازك ويعمل دون إنترنت',
    },
    stats: [
      if (d != null) ...[
        ('العملاء', '${(d['customers'] as List).length}'),
        ('الحركات', '${LocalLedgerStore.activeEntryCount(d)}'),
      ],
    ],
  );

  Widget accountPanel(JsonMap d) {
    return ListView(
      padding: const EdgeInsets.all(AppSpace.xl),
      children: [
        notebookIdentity(d),
        const SizedBox(height: 20),
        AccountOptionGroup(
          title: 'بيانات الدفتر',
          children: [
            if (d['transfer_state'] == 'local')
              AccountOption(
                icon: Icons.edit_outlined,
                title: 'اسم الدفتر وعملته',
                subtitle:
                    '${d['name']} • ${CurrencyCatalog.forCode(d['currency'].toString()).name}',
                onTap: busy ? null : () => editNotebook(d),
              ),
            for (final code in LocalLedgerStore.currenciesIn(d))
              AccountOption.info(
                icon: Icons.payments_outlined,
                title: 'الأرصدة • ${CurrencyCatalog.forCode(code).name}',
                subtitle: balanceLine(d, code),
              ),
            AccountOption.info(
              icon: Icons.people_outline_rounded,
              title: 'العملاء',
              subtitle: '${(d['customers'] as List).length} عميل',
            ),
            AccountOption.info(
              icon: Icons.receipt_long_outlined,
              title: 'الحركات المسجلة',
              subtitle: entryCountLine(d),
            ),
          ],
        ),
        if (backupStatus != null && backupStatus!.hasData) ...[
          BackupStatusCard(
            status: backupStatus!,
            onBackup: busy ? null : () => run(saveLocalBackup),
          ),
          const SizedBox(height: 20),
        ],
        transferSection(d),
        const SizedBox(height: 20),
        AccountOptionGroup(
          title: 'إدارة الدفتر',
          note:
              'تُحفظ بيانات هذا الدفتر على جهازك. احفظ نسخة احتياطية من الإعدادات لاستعادتها عند الحاجة.',
          children: [
            AccountOption(
              icon: Icons.settings_outlined,
              title: 'الإعدادات',
              subtitle: 'الدفاتر والنسخ الاحتياطي والحماية',
              onTap: busy ? null : openSettings,
            ),
            if (d['transfer_state'] != 'transferring')
              AccountOption(
                icon: Icons.delete_outline_rounded,
                title: 'حذف هذا الدفتر من الجهاز',
                subtitle: 'يطلب كتابة اسم الدفتر قبل الحذف',
                destructive: true,
                onTap: busy ? null : () => run(() => deleteNotebook(d)),
              ),
          ],
        ),
      ],
    );
  }

  /// Moving the notebook to a merchant account: start it, resume it, or
  /// get out of a transfer that cannot be finished.
  Widget transferSection(JsonMap d) {
    final state = d['transfer_state'];
    final cloud = SupabaseConfig.cloudReady;
    if (state == 'complete') {
      if (!cloud) return const SizedBox.shrink();
      return FilledButton.icon(
        onPressed: busy ? null : () => run(openAccount),
        icon: const Icon(Icons.storefront_outlined),
        label: const Text('متابعة إلى حساب التاجر'),
      );
    }
    if (state == 'transferring') {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(AppSpace.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'النقل لم يكتمل',
                style: AppTypography.titleMedium(color: AppColors.warning),
              ),
              const SizedBox(height: 6),
              const Text(
                'الدفتر للقراءة فقط حتى يكتمل النقل أو يُلغى. استكمله بالحساب '
                'الذي بدأه، ولا تُنشئ دفترًا بديلًا.',
              ),
              const SizedBox(height: 12),
              if (cloud) ...[
                FilledButton.icon(
                  onPressed: busy ? null : () => run(activateCloud),
                  icon: const Icon(Icons.cloud_upload_outlined),
                  label: const Text('استكمال نقل الدفتر'),
                ),
                const SizedBox(height: 8),
                OutlinedButton(
                  onPressed: busy ? null : () => run(cancelTransfer),
                  child: const Text('إلغاء النقل والعودة إلى الدفتر'),
                ),
              ],
              TextButton(
                onPressed: busy ? null : () => run(continueInCopy),
                child: const Text('متابعة العمل في نسخة جديدة'),
              ),
            ],
          ),
        ),
      );
    }
    if (!cloud) return const SizedBox.shrink();
    // Refused before anything is frozen: the import takes one currency.
    final multi = LocalLedgerStore.isMultiCurrency(d);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FilledButton.icon(
          onPressed: busy || multi ? null : () => run(activateCloud),
          icon: const Icon(Icons.cloud_upload_outlined),
          label: const Text('نقل الدفتر إلى حساب تاجر'),
        ),
        const SizedBox(height: 6),
        Text(
          multi
              ? 'هذا الدفتر فيه أكثر من عملة، ونقل الدفاتر متعددة العملات غير '
                    'متاح بعد. بياناتك محفوظة على جهازك ويمكنك مواصلة العمل.'
              : 'يُنشأ متجر جديد في حسابك بعملاء الدفتر وقيوده، بعد نسخة '
                    'احتياطية مشفرة تلقائية. يحتاج النقل إلى إنترنت.',
          style: AppTypography.bodySmall(color: AppColors.textSecondary),
        ),
      ],
    );
  }

  /// Returns a reserved notebook to local use, only after the server
  /// confirms it never received it.
  Future<void> cancelTransfer() async {
    // Offline the session may look expired; signing in is not what is missing.
    if (!await NetworkStatus.isOnline()) throw StateError(_offlineText);
    if (!mounted) return;
    final notebookId = doc!['id'] as String;
    final client = Supabase.instance.client;
    final user = client.auth.currentUser;
    if (user == null ||
        user.id != doc!['owner_id'] ||
        !canUseCloudSession(
          client.auth.currentSession,
          AppDatabase.instance.accountId,
        )) {
      throw StateError(
        'سجّل الدخول بالحساب الذي بدأ النقل لإلغائه، أو تابع العمل في نسخة جديدة.',
      );
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('إلغاء نقل الدفتر؟'),
        content: const Text(
          'سنتأكد أولًا أن الدفتر لم يصل إلى حسابك. إن لم يصل يعود الدفتر '
          'للعمل على هذا الجهاز كما كان.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('رجوع'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('إلغاء النقل'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await client
          .rpc(
            'verify_local_notebook_import',
            params: {'p_notebook_id': notebookId},
          )
          .timeout(const Duration(seconds: 30));
      throw StateError(
        'وصل الدفتر إلى حسابك بالفعل، فلا يمكن إلغاء النقل. اضغط «استكمال نقل الدفتر» لإنهائه.',
      );
    } on PostgrestException catch (e) {
      // P0002: the server has no import of this notebook.
      if (e.code != 'P0002') rethrow;
    }
    await store.cancelTransfer(user.id, notebookId: notebookId);
    if (mounted) {
      TopNotice.of(context).showSnackBar(
        const SnackBar(
          content: Text('أُلغي النقل، ويمكنك مواصلة العمل في الدفتر.'),
        ),
      );
    }
  }

  /// The way out when the transfer can be neither finished nor cancelled,
  /// for example because its account was deleted.
  Future<void> continueInCopy() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('متابعة العمل في نسخة جديدة؟'),
        content: const Text(
          'يُنسخ الدفتر بعملائه وقيوده إلى دفتر جديد تعمل عليه، ويبقى الأصل '
          'للقراءة. إن كان النقل قد وصل إلى حسابك فلا تنقل النسخة إلى الحساب '
          'نفسه، حتى لا تتكرر القيود.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('رجوع'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('إنشاء النسخة'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await store.continueInCopy(doc!['id'] as String);
    if (!mounted) return;
    setState(() {
      selected = null;
      tab = 0;
    });
    TopNotice.of(context).showSnackBar(
      const SnackBar(
        content: Text('فُتحت النسخة الجديدة، ويمكنك العمل عليها.'),
      ),
    );
  }

  /// When the notebook file cannot be opened: keep it aside and start an
  /// empty notebook, so a backup can be restored.
  Future<void> setAsideUnreadable() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('الدفتر لا يفتح'),
        content: const Text(
          'إن تكرر الخطأ بعد إعادة تشغيل الهاتف، يمكن حفظ ملف الدفتر الحالي '
          'جانبًا (لا يُحذف) وبدء دفتر فارغ، ثم استعادة آخر نسخة احتياطية '
          'من الإعدادات. ما سُجّل بعد آخر نسخة لن يظهر.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('رجوع'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('حفظه جانبًا والبدء من جديد'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await store.setAsideUnreadableFile();
    } catch (e) {
      if (mounted) {
        TopNotice.of(context).showSnackBar(
          SnackBar(
            content: Text(
              e is StateError ? e.message.toString() : 'تعذر حفظ الملف جانبًا.',
            ),
          ),
        );
      }
    }
    await reload();
  }

  @override
  void initState() {
    super.initState();
    ExpenseStore.changes.addListener(_expensesChanged);
    reload();
  }

  @override
  void dispose() {
    ExpenseStore.changes.removeListener(_expensesChanged);
    super.dispose();
  }

  /// Expenses count for the backup as much as the debts do.
  Future<void> _expensesChanged() async {
    final status = await _readBackupStatus();
    if (mounted) setState(() => backupStatus = status);
  }

  Future<LocalBackupStatus?> _readBackupStatus() async {
    try {
      final status = await store.backupStatus();
      unawaited(
        PushNotificationService.instance.syncBackupReminder(
          needed: status.hasUnbackedChanges,
          lastBackupAt: status.lastBackupAt,
        ),
      );
      return status;
    } catch (_) {
      return null;
    }
  }

  Future<void> reload() async {
    try {
      final value = await store.current();
      final status = await _readBackupStatus();
      if (mounted) {
        setState(() {
          backupStatus = status;
          doc = value;
          loading = false;
          error = null;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          error = 'تعذر فتح الدفتر. لم تُحذف أي بيانات.';
          loading = false;
        });
      }
    }
  }

  Future<void> run(Future<void> Function() action) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await action();
      await reload();
    } catch (e) {
      if (mounted) {
        String? serviceMessage;
        if (e is FunctionException && e.details is Map) {
          final problem = (e.details as Map)['error'];
          if (problem is Map && problem['message'] is String) {
            serviceMessage = problem['message'] as String;
          }
        }
        TopNotice.of(context).showSnackBar(
          SnackBar(
            content: Text(
              e is FormatException
                  ? (_isArabic(e.message) ? e.message : _notABackup)
                  : e is StateError
                  ? e.message.toString()
                  : isNetworkError(e)
                  ? _offlineText
                  : serviceMessage ??
                        'تعذر إكمال العملية. بياناتك محفوظة؛ حاول مجددًا.',
            ),
          ),
        );
      }
    } finally {
      await reload();
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> setup() async {
    final name = TextEditingController();
    String currency = 'YER';
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: const Text('ابدأ دفتر حساب'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: name,
                maxLength: 120,
                decoration: const InputDecoration(
                  labelText: 'اسم الدفتر (اختياري)',
                  hintText: 'حساباتي',
                ),
              ),
              DropdownButtonFormField<String>(
                initialValue: currency,
                decoration: const InputDecoration(labelText: 'العملة الأساسية'),
                items: const [
                  DropdownMenuItem(value: 'YER', child: Text('ريال يمني')),
                  DropdownMenuItem(value: 'SAR', child: Text('ريال سعودي')),
                  DropdownMenuItem(value: 'USD', child: Text('دولار أمريكي')),
                ],
                onChanged: (v) => update(() => currency = v!),
              ),
              const SizedBox(height: 12),
              const Text(
                'يمكنك تعديل الاسم لاحقًا من لوحة الدفتر، والعملة حتى تسجيل أول حركة.',
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('رجوع'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('ابدأ'),
            ),
          ],
        ),
      ),
    );
    final value = name.text;
    // Dialog route animations may still reference its controllers.
    if (accepted == true) await run(() => store.create(value, currency));
  }

  Future<void> addCustomer() async {
    if (busy || doc == null || doc!['transfer_state'] != 'local') return;
    final id = await LocalCustomerScreen.open(context, store);
    if (!mounted) return;
    await reload();
    if (!mounted || id == null) return;
    setState(() {
      tab = 1;
      selected = id;
    });
  }

  Future<void> entry({String? customerId, String initialType = 'debt'}) async {
    if (busy || doc == null) return;
    final id = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => LocalEntryScreen(
          store: store,
          document: doc!,
          customerId: customerId,
          initialType: initialType,
        ),
      ),
    );
    if (!mounted) return;
    if (id != null) setState(() => selected = id);
    await reload();
  }

  Future<void> reverse(JsonMap e) async {
    final reason = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('عكس العملية'),
        content: TextField(
          controller: reason,
          maxLength: 500,
          decoration: const InputDecoration(
            labelText: 'سبب العكس',
            helperText: 'يبقى الأصل محفوظًا ويضاف قيد معاكس.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('عكس'),
          ),
        ],
      ),
    );
    if (ok == true) await run(() => store.reverse(e['id'], reason.text));
  }

  Future<ShareResultStatus?> shareBytes(
    List<int> bytes,
    String filename,
    String mime,
  ) async {
    final directory = await getTemporaryDirectory();
    final file = File('${directory.path}/$filename');
    await file.writeAsBytes(bytes, flush: true);
    try {
      if (!mounted) return null;
      final box = context.findRenderObject() as RenderBox?;
      final result = await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path, mimeType: mime)],
          sharePositionOrigin: box == null
              ? null
              : box.localToGlobal(Offset.zero) & box.size,
        ),
      );
      return result.status;
    } finally {
      // The receiving app has its own copy; never leave the ledger, possibly
      // unencrypted, behind in the cache.
      try {
        if (await file.exists()) await file.delete();
      } catch (_) {}
    }
  }

  Future<void> restore() async {
    // Any file type: a backup received by WhatsApp or downloaded often
    // loses its .json name or type, and the content is verified below.
    final result = await FilePicker.pickFile(type: FileType.any);
    if (result == null) return;
    if (await result.length() > 20 * 1024 * 1024) {
      throw const FormatException('الملف أكبر من الحجم المدعوم');
    }
    final String text;
    try {
      text = utf8.decode(await result.readAsBytes());
    } on FormatException {
      throw const FormatException(_notABackup);
    }
    String? password;
    if (LocalLedgerStore.looksLikeEncryptedBackup(text)) {
      password = await _promptRestorePassword();
      if (password == null) return; // cancelled
    }
    final LocalRestoreResult outcome;
    try {
      outcome = await store.restoreDetailed(text, password: password);
    } on FormatException catch (e) {
      // Our own checks explain in Arabic; a parser error is not shown as is.
      throw FormatException(_isArabic(e.message) ? e.message : _notABackup);
    }
    await showRestored(outcome);
  }

  Future<void> cloudBackup() async {
    final outcome = await Navigator.push<LocalRestoreResult>(
      context,
      MaterialPageRoute(
        builder: (pageContext) => NotebookCloudBackupScreen(
          backup: widget.store == null
              ? NotebookCloudBackup.instance
              : NotebookCloudBackup(store: store),
          onSignIn: () => Navigator.push<void>(
            pageContext,
            MaterialPageRoute(
              builder: (_) => LocalAccountScreen(
                businessName: doc?['name']?.toString() ?? 'دفتر حساب',
              ),
            ),
          ),
        ),
      ),
    );
    if (outcome != null) await showRestored(outcome);
  }

  Future<void> showRestored(LocalRestoreResult outcome) async {
    if (!mounted) return;
    setState(() {
      selected = null;
      tab = 0;
    });
    await reload();
    if (!mounted) return;
    var replaced = 0;
    for (final conflict in outcome.expenseConflicts) {
      if (await _askReplaceExpenses(conflict)) {
        await store.replaceExpenseBook(conflict);
        replaced++;
      }
      if (!mounted) return;
    }
    if (replaced > 0) await reload();
    if (!mounted) return;
    final skipped = outcome.skippedReasons.length;
    final expensesBack = outcome.expensesAdded + replaced > 0;
    final message = [
      if (outcome.added == 0 && expensesBack)
        'عادت مصروفاتك من النسخة.'
      else if (outcome.added == 0)
        outcome.restored > 1
            ? 'دفاتر هذه النسخة موجودة على الجهاز بالفعل، ولم يتغير شيء.'
            : 'هذه النسخة موجودة على الجهاز بالفعل، ولم يتغير شيء.'
      else if (outcome.restored > 1)
        'تمت استعادة ${outcome.restored} دفاتر من النسخة.'
      else
        'تمت استعادة النسخة وفتحها.',
      if (outcome.added > 0 && expensesBack) 'وعادت مصروفاتك.',
      if (skipped > 0)
        'لم يُستعد $skipped مما في النسخة: '
            '${outcome.skippedReasons.first}',
    ].join(' ');
    TopNotice.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<bool> _askReplaceExpenses(ExpenseConflict conflict) async {
    String line(BookMap book) {
      final ops = ExpenseBook.ops(book).toList()..sort(ExpenseBook.compareOps);
      if (ops.isEmpty) return 'لا توجد عمليات';
      return '${ops.length} عملية، آخرها ${ops.last['day']}';
    }

    final replace = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('مصروفاتك على الجهاز تختلف عن النسخة'),
        content: Text(
          'على الجهاز: ${line(conflict.kept)}\n'
          'في النسخة: ${line(conflict.backup)}\n\n'
          'الاستبدال يحذف المصروفات الموجودة على الجهاز الآن.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('استبدله بما في النسخة'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('أبقِ الموجود'),
          ),
        ],
      ),
    );
    return replace == true;
  }

  Future<String?> _promptRestorePassword() async {
    final controller = TextEditingController();
    String? error;
    return showDialog<String>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('نسخة محمية بكلمة مرور'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: controller,
                obscureText: true,
                autofocus: true,
                decoration: const InputDecoration(labelText: 'كلمة المرور'),
              ),
              if (error != null) ...[
                const SizedBox(height: 8),
                Text(error!, style: const TextStyle(color: AppColors.red)),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () {
                if (controller.text.isEmpty) {
                  setDialogState(() => error = 'أدخل كلمة المرور');
                  return;
                }
                Navigator.pop(context, controller.text);
              },
              child: const Text('استعادة'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> activateCloud() async {
    final reviewed = jsonDecode(jsonEncode(doc!)) as JsonMap;
    final summary = LocalLedgerStore.transferSummary(reviewed);
    final legacyCount = LocalLedgerStore.legacyPrecisionCount(reviewed);
    final categoryCount = summary['category_count'] as int;
    // The server imports a notebook in a single currency; moving entries in
    // other currencies would record them in the wrong one.
    if (LocalLedgerStore.isMultiCurrency(reviewed)) {
      throw StateError(
        'هذا الدفتر فيه أكثر من عملة، ونقل الدفاتر متعددة العملات للحساب غير متاح بعد. '
        'بياناتك محفوظة على جهازك ويمكنك مواصلة العمل.',
      );
    }
    if (!SupabaseConfig.cloudReady) {
      throw StateError(
        'الاتصال بالحساب غير متاح في هذه النسخة. يمكنك مواصلة العمل محليًا.',
      );
    }
    // Before the account form: offline it would ask someone who already has
    // an account to create one.
    if (!await NetworkStatus.isOnline()) throw StateError(_offlineText);
    if (!mounted) return;
    if (!canUseCloudSession(
      Supabase.instance.client.auth.currentSession,
      AppDatabase.instance.accountId,
    )) {
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => LocalAccountScreen(businessName: doc!['name']),
        ),
      );
      if (!mounted || Supabase.instance.client.auth.currentUser == null) return;
    }
    final client = Supabase.instance.client;
    requireCloudSession(client, AppDatabase.instance.accountId);
    final user = client.auth.currentUser!;
    if (reviewed['owner_id'] != null && reviewed['owner_id'] != user.id) {
      throw StateError(
        'سجّل الدخول بالحساب المرتبط بهذا الدفتر لاستكمال النقل.',
      );
    }
    String? expensesNote;
    try {
      expensesNote = ExpenseStore.transferNote(await expenses.books(), user.id);
    } catch (_) {
      // Unreadable expenses do not stop moving the notebook.
    }
    if (!mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('تفعيل الحفظ السحابي'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'سيُنشأ متجر مستقل باسم «${doc!['name']}» في حساب ${user.phone ?? ''}. لن يُدمج مع أي متجر موجود.',
              ),
              const SizedBox(height: 16),
              Text('العملاء: ${summary['customer_count']}'),
              Text('القيود: ${summary['entry_count']}'),
              if (legacyCount > 0)
                Text(
                  'يوجد $legacyCount من القيود القديمة بدقة أعلى من دقة العملة. ستُنقل بقيمها الأصلية دون تقريب. راجع الأرصدة قبل المتابعة.',
                  style: AppTypography.bodyMedium(color: AppColors.warning),
                ),
              Text('التصنيفات: ${summary['category_count']}'),
              Text(
                'العملة: ${CurrencyCatalog.forCode(summary['currency'].toString()).name}',
              ),
              Text(
                'صافي الأرصدة: ${LocalLedgerStore.display(summary['balance_minor'] as int, summary['currency'].toString())}',
              ),
              Text(
                'عملاء عليهم رصيد: ${summary['positive_balance_count']} • أرصدة مقدمة: ${summary['advance_balance_count']}',
              ),
              const SizedBox(height: 16),
              const Text(
                'ستُنشأ نسخة احتياطية مشفرة تلقائيًا قبل الرفع. بعد الحجز لا يمكن نقل الدفتر إلى حساب آخر، وإذا انقطع الاتصال يمكنك الاستئناف بالحساب نفسه.',
              ),
              if (expensesNote != null) ...[
                const SizedBox(height: 12),
                Text(expensesNote),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('إلغاء النقل'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('إنشاء متجر مستقل ونقل الدفتر'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    // Check deployment BEFORE freezing the local notebook.
    dynamic importVersion;
    try {
      importVersion = await client
          .rpc('local_notebook_import_version')
          .timeout(const Duration(seconds: 15));
    } catch (e) {
      if (isNetworkError(e)) throw StateError(_offlineText);
      throw StateError(
        'خدمة نقل الدفتر لم تصبح متاحة بعد. تابع العمل محليًا واحتفظ بنسخة احتياطية.',
      );
    }
    if (importVersion is! int || importVersion < 6) {
      throw StateError(
        'يلزم تحديث خدمة النقل لحفظ بيانات العملاء وتواريخ الحركات. دفتر الحساب ما زال متاحًا محليًا.',
      );
    }
    final capabilities = await client.functions
        .invoke(
          'local-notebook-import',
          body: {
            'action': 'capabilities',
            'notebook': {...reviewed, 'owner_id': user.id},
          },
        )
        .timeout(const Duration(seconds: 15));
    if (capabilities.data is! Map ||
        capabilities.data['version'] is! int ||
        capabilities.data['version'] < 6) {
      throw StateError(
        'خدمة نقل بيانات العملاء غير جاهزة. يمكنك متابعة العمل محليًا.',
      );
    }
    final backupDirectory = await getApplicationSupportDirectory();
    final transferBackupDirectory = Directory(
      '${backupDirectory.path}/transfer-backups',
    );
    final backupPassword = await DbEncryptionKeyStore().passphraseFor(
      'local_transfer_backup_${reviewed['id']}',
    );
    final backupFile = await ensureLocalTransferBackup(
      snapshot: reviewed,
      directory: transferBackupDirectory,
      password: backupPassword,
    );
    requireCloudSession(client, user.id);
    if (AppDatabase.instance.accountId != user.id) {
      throw StateError('تغيّر الحساب قبل النقل.');
    }
    final snapshot = await store.reserveTransfer(
      user.id,
      expectedSnapshot: reviewed,
    );
    await store.markTransferCheckpoint(
      user.id,
      'backup_created',
      backupPath: backupFile.path,
      notebookId: snapshot['id'] as String,
    );
    final response = await client.functions
        .invoke('local-notebook-import', body: {'notebook': snapshot})
        .timeout(const Duration(seconds: 60));
    final result = response.data;
    if (client.auth.currentUser?.id != user.id) {
      throw StateError(
        'تغيّر الحساب. أعد تسجيل الدخول بالحساب المرتبط لاستكمال النقل.',
      );
    }
    await store.markTransferCheckpoint(
      user.id,
      'uploaded',
      notebookId: snapshot['id'] as String,
    );
    if (result is! Map ||
        result['entry_count'] != (snapshot['entries'] as List).length ||
        result['customer_count'] != (snapshot['customers'] as List).length ||
        result['phone_count'] !=
            (snapshot['customers'] as List)
                .where((c) => (c['phone'] as String? ?? '').trim().isNotEmpty)
                .length ||
        result['business_id'] is! String ||
        (categoryCount > 0 && result['category_count'] != categoryCount)) {
      throw StateError(
        'لم يكتمل التحقق من النقل. أعد المحاولة؛ النسخة المحلية محفوظة.',
      );
    }
    final verification = await client
        .rpc(
          'verify_local_notebook_import',
          params: {'p_notebook_id': snapshot['id']},
        )
        .timeout(const Duration(seconds: 30));
    if (verification is! Map ||
        verification['verified'] != true ||
        verification['business_id'] != result['business_id'] ||
        verification['customer_count'] != summary['customer_count'] ||
        verification['entry_count'] != summary['entry_count'] ||
        verification['category_count'] != summary['category_count'] ||
        verification['currency'] != summary['currency'] ||
        verification['balance_minor'] != summary['balance_minor']) {
      throw StateError(
        'بيانات الخادم لا تطابق الدفتر المحلي. لم يُعلن نجاح النقل ويمكن استئنافه بأمان.',
      );
    }
    requireCloudSession(client, user.id);
    if (AppDatabase.instance.accountId != user.id) {
      throw StateError('تغيّر الحساب أثناء التحقق.');
    }
    await store.markTransferCheckpoint(
      user.id,
      'verified',
      notebookId: snapshot['id'] as String,
    );
    await store.completeTransfer(
      user.id,
      result['business_id'],
      notebookId: snapshot['id'] as String,
    );
    await reload();
    if (!mounted) return;
    final container = ProviderScope.containerOf(context, listen: false);
    await container
        .read(authControllerProvider.notifier)
        .activateImportedBusiness(result['business_id'] as String);
    if (mounted) {
      setState(() => tab = 3);
      TopNotice.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'تم نقل الدفتر وبيانات العملاء. حسابك جاهز لمواصلة العمل.',
          ),
        ),
      );
      await Navigator.pushNamed(context, AppRoutes.merchantHome);
      if (mounted) await reload();
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = doc;
    final customers = d == null ? <dynamic>[] : d['customers'] as List;
    final entries = d == null ? <dynamic>[] : d['entries'] as List;
    final homeEntries = LocalLedgerStore.chronological(
      entries,
    ).reversed.toList();
    final frozen = d != null && d['transfer_state'] != 'local';
    final customer = selected == null
        ? null
        : customers.where((c) => c['id'] == selected).firstOrNull;
    // The system back button steps back inside the notebook, like the
    // header's back arrow, before it leaves the app.
    final insideNotebook = customer != null || tab != 0;
    return PopScope(
      canPop: !insideNotebook,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || !insideNotebook) return;
        setState(() {
          if (selected != null) {
            selected = null;
          } else {
            tab = 0;
          }
        });
      },
      child: Scaffold(
        backgroundColor: LocalPalette.canvas,
        appBar: AppBar(
          backgroundColor: AppColors.backgroundLight,
          foregroundColor: AppColors.textPrimary,
          toolbarHeight: 20 + MediaQuery.textScalerOf(context).scale(38),
          centerTitle: false,
          titleSpacing: 12,
          automaticallyImplyLeading: false,
          elevation: 0,
          scrolledUnderElevation: 0,
          systemOverlayStyle: SystemUiOverlayStyle.dark.copyWith(
            statusBarColor: AppColors.transparent,
          ),
          titleTextStyle: const TextStyle(
            fontFamily: AppTypography.fontFamily,
            fontSize: AppTypeSize.title,
            fontWeight: FontWeight.w700,
            color: AppColors.textPrimary,
          ),
          title: customer == null && tab == 0
              ? WorkspaceSwitcherButton(
                  currentKind: 'local',
                  name: d?['name'] as String?,
                  notebookId: d?['id'] as String?,
                  store: store,
                  enabled: !busy,
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      customer?['name']?.toString() ??
                          [
                            'دفتر الحساب',
                            'العملاء',
                            'التقارير',
                            'إدارة الحساب',
                          ][tab],
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppTypography.titleSmall(),
                    ),
                    if (customer?['phone'] != null)
                      Text(
                        customer!['phone'].toString(),
                        textDirection: TextDirection.ltr,
                        style: AppTypography.caption(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                  ],
                ),
          leading: customer == null && tab == 0
              ? null
              : IconButton(
                  iconSize: 20,
                  onPressed: () => setState(() {
                    if (selected != null) {
                      selected = null;
                    } else {
                      tab = 0;
                    }
                  }),
                  tooltip: 'رجوع',
                  icon: const Icon(AppIcons.chevronStart),
                ),
          actions: [
            IconButton(
              tooltip: 'الإعدادات',
              iconSize: 19,
              onPressed: busy ? null : openSettings,
              icon: const Icon(AppIcons.settings),
              style: _headerActionStyle,
            ),
            if (d != null) const SizedBox(width: 5),
            if (d != null)
              IconButton(
                iconSize: 19,
                tooltip: 'الحساب',
                style: _headerActionStyle,
                onPressed: busy
                    ? null
                    : () => setState(() {
                        selected = null;
                        tab = 3;
                      }),
                icon: const Icon(AppIcons.profile),
              ),
            const SizedBox(width: 8),
          ],
        ),
        body: loading
            ? const Center(child: CircularProgressIndicator())
            : error != null
            ? Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(error!),
                    TextButton(
                      onPressed: reload,
                      child: const Text('إعادة المحاولة'),
                    ),
                    TextButton(
                      onPressed: setAsideUnreadable,
                      child: const Text('الدفتر لا يفتح أبدًا؟'),
                    ),
                  ],
                ),
              )
            : d == null
            ? Center(
                child: SingleChildScrollView(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 440),
                    child: Padding(
                      padding: const EdgeInsets.all(AppSpace.xxl),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            padding: const EdgeInsets.all(18),
                            decoration: BoxDecoration(
                              gradient: LocalPalette.hero,
                              borderRadius: BorderRadius.circular(
                                AppDecorations.radiusHero,
                              ),
                              boxShadow: [
                                BoxShadow(
                                  color: AppColors.primary.withValues(
                                    alpha: .16,
                                  ),
                                  blurRadius: 30,
                                  offset: const Offset(0, 12),
                                ),
                              ],
                            ),
                            child: const Icon(
                              Icons.menu_book_rounded,
                              size: 44,
                              color: LocalPalette.gold,
                            ),
                          ),
                          const SizedBox(height: 24),
                          Text(
                            'دفتر حسابك، جاهز من أول لحظة',
                            style: Theme.of(context).textTheme.titleLarge
                                ?.copyWith(
                                  color: AppColors.primary,
                                  fontWeight: FontWeight.w700,
                                ),
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 12),
                          const Text(
                            'سجّل العملاء والديون والدفعات دون حساب ودون إنترنت.',
                            style: TextStyle(
                              color: LocalPalette.secondaryText,
                              fontSize: AppTypeSize.body,
                              height: 1.6,
                            ),
                            textAlign: TextAlign.center,
                          ),
                          const SizedBox(height: 24),
                          FilledButton(
                            style: FilledButton.styleFrom(
                              backgroundColor: LocalPalette.teal,
                              minimumSize: const Size(double.infinity, 46),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(
                                  AppDecorations.radiusMedium,
                                ),
                              ),
                            ),
                            onPressed: busy ? null : setup,
                            child: const Text('ابدأ دفتر حساب'),
                          ),
                          TextButton(
                            onPressed: busy || !SupabaseConfig.cloudReady
                                ? null
                                : () => Navigator.pushNamed(
                                    context,
                                    AppRoutes.login,
                                  ),
                            child: const Text('لدي حساب'),
                          ),
                          OutlinedButton.icon(
                            onPressed: busy ? null : openSettings,
                            icon: const Icon(Icons.settings_outlined, size: 18),
                            label: const Text('الإعدادات'),
                          ),
                          const SizedBox(height: 16),
                          ExpensesCard(store: expenses),
                          const SizedBox(height: 16),
                          const Text(
                            'عند حذف التطبيق، اختر «الاحتفاظ ببيانات التطبيق» إذا ظهر الخيار. الاحتفاظ يعتمد على نظام الهاتف، وإعادة التثبيت تحتاج نسخة بالتوقيع نفسه. صدّر نسخة احتياطية خارج التطبيق لضمان إمكانية استعادة دفترك إذا حُذفت البيانات أو مفاتيح التشفير.',
                            style: TextStyle(
                              color: LocalPalette.secondaryText,
                              fontSize: AppTypeSize.detail,
                              height: 1.6,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              )
            : customer == null && tab == 3
            ? accountPanel(d)
            : customer == null && (tab == 0 || tab == 2)
            ? ListView.builder(
                // Home and reports each start at the top.
                key: ValueKey('local-tab-$tab'),
                padding: const EdgeInsets.only(bottom: 100),
                itemCount: 1 + (tab == 0 ? homeEntries.length : 0),
                itemBuilder: (context, index) {
                  if (index == 0) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (busy) const LinearProgressIndicator(),
                        LocalAnalytics(
                          document: d,
                          summaryOnly: tab == 0,
                          onOpenCustomer: (id) => setState(() {
                            tab = 1;
                            selected = id;
                          }),
                        ),
                        if (tab == 0) ...[
                          const SizedBox(height: 14),
                          ServiceGrid(
                            columns: 4,
                            items: [
                              ServiceItem(
                                label: 'تسجيل دين',
                                icon: Icons.north_east_rounded,
                                accent: AppColors.debtRed,
                                onTap: frozen || busy ? null : () => entry(),
                              ),
                              ServiceItem(
                                label: 'تسجيل دفعة',
                                icon: Icons.south_west_rounded,
                                accent: AppColors.paymentGreen,
                                onTap: frozen || busy
                                    ? null
                                    : () => entry(initialType: 'payment'),
                              ),
                              ServiceItem(
                                label: 'العملاء',
                                icon: AppIcons.customers,
                                accent: AppColors.primary,
                                onTap: () => setState(() => tab = 1),
                              ),
                              ServiceItem(
                                label: 'التقارير',
                                icon: AppIcons.reports,
                                accent: AppColors.secondary,
                                onTap: () => setState(() => tab = 2),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            child: ExpensesCard(store: expenses),
                          ),
                          const SizedBox(height: 12),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            child: Material(
                              color: AppColors.white,
                              borderRadius: BorderRadius.circular(
                                AppDecorations.radiusMedium,
                              ),
                              child: InkWell(
                                onTap: () => setState(() => tab = 3),
                                borderRadius: BorderRadius.circular(
                                  AppDecorations.radiusMedium,
                                ),
                                child: Container(
                                  padding: const EdgeInsets.all(12),
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(
                                      AppDecorations.radiusMedium,
                                    ),
                                    border: Border.all(
                                      color: AppColors.borderLight,
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      Container(
                                        width: 40,
                                        height: 40,
                                        decoration: BoxDecoration(
                                          color: AppColors.primaryContainer,
                                          borderRadius: BorderRadius.circular(
                                            AppDecorations.radiusControl,
                                          ),
                                        ),
                                        child: const Icon(
                                          AppIcons.pendingUpload,
                                          color: AppColors.primaryDark,
                                          size: 20,
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              frozen
                                                  ? 'متابعة حالة نقل الدفتر'
                                                  : 'انقل دفترك إلى حساب تاجر',
                                              style:
                                                  AppTypography.bodyMedium(
                                                    color:
                                                        AppColors.textPrimary,
                                                  ).copyWith(
                                                    fontWeight: FontWeight.w500,
                                                  ),
                                            ),
                                            const SizedBox(height: 2),
                                            Text(
                                              'نفس العملاء والعمليات، دون البدء من جديد',
                                              style: AppTypography.caption(),
                                            ),
                                          ],
                                        ),
                                      ),
                                      const Icon(
                                        AppIcons.chevronEnd,
                                        size: 18,
                                        color: AppColors.textMuted,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 20),
                          HomeSectionTitle(
                            'جميع العمليات (${homeEntries.length})',
                          ),
                          const SizedBox(height: 8),
                          if (entries.isEmpty)
                            const Padding(
                              padding: EdgeInsets.symmetric(horizontal: 16),
                              child: EmptyState(
                                icon: Icons.receipt_long_outlined,
                                title: 'لا توجد عمليات بعد',
                                subtitle:
                                    'سجّل أول دين أو دفعة من الاختصارات أعلاه.',
                              ),
                            ),
                        ],
                      ],
                    );
                  }
                  final e = homeEntries[index - 1];
                  final owner = customers
                      .where((c) => c['id'] == e['customer_id'])
                      .firstOrNull;
                  final type = e['type'].toString();
                  final color = AppColors.transactionColor(type);
                  final debit = e['direction'] == 'debit';
                  final note = e['description']?.toString().trim() ?? '';
                  return Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: Material(
                      color: AppColors.white,
                      borderRadius: BorderRadius.circular(
                        AppDecorations.radiusMedium,
                      ),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(
                          AppDecorations.radiusMedium,
                        ),
                        onTap: () =>
                            setState(() => selected = e['customer_id']),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(
                              AppDecorations.radiusMedium,
                            ),
                            border: Border.all(color: AppColors.borderLight),
                          ),
                          child: Row(
                            children: [
                              Container(
                                width: 40,
                                height: 40,
                                decoration: BoxDecoration(
                                  color: color.withValues(alpha: .10),
                                  borderRadius: BorderRadius.circular(
                                    AppDecorations.radiusControl,
                                  ),
                                ),
                                child: Icon(
                                  type == 'discount'
                                      ? AppIcons.discount
                                      : debit
                                      ? Icons.north_east_rounded
                                      : Icons.south_west_rounded,
                                  color: color,
                                  size: 20,
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      owner?['name']?.toString() ?? 'عميل',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: AppTypography.bodyMedium(
                                        color: AppColors.textPrimary,
                                      ).copyWith(fontWeight: FontWeight.w500),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      [
                                        LocalLedgerStore.labels[type] ?? type,
                                        if (note.isNotEmpty) note,
                                        LocalLedgerStore.localDate(
                                          e['occurred_at'],
                                        ).replaceAll('-', '/'),
                                      ].join(' • '),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: AppTypography.caption(),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                // The sign stays with the number in right-to-left text.
                                '\u2066${debit ? '+' : '-'}${formatAmountNumber(Money.fromMinorUnits(e['minor'] as int).toDouble(), LocalLedgerStore.entryCurrency(d, e))}\u2069 '
                                '${CurrencyCatalog.forCode(LocalLedgerStore.entryCurrency(d, e)).symbol}',
                                style: AppTypography.bodyMedium(
                                  color: color,
                                ).copyWith(fontWeight: FontWeight.w700),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                },
              )
            : LocalDirectory(
                key: ValueKey(selected ?? 'directory'),
                document: d,
                customerId: selected,
                busy: busy,
                onOpen: (id) => setState(() => selected = id),
                onReverse: reverse,
                onEntry: frozen
                    ? null
                    : (id, type) => entry(customerId: id, initialType: type),
                onAddCustomer: frozen ? null : addCustomer,
                onPdf: () async {
                  if (busy) return;
                  setState(() => busy = true);
                  try {
                    final bytes = await localLedgerPdf(
                      d,
                      JsonMap.from(customer!),
                    );
                    if (!context.mounted) return;
                    await Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => LocalPdfPreview(
                          bytes: bytes,
                          filename: 'statement-${customer['id']}',
                        ),
                      ),
                    );
                  } catch (error, stack) {
                    debugPrint('PDF generation failed: $error\n$stack');
                    if (context.mounted) {
                      TopNotice.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('تعذر إنشاء تقرير PDF. حاول مجددًا.'),
                        ),
                      );
                    }
                  } finally {
                    if (mounted) setState(() => busy = false);
                  }
                },
              ),
        floatingActionButton: d == null || frozen || customer == null
            ? null
            : FloatingActionButton.extended(
                onPressed: busy
                    ? null
                    : customer == null && tab == 1
                    ? addCustomer
                    : () => entry(customerId: selected),
                icon: const Icon(Icons.add),
                label: Text(
                  customer == null && tab == 1 ? 'إضافة عميل' : 'دين / دفعة',
                ),
              ),
      ),
    );
  }
}

class LocalAccountScreen extends ConsumerStatefulWidget {
  const LocalAccountScreen({super.key, required this.businessName});
  final String businessName;
  @override
  ConsumerState<LocalAccountScreen> createState() => _LocalAccountScreenState();
}

class _LocalAccountScreenState extends ConsumerState<LocalAccountScreen> {
  final phone = TextEditingController();
  final password = TextEditingController();
  final code = TextEditingController();
  // Someone whose account is already on this phone signs in again.
  late bool signup = ref.read(authControllerProvider).userId == null;
  bool busy = false;
  bool otp = false;
  bool obscure = true;
  String? error;
  @override
  void dispose() {
    phone.dispose();
    password.dispose();
    code.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final controller = ref.read(authControllerProvider.notifier);
      final raw = LocalLedgerStore.normalizeDigits(phone.text.trim());
      final normalized = raw.startsWith('+')
          ? raw
          : raw.startsWith('967')
          ? '+$raw'
          : '+967$raw';
      if (!otp && !RegExp(r'^\+[1-9][0-9]{7,14}$').hasMatch(normalized)) {
        throw const FormatException('أدخل رقم الهاتف مع مفتاح الدولة');
      }
      if (!otp &&
          signup &&
          AuthValidators.passwordError(password.text) != null) {
        throw FormatException(AuthValidators.passwordError(password.text)!);
      }
      if (!otp && !signup && password.text.isEmpty) {
        throw const FormatException('أدخل كلمة المرور');
      }
      final ok = otp
          ? await controller.verifySignupOtp(code.text)
          : signup
          ? await controller.registerStart(
              name: widget.businessName,
              phone: normalized,
              password: password.text,
              userType: 'merchant',
            )
          : await controller.loginWithPassword(
              phone: normalized,
              password: password.text,
            );
      if (!mounted) return;
      final state = ref.read(authControllerProvider);
      if (ok && state.status == AuthStatus.authenticated) {
        Navigator.pop(context);
        return;
      }
      if (ok && state.status == AuthStatus.otpSent) {
        setState(() => otp = true);
      } else {
        setState(
          () => error = state.errorMessage ?? 'تعذر إكمال الطلب؛ حاول مجددًا.',
        );
      }
    } catch (e) {
      if (mounted) {
        setState(
          () => error = e is FormatException
              ? e.message
              : 'تعذر الاتصال؛ يمكنك الرجوع إلى دفتر حساب.',
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: LocalPalette.canvas,
    appBar: AppBar(
      backgroundColor: LocalPalette.canvas,
      title: Text(
        otp
            ? 'تأكيد الرقم'
            : signup
            ? 'احفظ دفتر حسابك'
            : 'الدخول إلى حسابك',
      ),
    ),
    body: SingleChildScrollView(
      padding: const EdgeInsets.all(AppSpace.xxl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.all(AppSpace.xxl),
            decoration: BoxDecoration(
              gradient: LocalPalette.hero,
              borderRadius: BorderRadius.circular(AppDecorations.radiusLarge),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(
                  Icons.cloud_done_outlined,
                  color: LocalPalette.gold,
                  size: 40,
                ),
                const SizedBox(height: 16),
                Text(
                  otp
                      ? 'خطوة واحدة لتأكيد هويتك'
                      : 'دفترك معك في الخطوة التالية',
                  style: const TextStyle(
                    color: AppColors.white,
                    fontSize: AppTypeSize.pageTitle,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  'دفترك «${widget.businessName}» جاهز. لا تحتاج إلى إدخال بياناته من جديد.',
                  style: const TextStyle(color: AppColors.white),
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),
          const Text(
            'تأكيد الحساب ← مراجعة البيانات ← نقل الدفتر',
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 24),
          if (otp)
            TextField(
              controller: code,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'رمز التحقق'),
            )
          else ...[
            TextField(
              controller: phone,
              keyboardType: TextInputType.phone,
              textDirection: TextDirection.ltr,
              decoration: const InputDecoration(
                labelText: 'رقم الهاتف',
                hintText: '+967…',
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: password,
              obscureText: obscure,
              decoration: InputDecoration(
                labelText: 'كلمة المرور',
                helperText: signup ? '8 خانات على الأقل' : null,
                suffixIcon: IconButton(
                  onPressed: () => setState(() => obscure = !obscure),
                  icon: Icon(obscure ? Icons.visibility : Icons.visibility_off),
                ),
              ),
            ),
          ],
          if (error != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Text(
                error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          const SizedBox(height: 24),
          FilledButton(
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(46),
              backgroundColor: LocalPalette.teal,
            ),
            onPressed: busy ? null : submit,
            child: Text(
              busy
                  ? 'جارٍ الإكمال…'
                  : otp
                  ? 'تأكيد'
                  : signup
                  ? 'إنشاء الحساب'
                  : 'دخول',
            ),
          ),
          if (!otp)
            TextButton(
              onPressed: busy
                  ? null
                  : () => setState(() {
                      signup = !signup;
                      error = null;
                    }),
              child: Text(signup ? 'لدي حساب بالفعل' : 'إنشاء حساب جديد'),
            ),
          const Text('يمكنك الرجوع في أي وقت. يظل الدفتر محفوظًا على جهازك.'),
        ],
      ),
    ),
  );
}

/// Tells the user plainly whether the work on this phone is covered by a
/// backup, and turns into a warning when it has not been for a week.
class BackupStatusCard extends StatelessWidget {
  final LocalBackupStatus status;
  final VoidCallback? onBackup;
  final DateTime? now;

  const BackupStatusCard({
    super.key,
    required this.status,
    required this.onBackup,
    this.now,
  });

  static String age(Duration elapsed) =>
      elapsed.inHours < 1 ? 'قبل قليل' : arabicSince(elapsed);

  @override
  Widget build(BuildContext context) {
    final current = now ?? DateTime.now();
    final last = status.lastBackupAt;
    final urgent = status.needsReminder(current);
    final covered = !status.hasUnbackedChanges;
    final color = covered
        ? AppColors.success
        : urgent
        ? AppColors.error
        : AppColors.warning;
    final title = covered
        ? 'كل عملياتك في نسخة احتياطية'
        : last == null
        ? 'لا توجد نسخة احتياطية بعد'
        : 'توجد عمليات جديدة بلا نسخة احتياطية';
    final detail = last == null
        ? 'بيانات الدفتر محفوظة على هذا الهاتف فقط، وتضيع إن تعطل أو ضاع.'
        : 'آخر نسخة: ${age(current.difference(last))}'
              '${covered ? '' : ' — ما سُجّل بعدها غير محمي.'}';
    return Container(
      key: const Key('backup-status-card'),
      padding: const EdgeInsets.all(AppSpace.md),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          Icon(
            covered ? Icons.verified_user_outlined : Icons.backup_outlined,
            color: color,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(fontWeight: FontWeight.bold, color: color),
                ),
                const SizedBox(height: 2),
                Text(
                  detail,
                  style: const TextStyle(
                    fontSize: AppTypeSize.caption,
                    height: 1.5,
                  ),
                ),
              ],
            ),
          ),
          if (!covered)
            TextButton(onPressed: onBackup, child: const Text('انسخ الآن')),
        ],
      ),
    );
  }
}

const _notABackup =
    'الملف ليس نسخة احتياطية صالحة من مُثبَت، أو أنه تالف. اختر ملف النسخة الأصلي.';

const _offlineText =
    'هذه الخطوة تحتاج إلى إنترنت. دفترك محفوظ على جهازك ويعمل كالمعتاد؛ '
    'أعد المحاولة عند عودة الاتصال.';

bool _isArabic(String text) => RegExp(r'[\u0600-\u06FF]').hasMatch(text);
