import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import 'package:muthbat/app/theme/app_colors.dart';
import 'package:muthbat/app/theme/app_decorations.dart';
import 'package:muthbat/app/theme/app_typography.dart';
import 'package:muthbat/core/config/supabase_config.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/core/finance/amount_input_formatter.dart';
import 'package:muthbat/core/finance/currency_info.dart';
import 'package:muthbat/core/services/cloud_error_text.dart';
import 'package:muthbat/features/subscription/data/subscription_repository.dart';
import 'package:muthbat/features/subscription/presentation/plan_gate.dart';
import 'package:muthbat/features/auth/presentation/controllers/auth_controller.dart';
import 'package:muthbat/features/merchant/data/advanced_accounting_helpers.dart';
import 'package:muthbat/features/merchant/presentation/controllers/merchant_controller.dart';
import 'package:muthbat/shared/widgets/empty_state.dart';
import 'package:muthbat/shared/widgets/top_notice.dart';

/// شاشة المحاسبة المتقدمة: ميزان المراجعة، القيود اليومية، القيد اليدوي، وقفل الفترات.
class AdvancedAccountingScreen extends ConsumerStatefulWidget {
  const AdvancedAccountingScreen({super.key});

  @override
  ConsumerState<AdvancedAccountingScreen> createState() =>
      _AdvancedAccountingScreenState();
}

class _AdvancedAccountingScreenState
    extends ConsumerState<AdvancedAccountingScreen> {
  static const _timeout = Duration(seconds: 20);
  static const _journalsPageSize = 40;
  static const _uuid = Uuid();

  static const _journalsSelectFull =
      'id, entry_number, source_type, source_reference, entry_date, '
      'description, status, posted_at, currency_code, '
      'reversal_of_journal_entry_id, '
      'journal_entry_lines(line_number, account_id, description, debit_amount, credit_amount)';

  static const _journalsSelectLegacy =
      'id, entry_number, source_type, source_reference, entry_date, '
      'description, status, posted_at, currency_code, '
      'journal_entry_lines(line_number, account_id, description, debit_amount, credit_amount)';

  bool _loading = true;
  bool _loadingMoreJournals = false;
  bool _hasMoreJournals = false;
  bool _supportsReversalColumn = true;
  String? _error;
  String? _serverBusinessId;

  List<Map<String, dynamic>> _trialBalance = const [];
  List<Map<String, dynamic>> _reconciliation = const [];
  List<Map<String, dynamic>> _journals = const [];
  List<Map<String, dynamic>> _accounts = const [];
  List<Map<String, dynamic>> _periods = const [];
  String? _selectedCurrency;

  // Journals filters
  final _journalSearchCtrl = TextEditingController();
  String _journalSourceFilter = 'all'; // all | auto | manual
  String? _journalCurrencyFilter;

  // Manual journal state
  final _descCtrl = TextEditingController();
  final _refCtrl = TextEditingController();
  DateTime _manualDate = DateTime.now();

  /// Currency of the manual journal; null means the store's base currency.
  String? _manualCurrency;
  String _manualRequestId = _uuid.v4();
  final List<_ManualLineDraft> _lines = [
    _ManualLineDraft(isDebit: true),
    _ManualLineDraft(isDebit: false),
  ];
  bool _postingManual = false;
  bool _reversingJournal = false;
  bool _closingPeriod = false;
  bool _planLocked = false;
  PlanAccess _planAccess = PlanAccess.open;

  bool _canWriteRole(WidgetRef ref, {bool watch = false}) {
    final role = watch
        ? ref.watch(authControllerProvider).businessRole
        : ref.read(authControllerProvider).businessRole;
    final isOwner = watch
        ? ref.watch(merchantControllerProvider).isBusinessOwner
        : ref.read(merchantControllerProvider).isBusinessOwner;
    final effectiveRole = role ?? (isOwner ? 'owner' : null);
    return effectiveRole == 'owner' ||
        effectiveRole == 'admin' ||
        effectiveRole == 'accountant';
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _journalSearchCtrl.dispose();
    _descCtrl.dispose();
    _refCtrl.dispose();
    for (final line in _lines) {
      line.dispose();
    }
    super.dispose();
  }

  Future<List<Map<String, dynamic>>> _fetchJournalsPage({
    required SupabaseClient client,
    required String serverBizId,
    required int offset,
  }) async {
    Future<List<Map<String, dynamic>>> run(String selectCols) async {
      final rows = await client
          .from('journal_entries')
          .select(selectCols)
          .eq('business_id', serverBizId)
          .order('entry_number', ascending: false)
          .range(offset, offset + _journalsPageSize - 1)
          .timeout(_timeout);
      return List<Map<String, dynamic>>.from(rows as List);
    }

    if (!_supportsReversalColumn) {
      return run(_journalsSelectLegacy);
    }
    try {
      return await run(_journalsSelectFull);
    } on PostgrestException catch (e) {
      if (e.message.contains('reversal_of_journal_entry_id')) {
        _supportsReversalColumn = false;
        return run(_journalsSelectLegacy);
      }
      rethrow;
    }
  }

  Future<void> _load() async {
    if (!SupabaseConfig.cloudReady ||
        Supabase.instance.client.auth.currentUser == null) {
      setState(() {
        _loading = false;
        _error = 'التقارير المحاسبية المتقدمة متاحة عند الاتصال بالسحابة.';
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final bizId = ref.read(merchantControllerProvider).businessId;
      if (bizId.isEmpty) {
        setState(() {
          _loading = false;
          _error = 'لا يوجد متجر محدد حاليًا.';
        });
        return;
      }
      final serverBizId = AppDatabase.instance.accountId != null
          ? (await AppDatabase.instance.getServerId(bizId) ?? bizId)
          : bizId;
      final client = Supabase.instance.client;
      final results = await Future.wait<dynamic>([
        client
            .from('account_trial_balance')
            .select()
            .eq('business_id', serverBizId)
            .order('account_code')
            .timeout(_timeout),
        client
            .from('accounting_reconciliation')
            .select()
            .eq('business_id', serverBizId)
            .timeout(_timeout),
        _fetchJournalsPage(
          client: client,
          serverBizId: serverBizId,
          offset: 0,
        ),
        client
            .from('chart_of_accounts')
            .select()
            .eq('business_id', serverBizId)
            .order('account_code')
            .timeout(_timeout),
        client
            .from('accounting_periods')
            .select()
            .eq('business_id', serverBizId)
            .order('period_end', ascending: false)
            .timeout(_timeout),
      ]);
      // The store owner's plan decides, whoever is signed in.
      final access = await PlanGate.load(bizId);
      final planLocked = !access.allows(PlanFeature.advancedAccounting.key);
      if (!mounted) return;
      final trial = List<Map<String, dynamic>>.from(results[0] as List);
      final journals = List<Map<String, dynamic>>.from(results[2] as List);
      final currencies = {
        for (final r in trial)
          if (r['currency_code'] != null) r['currency_code'].toString(),
      }.toList()..sort();
      setState(() {
        _serverBusinessId = serverBizId;
        _planLocked = planLocked;
        _planAccess = access;
        _trialBalance = trial;
        _reconciliation = List<Map<String, dynamic>>.from(results[1] as List);
        _journals = journals;
        _hasMoreJournals = journals.length >= _journalsPageSize;
        _accounts = List<Map<String, dynamic>>.from(results[3] as List);
        _periods = List<Map<String, dynamic>>.from(results[4] as List);
        if (_selectedCurrency == null ||
            !currencies.contains(_selectedCurrency)) {
          _selectedCurrency = currencies.firstOrNull;
        }
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = cloudErrorText(e);
      });
    }
  }

  Future<void> _loadMoreJournals() async {
    final bizId = _serverBusinessId;
    if (bizId == null || _loadingMoreJournals || !_hasMoreJournals) return;
    setState(() => _loadingMoreJournals = true);
    try {
      final page = await _fetchJournalsPage(
        client: Supabase.instance.client,
        serverBizId: bizId,
        offset: _journals.length,
      );
      if (!mounted) return;
      setState(() {
        _journals = [..._journals, ...page];
        _hasMoreJournals = page.length >= _journalsPageSize;
      });
    } catch (e) {
      if (!mounted) return;
      TopNotice.of(context).showSnackBar(
        SnackBar(
          content: Text(cloudErrorText(e)),
          backgroundColor: AppColors.error,
        ),
      );
    } finally {
      if (mounted) setState(() => _loadingMoreJournals = false);
    }
  }

  String _activeManualCurrency() {
    final merchant = ref.read(merchantControllerProvider);
    final supported = merchant.supportedCurrencies;
    if (_manualCurrency != null && supported.contains(_manualCurrency)) {
      return _manualCurrency!;
    }
    return merchant.currencyCode;
  }

  Future<void> _submitManualJournal() async {
    final bizId = _serverBusinessId;
    if (bizId == null || _postingManual || !_canWriteRole(ref)) return;
    final desc = _descCtrl.text.trim();
    if (desc.length < 2 || desc.length > 500) {
      TopNotice.of(context).showSnackBar(
        const SnackBar(
          content: Text('أدخل وصفًا للقيد (من 2 إلى 500 حرف).'),
          backgroundColor: AppColors.error,
        ),
      );
      return;
    }

    if (isDateInClosedPeriod(_manualDate, _periods)) {
      TopNotice.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'تاريخ القيد يقع داخل فترة محاسبية مقفلة. اختر تاريخًا في فترة مفتوحة.',
          ),
          backgroundColor: AppColors.error,
        ),
      );
      return;
    }

    final currencyCode = _activeManualCurrency();
    final validation = validateManualJournalLines(
      lines: [
        for (final l in _lines)
          ManualJournalLineInput(
            accountId: l.accountId,
            isDebit: l.isDebit,
            amountText: l.amountCtrl.text,
            note: l.noteCtrl.text,
          ),
      ],
      currencyCode: currencyCode,
    );
    if (!validation.isValid) {
      TopNotice.of(context).showSnackBar(
        SnackBar(
          content: Text(validation.errorMessage!),
          backgroundColor: AppColors.error,
        ),
      );
      return;
    }

    setState(() => _postingManual = true);
    try {
      final dateStr = DateFormat('yyyy-MM-dd').format(_manualDate);
      final refText = _refCtrl.text.trim();
      await Supabase.instance.client
          .rpc(
            'post_manual_journal',
            params: {
              'p_business_id': bizId,
              'p_entry_date': dateStr,
              'p_description': desc,
              'p_lines': validation.payloadLines,
              'p_source_reference': refText.isEmpty ? null : refText,
              'p_client_request_id': _manualRequestId,
              if (_manualCurrency != null) 'p_currency_code': _manualCurrency,
            },
          )
          .timeout(_timeout);
      if (!mounted) return;
      _descCtrl.clear();
      _refCtrl.clear();
      for (final l in _lines) {
        l.amountCtrl.clear();
        l.noteCtrl.clear();
      }
      _manualRequestId = _uuid.v4();
      await _load();
      if (!mounted) return;
      TopNotice.of(context).showSnackBar(
        const SnackBar(
          content: Text('تم ترحيل القيد اليدوي بنجاح'),
          backgroundColor: AppColors.success,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      TopNotice.of(context).showSnackBar(
        SnackBar(
          content: Text(
            cloudErrorText(
              e,
              known: const {
                'advanced_accounting':
                    'ترحيل القيود اليدوية يتطلب باقة تدعم المحاسبة المتقدمة. يمكنك الترقية من «خطتي».',
                'closed': 'لا يمكن الترحيل في فترة محاسبية مقفلة.',
                'Currency not allowed': 'هذه العملة غير مفعّلة في المتجر.',
                'precision':
                    'عدد الخانات العشرية في أحد المبالغ لا يطابق دقة العملة المختارة.',
                'decimal places':
                    'عدد الخانات العشرية في أحد المبالغ لا يطابق دقة العملة المختارة.',
                'p_currency_code':
                    'الخادم لا يدعم اختيار عملة القيد بعد. سجّله بالعملة الأساسية.',
                'not allowed': 'أحد الحسابات المختارة لا يسمح بالترحيل اليدوي.',
                'balance': 'القيد المحاسبي غير متوازن.',
              },
            ),
          ),
          backgroundColor: AppColors.error,
        ),
      );
    } finally {
      if (mounted) setState(() => _postingManual = false);
    }
  }

  Future<void> _reverseManualJournal(Map<String, dynamic> journal) async {
    if (_reversingJournal || !_canWriteRole(ref)) return;
    final journalId = journal['id']?.toString();
    if (journalId == null || journalId.isEmpty) return;

    final reasonCtrl = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: Text('عكس القيد #${journal['entry_number']}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'سيتم إنشاء قيد عكسي يقلب أطراف المدين والدائن بنفس المبالغ والعملة دون حذف القيد الأصلي.',
            ),
            const SizedBox(height: 12),
            TextField(
              controller: reasonCtrl,
              maxLength: 200,
              decoration: const InputDecoration(
                labelText: 'سبب العكس (اختياري)',
                counterText: '',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, false),
            child: const Text('تراجع'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogCtx, true),
            child: const Text('تأكيد العكس'),
          ),
        ],
      ),
    );
    final reason = reasonCtrl.text.trim();
    reasonCtrl.dispose();
    if (confirmed != true || !mounted) return;

    setState(() => _reversingJournal = true);
    try {
      await Supabase.instance.client
          .rpc(
            'reverse_manual_journal',
            params: {
              'p_journal_entry_id': journalId,
              'p_reason': reason.isEmpty ? null : reason,
              'p_client_request_id': _uuid.v4(),
            },
          )
          .timeout(_timeout);
      await _load();
      if (!mounted) return;
      TopNotice.of(context).showSnackBar(
        const SnackBar(
          content: Text('تم إنشاء القيد العكسي بنجاح'),
          backgroundColor: AppColors.success,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      TopNotice.of(context).showSnackBar(
        SnackBar(
          content: Text(
            cloudErrorText(
              e,
              known: const {
                'advanced_accounting':
                    'هذه العملية تتطلب باقة تدعم المحاسبة المتقدمة.',
                'already been reversed': 'تم عكس هذا القيد مسبقًا.',
                'cannot be reversed': 'لا يمكن عكس قيد عكسي.',
                'Only manual': 'يمكن عكس القيود اليدوية فقط من هنا.',
                'closed': 'لا يمكن إنشاء قيد عكسي بتاريخ داخل فترة مقفلة.',
                'reverse_manual_journal':
                    'ميزة عكس القيود اليدوية غير مفعّلة على الخادم بعد.',
              },
            ),
          ),
          backgroundColor: AppColors.error,
        ),
      );
    } finally {
      if (mounted) setState(() => _reversingJournal = false);
    }
  }

  Future<void> _showAddAccountSheet() async {
    final bizId = _serverBusinessId;
    if (bizId == null || !_canWriteRole(ref)) return;

    final existingCodes = {
      for (final a in _accounts) a['account_code']?.toString() ?? '',
    };
    final availablePresets = ChartAccountPreset.defaults
        .where((p) => !existingCodes.contains(p.code))
        .toList();

    final codeCtrl = TextEditingController();
    final nameCtrl = TextEditingController();
    var selectedClass = 'expense';
    var saving = false;

    final created = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetCtx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          Future<void> submit() async {
            final code = codeCtrl.text.trim();
            final name = nameCtrl.text.trim();
            if (!RegExp(r'^[0-9]{4,12}$').hasMatch(code)) {
              TopNotice.of(context).showSnackBar(
                const SnackBar(
                  content: Text('رمز الحساب يجب أن يكون من 4 إلى 12 رقمًا.'),
                  backgroundColor: AppColors.error,
                ),
              );
              return;
            }
            if (name.length < 2 || name.length > 160) {
              TopNotice.of(context).showSnackBar(
                const SnackBar(
                  content: Text('اسم الحساب يجب أن يكون من حرفين إلى 160 حرفًا.'),
                  backgroundColor: AppColors.error,
                ),
              );
              return;
            }
            setSheetState(() => saving = true);
            try {
              await Supabase.instance.client
                  .rpc(
                    'create_chart_account',
                    params: {
                      'p_business_id': bizId,
                      'p_account_code': code,
                      'p_account_name': name,
                      'p_account_class': selectedClass,
                    },
                  )
                  .timeout(_timeout);
              if (ctx.mounted) Navigator.pop(ctx, true);
            } catch (e) {
              setSheetState(() => saving = false);
              if (!mounted) return;
              TopNotice.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    cloudErrorText(
                      e,
                      known: const {
                        'advanced_accounting':
                            'إضافة حسابات مخصصة تتطلب باقة تدعم المحاسبة المتقدمة.',
                        'duplicate key': 'رمز الحساب مستخدم مسبقًا في هذا المتجر.',
                        'unique': 'رمز الحساب مستخدم مسبقًا في هذا المتجر.',
                        'create_chart_account':
                            'إضافة حسابات الدليل غير مفعّلة على الخادم بعد.',
                      },
                    ),
                  ),
                  backgroundColor: AppColors.error,
                ),
              );
            }
          }

          return Padding(
            padding: EdgeInsets.fromLTRB(
              16,
              16,
              16,
              MediaQuery.of(ctx).viewInsets.bottom + 20,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'إضافة حساب جديد لدليل الحسابات',
                    style: AppTypography.titleMedium(
                      color: AppColors.textPrimary,
                    ),
                  ),
                  if (availablePresets.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Text(
                      'حسابات شائعة جاهزة:',
                      style: AppTypography.caption(
                        color: AppColors.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        for (final preset in availablePresets)
                          ActionChip(
                            label: Text('${preset.code} • ${preset.name}'),
                            onPressed: saving
                                ? null
                                : () => setSheetState(() {
                                    codeCtrl.text = preset.code;
                                    nameCtrl.text = preset.name;
                                    selectedClass = preset.accountClass;
                                  }),
                          ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 12),
                  TextField(
                    controller: codeCtrl,
                    keyboardType: TextInputType.number,
                    textDirection: TextDirection.ltr,
                    maxLength: 12,
                    decoration: const InputDecoration(
                      labelText: 'رمز الحساب (مثال: 1010 أو 5200)',
                      counterText: '',
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: nameCtrl,
                    maxLength: 160,
                    decoration: const InputDecoration(
                      labelText: 'اسم الحساب',
                      counterText: '',
                    ),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    initialValue: selectedClass,
                    decoration: const InputDecoration(labelText: 'تصنيف الحساب'),
                    items: const [
                      DropdownMenuItem(value: 'asset', child: Text('أصل (مدين)')),
                      DropdownMenuItem(
                        value: 'liability',
                        child: Text('التزام (دائن)'),
                      ),
                      DropdownMenuItem(
                        value: 'equity',
                        child: Text('حقوق ملكية (دائن)'),
                      ),
                      DropdownMenuItem(
                        value: 'revenue',
                        child: Text('إيراد (دائن)'),
                      ),
                      DropdownMenuItem(
                        value: 'expense',
                        child: Text('مصروف (مدين)'),
                      ),
                    ],
                    onChanged: saving
                        ? null
                        : (v) {
                            if (v != null) {
                              setSheetState(() => selectedClass = v);
                            }
                          },
                  ),
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    onPressed: saving ? null : submit,
                    icon: saving
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: AppColors.white,
                            ),
                          )
                        : const Icon(Icons.add_rounded),
                    label: const Text('حفظ الحساب'),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );

    codeCtrl.dispose();
    nameCtrl.dispose();
    if (created == true && mounted) {
      await _load();
      if (!mounted) return;
      TopNotice.of(context).showSnackBar(
        const SnackBar(
          content: Text('تمت إضافة الحساب إلى دليل الحسابات'),
          backgroundColor: AppColors.success,
        ),
      );
    }
  }

  Future<void> _closePeriod() async {
    final bizId = _serverBusinessId;
    if (bizId == null || _closingPeriod || !_canWriteRole(ref)) return;

    final hasDiscrepancy = _reconciliation.any(
      (r) => !ReconciliationStatus.fromMap(r).isReconciled,
    );
    if (hasDiscrepancy) {
      TopNotice.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'لا يمكن قفل الفترة بينما توجد فروقات مطابقة في ميزان المراجعة. راجع المطابقة أولًا.',
          ),
          backgroundColor: AppColors.error,
        ),
      );
      return;
    }

    // Entries waiting on this device would be refused for good once their
    // dates fall inside a closed period.
    var pending = 0;
    try {
      pending = await AppDatabase.instance.getPendingMutationsCount();
    } catch (_) {}
    if (!mounted) return;
    if (pending > 0) {
      TopNotice.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'لديك $pending عملية لم تُرفع بعد. زامن أولًا ثم أقفل الفترة، حتى لا تُرفض عمليات بتاريخ داخلها.',
          ),
        ),
      );
      return;
    }

    // Only finished days can be closed; a closed period never reopens, so a
    // range reaching today would block every new debt and payment.
    final today = DateUtils.dateOnly(DateTime.now());
    final yesterday = today.subtract(const Duration(days: 1));
    final lastMonthEnd = DateTime(today.year, today.month, 0);
    final range = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2020),
      lastDate: yesterday,
      initialDateRange: DateTimeRange(
        start: DateTime(lastMonthEnd.year, lastMonthEnd.month, 1),
        end: lastMonthEnd,
      ),
      helpText: 'اختر فترة منتهية لقفلها',
    );
    if (range == null || !mounted) return;
    final fmt = DateFormat('yyyy-MM-dd');
    final startStr = fmt.format(range.start);
    final endStr = fmt.format(range.end);
    final confirm = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('قفل فترة محاسبية'),
        content: Text(
          'سيتم قفل الفترة من $startStr إلى $endStr.\n'
          'لن يُسمح بعد ذلك بإضافة أو تعديل أو ترحيل أي قيد بتاريخ داخل هذه الفترة، '
          'ولا يمكن إعادة فتحها. تأكد أن كل عملياتها مسجلة ومطابقة.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, false),
            child: const Text('تراجع'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogCtx, true),
            child: const Text('تأكيد القفل'),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return;
    setState(() => _closingPeriod = true);
    try {
      await Supabase.instance.client
          .rpc(
            'close_accounting_period',
            params: {
              'p_business_id': bizId,
              'p_period_start': startStr,
              'p_period_end': endStr,
            },
          )
          .timeout(_timeout);
      await _load();
      if (!mounted) return;
      TopNotice.of(context).showSnackBar(
        const SnackBar(
          content: Text('تم قفل الفترة المحاسبية بنجاح'),
          backgroundColor: AppColors.success,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      TopNotice.of(context).showSnackBar(
        SnackBar(
          content: Text(
            cloudErrorText(
              e,
              known: const {
                'advanced_accounting':
                    'قفل الفترات المحاسبية يتطلب باقة تدعم المحاسبة المتقدمة. يمكنك الترقية من «خطتي».',
                'discrepancies':
                    'لا يمكن قفل الفترة لوجود فروقات في المطابقة المحاسبية.',
                'overlaps': 'تتداخل هذه الفترة مع فترة مقفلة سابقًا.',
                'not ended': 'لا يمكن قفل فترة تشمل اليوم أو أيامًا قادمة.',
                'Period end': 'تاريخ النهاية يجب أن يكون بعد تاريخ البداية.',
              },
            ),
          ),
          backgroundColor: AppColors.error,
        ),
      );
    } finally {
      if (mounted) setState(() => _closingPeriod = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final canWrite = _canWriteRole(ref, watch: true) && !_planLocked;
    return DefaultTabController(
      length: 4,
      child: Scaffold(
        backgroundColor: AppColors.backgroundLight,
        appBar: AppBar(
          backgroundColor: AppColors.backgroundLight,
          title: const Text('المحاسبة المتقدمة'),
          actions: [
            if (canWrite && !_loading && _error == null)
              IconButton(
                tooltip: 'إضافة حساب للدليل',
                onPressed: _showAddAccountSheet,
                icon: const Icon(Icons.add_chart_rounded),
              ),
            IconButton(
              tooltip: 'تحديث',
              onPressed: _loading ? null : _load,
              icon: const Icon(Icons.refresh_rounded),
            ),
          ],
          bottom: const TabBar(
            isScrollable: true,
            tabs: [
              Tab(text: 'ميزان المراجعة'),
              Tab(text: 'القيود اليومية'),
              Tab(text: 'قيد يدوي'),
              Tab(text: 'قفل الفترات'),
            ],
          ),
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
            : Column(
                children: [
                  if (_planLocked)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                      child: PlanLockedBanner(
                        feature: PlanFeature.advancedAccounting,
                        access: _planAccess,
                        canUpgrade:
                            ref.read(authControllerProvider).businessRole ==
                            'owner',
                        message:
                            'تقاريرك متاحة للاطلاع. لترحيل القيود اليدوية أو عكسها أو إضافة حسابات أو إقفال الفترات تلزم ترقية الخطة.',
                      ),
                    ),
                  Expanded(
                    child: TabBarView(
                      children: [
                        _buildTrialBalanceTab(canWrite: canWrite),
                        _buildJournalsTab(canWrite: canWrite),
                        _buildManualJournalTab(canWrite: canWrite),
                        _buildPeriodsTab(canWrite: canWrite),
                      ],
                    ),
                  ),
                ],
              ),
      ),
    );
  }

  Widget _buildTrialBalanceTab({required bool canWrite}) {
    final currencies = {
      for (final r in _trialBalance)
        if (r['currency_code'] != null) r['currency_code'].toString(),
    }.toList()..sort();
    final activeCurr = _selectedCurrency ?? currencies.firstOrNull ?? 'YER';
    final rawRows = currencies.isEmpty
        ? _trialBalance
        : _trialBalance
              .where((r) => r['currency_code']?.toString() == activeCurr)
              .toList();
    final summary = TrialBalanceSummary.fromMaps(rawRows);
    final recMap = _reconciliation
        .where((r) => r['currency_code']?.toString() == activeCurr)
        .firstOrNull;
    final rec = recMap != null ? ReconciliationStatus.fromMap(recMap) : null;
    final reconciled = rec == null || rec.isReconciled;

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (currencies.length > 1)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Wrap(
                spacing: 8,
                children: [
                  for (final c in currencies)
                    ChoiceChip(
                      label: Text('${CurrencyCatalog.nameOf(c)} ($c)'),
                      selected: c == activeCurr,
                      onSelected: (_) => setState(() => _selectedCurrency = c),
                    ),
                ],
              ),
            ),
          if (rec != null)
            Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: reconciled
                    ? AppColors.successSurfaceSoft
                    : AppColors.warningLight,
                borderRadius: AppDecorations.roundedMedium,
                border: Border.all(
                  color: reconciled
                      ? AppColors.successBorder
                      : AppColors.warning,
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    reconciled
                        ? Icons.verified_rounded
                        : Icons.warning_amber_rounded,
                    color: reconciled ? AppColors.success : AppColors.warning,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      rec.message(),
                      style: AppTypography.bodySmall(
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          if (summary.rows.isNotEmpty)
            Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: summary.isBalanced
                    ? AppColors.primaryContainer
                    : AppColors.warningLight,
                borderRadius: AppDecorations.roundedMedium,
                border: Border.all(
                  color: summary.isBalanced
                      ? AppColors.primary
                      : AppColors.warning,
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        summary.isBalanced
                            ? Icons.balance_rounded
                            : Icons.error_outline_rounded,
                        size: 18,
                        color: summary.isBalanced
                            ? AppColors.primaryDark
                            : AppColors.warningStrong,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          summary.isBalanced
                              ? 'ميزان المراجعة متوازن ($activeCurr)'
                              : 'خلل في توازن الميزان بفارق ${formatMoneyAmount(summary.difference.toDouble(), activeCurr)}',
                          style: AppTypography.titleSmall(
                            color: AppColors.textPrimary,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: _summaryMetric(
                          label: 'إجمالي الحركات المدينة',
                          value: formatMoneyAmount(
                            summary.totalDebits.toDouble(),
                            activeCurr,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _summaryMetric(
                          label: 'إجمالي الحركات الدائنة',
                          value: formatMoneyAmount(
                            summary.totalCredits.toDouble(),
                            activeCurr,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: _summaryMetric(
                          label: 'إجمالي الأرصدة المدينة',
                          value: formatMoneyAmount(
                            summary.totalDebitBalances.toDouble(),
                            activeCurr,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _summaryMetric(
                          label: 'إجمالي الأرصدة الدائنة',
                          value: formatMoneyAmount(
                            summary.totalCreditBalances.toDouble(),
                            activeCurr,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          if (summary.rows.isEmpty)
            const EmptyState(
              icon: Icons.account_balance_outlined,
              title: 'لا توجد حسابات في ميزان المراجعة بعد.',
            )
          else
            for (final r in summary.rows)
              Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: AppColors.white,
                  borderRadius: AppDecorations.roundedMedium,
                  border: Border.all(
                    color: r.isAbnormal
                        ? AppColors.warning
                        : AppColors.borderLight,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.primaryContainer,
                            borderRadius: BorderRadius.circular(
                              AppDecorations.radiusSmall,
                            ),
                          ),
                          child: Text(
                            r.accountCode,
                            style: AppTypography.caption(
                              color: AppColors.primary,
                            ).copyWith(fontWeight: FontWeight.w600),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: AppColors.surfaceContainerSoft,
                            borderRadius: BorderRadius.circular(
                              AppDecorations.radiusSmall,
                            ),
                          ),
                          child: Text(
                            accountClassLabel(r.accountClass),
                            style: AppTypography.caption(
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            localizedAccountingAccountName(
                              r.accountCode,
                              r.accountName,
                            ),
                            style: AppTypography.titleSmall(
                              color: AppColors.textPrimary,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'مدين: ${formatAmountNumber(r.totalDebits.toDouble(), activeCurr)}',
                            style: AppTypography.caption(
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ),
                        Expanded(
                          child: Text(
                            'دائن: ${formatAmountNumber(r.totalCredits.toDouble(), activeCurr)}',
                            style: AppTypography.caption(
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Text(
                          'الرصيد: ${formatMoneyAmount(r.absoluteBalance.toDouble(), activeCurr)} (${r.balanceSideLabel})',
                          style: AppTypography.bodySmall(
                            color: r.isAbnormal
                                ? AppColors.warningStrong
                                : AppColors.primaryDark,
                          ).copyWith(fontWeight: FontWeight.w600),
                        ),
                        if (r.isAbnormal) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: AppColors.warningLight,
                              borderRadius: BorderRadius.circular(
                                AppDecorations.radiusSmall,
                              ),
                            ),
                            child: Text(
                              'رصيد معكوس',
                              style: AppTypography.caption(
                                color: AppColors.warningStrong,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
          if (canWrite) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _showAddAccountSheet,
              icon: const Icon(Icons.add_rounded),
              label: const Text('إضافة حساب جديد لدليل الحسابات'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _summaryMetric({required String label, required String value}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: AppTypography.caption(color: AppColors.textSecondary),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          style: AppTypography.bodySmall(
            color: AppColors.textPrimary,
          ).copyWith(fontWeight: FontWeight.w600),
        ),
      ],
    );
  }

  Widget _buildJournalsTab({required bool canWrite}) {
    final accountById = {for (final a in _accounts) a['id'].toString(): a};
    final reversedOriginIds = {
      for (final j in _journals)
        if (j['reversal_of_journal_entry_id'] != null)
          j['reversal_of_journal_entry_id'].toString(),
    };
    final journalCurrencies = {
      for (final j in _journals)
        if (j['currency_code'] != null) j['currency_code'].toString(),
    }.toList()..sort();

    final query = _journalSearchCtrl.text.trim().toLowerCase();
    final filtered = _journals.where((j) {
      if (_journalCurrencyFilter != null &&
          j['currency_code']?.toString() != _journalCurrencyFilter) {
        return false;
      }
      final isManual = j['source_type'] == 'manual_adjustment';
      if (_journalSourceFilter == 'manual' && !isManual) return false;
      if (_journalSourceFilter == 'auto' && isManual) return false;
      if (query.isNotEmpty) {
        final hay =
            '${j['entry_number'] ?? ''} ${j['description'] ?? ''} ${j['source_reference'] ?? ''}'
                .toLowerCase();
        if (!hay.contains(query)) return false;
      }
      return true;
    }).toList();

    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _journalSearchCtrl,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              hintText: 'بحث برقم القيد أو البيان أو المرجع...',
              prefixIcon: const Icon(Icons.search_rounded, size: 20),
              suffixIcon: _journalSearchCtrl.text.isNotEmpty
                  ? IconButton(
                      onPressed: () {
                        _journalSearchCtrl.clear();
                        setState(() {});
                      },
                      icon: const Icon(Icons.close_rounded, size: 18),
                    )
                  : null,
              isDense: true,
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              ChoiceChip(
                label: const Text('الكل'),
                selected: _journalSourceFilter == 'all',
                onSelected: (_) => setState(() => _journalSourceFilter = 'all'),
              ),
              ChoiceChip(
                label: const Text('ترحيل تلقائي'),
                selected: _journalSourceFilter == 'auto',
                onSelected: (_) =>
                    setState(() => _journalSourceFilter = 'auto'),
              ),
              ChoiceChip(
                label: const Text('قيد يدوي'),
                selected: _journalSourceFilter == 'manual',
                onSelected: (_) =>
                    setState(() => _journalSourceFilter = 'manual'),
              ),
              if (journalCurrencies.length > 1) ...[
                ChoiceChip(
                  label: const Text('كل العملات'),
                  selected: _journalCurrencyFilter == null,
                  onSelected: (_) =>
                      setState(() => _journalCurrencyFilter = null),
                ),
                for (final c in journalCurrencies)
                  ChoiceChip(
                    label: Text(c),
                    selected: _journalCurrencyFilter == c,
                    onSelected: (_) =>
                        setState(() => _journalCurrencyFilter = c),
                  ),
              ],
            ],
          ),
          const SizedBox(height: 12),
          if (filtered.isEmpty)
            const EmptyState(
              icon: Icons.menu_book_outlined,
              title: 'لا توجد قيود يومية مطابقة.',
            )
          else
            for (final j in filtered)
              _buildJournalCard(
                j: j,
                accountById: accountById,
                reversedOriginIds: reversedOriginIds,
                canWrite: canWrite,
              ),
          if (_hasMoreJournals) ...[
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _loadingMoreJournals ? null : _loadMoreJournals,
              icon: _loadingMoreJournals
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.expand_more_rounded),
              label: const Text('تحميل قيود أقدم'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildJournalCard({
    required Map<String, dynamic> j,
    required Map<String, Map<String, dynamic>> accountById,
    required Set<String> reversedOriginIds,
    required bool canWrite,
  }) {
    final lines =
        List<Map<String, dynamic>>.from(
          j['journal_entry_lines'] as List? ?? const [],
        )..sort(
          (a, b) => ((a['line_number'] as num?) ?? 0).compareTo(
            (b['line_number'] as num?) ?? 0,
          ),
        );
    final currency =
        j['currency_code']?.toString() ??
        ref.read(merchantControllerProvider).currencyCode;
    final isManual = j['source_type'] == 'manual_adjustment';
    final isReversal = j['reversal_of_journal_entry_id'] != null;
    final isAlreadyReversed = reversedOriginIds.contains(j['id']?.toString());
    final isVoided = j['status'] == 'voided';
    final sourceRef = j['source_reference']?.toString().trim() ?? '';
    final headerDesc = j['description']?.toString().trim() ?? '';

    var entryTotalMinor = 0;
    for (final l in lines) {
      entryTotalMinor += parseServerMoney(l['debit_amount']).minorUnits;
    }
    final entryTotal = formatMoneyAmount(
      entryTotalMinor / 10000.0,
      currency,
    );

    final typeLabel = isReversal
        ? 'قيد عكسي'
        : isManual
        ? 'قيد يدوي'
        : 'ترحيل تلقائي';

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: AppColors.white,
        borderRadius: AppDecorations.roundedMedium,
        border: Border.all(color: AppColors.borderLight),
      ),
      child: ExpansionTile(
        title: Row(
          children: [
            Expanded(
              child: Text(
                '#${j['entry_number']} • $headerDesc',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTypography.titleSmall(color: AppColors.textPrimary),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              entryTotal,
              style: AppTypography.caption(
                color: AppColors.primaryDark,
              ).copyWith(fontWeight: FontWeight.w600),
            ),
          ],
        ),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                '${j['entry_date']} • $typeLabel',
                style: AppTypography.caption(color: AppColors.textSecondary),
              ),
              _badge(currency, AppColors.primaryContainer, AppColors.primary),
              if (sourceRef.isNotEmpty)
                _badge(
                  'مرجع: $sourceRef',
                  AppColors.surfaceContainerSoft,
                  AppColors.textSecondary,
                ),
              if (isVoided)
                _badge('ملغى', AppColors.warningLight, AppColors.warningStrong),
              if (isAlreadyReversed)
                _badge(
                  'معكوس',
                  AppColors.accentGoldContainer,
                  AppColors.accentGoldDark,
                ),
            ],
          ),
        ),
        childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
        children: [
          for (final l in lines)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          localizedAccountingAccountName(
                            accountById[l['account_id']]?['account_code']
                                ?.toString(),
                            accountById[l['account_id']]?['account_name']
                                    ?.toString() ??
                                l['account_id'].toString(),
                          ),
                          style: AppTypography.caption(
                            color: AppColors.textPrimary,
                          ).copyWith(fontWeight: FontWeight.w500),
                        ),
                        if ((l['description']?.toString().trim() ?? '')
                                .isNotEmpty &&
                            l['description']?.toString().trim() != headerDesc)
                          Text(
                            l['description'].toString().trim(),
                            style: AppTypography.caption(
                              color: AppColors.textMuted,
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Builder(
                    builder: (_) {
                      final debit = parseServerMoney(l['debit_amount']);
                      final credit = parseServerMoney(l['credit_amount']);
                      final isDebit = debit.minorUnits > 0;
                      final amountText = formatAmountNumber(
                        (isDebit ? debit : credit).toDouble(),
                        currency,
                      );
                      return _badge(
                        isDebit ? 'مدين $amountText' : 'دائن $amountText',
                        isDebit
                            ? AppColors.primaryContainer
                            : AppColors.surfaceContainerSoft,
                        isDebit ? AppColors.primaryDark : AppColors.textPrimary,
                      );
                    },
                  ),
                ],
              ),
            ),
          if (canWrite &&
              isManual &&
              !isReversal &&
              !isAlreadyReversed &&
              !isVoided) ...[
            const Divider(height: 16),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: TextButton.icon(
                onPressed: _reversingJournal
                    ? null
                    : () => _reverseManualJournal(j),
                icon: const Icon(Icons.undo_rounded, size: 18),
                label: const Text('عكس القيد'),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _badge(String text, Color bg, Color fg) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(AppDecorations.radiusSmall),
      ),
      child: Text(
        text,
        style: AppTypography.caption(
          color: fg,
        ).copyWith(fontWeight: FontWeight.w500),
      ),
    );
  }

  Widget _buildManualJournalTab({required bool canWrite}) {
    if (!canWrite) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Text('ترحيل القيود اليدوية متاح للمالك أو المحاسب فقط.'),
        ),
      );
    }
    final manualAccounts = _accounts
        .where(
          (a) => a['allows_manual_posting'] == true && a['status'] == 'active',
        )
        .toList();
    final manualAccountIds = {
      for (final a in manualAccounts) a['id'].toString(),
    };
    final merchant = ref.watch(merchantControllerProvider);
    final journalCurrencies = merchant.supportedCurrencies;
    final journalCurrency =
        _manualCurrency != null && journalCurrencies.contains(_manualCurrency)
        ? _manualCurrency!
        : merchant.currencyCode;

    final live = computeLiveManualTotals([
      for (final l in _lines)
        ManualJournalLineInput(
          accountId: l.accountId,
          isDebit: l.isDebit,
          amountText: l.amountCtrl.text,
          note: l.noteCtrl.text,
        ),
    ]);
    final dateInClosed = isDateInClosedPeriod(_manualDate, _periods);

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (journalCurrencies.length > 1) ...[
          Text(
            'عملة القيد',
            style: AppTypography.bodySmall(color: AppColors.textSecondary),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            children: [
              for (final code in journalCurrencies)
                ChoiceChip(
                  label: Text(CurrencyCatalog.nameOf(code)),
                  selected: code == journalCurrency,
                  onSelected: _postingManual
                      ? null
                      : (_) => setState(
                          () => _manualCurrency = code == merchant.currencyCode
                              ? null
                              : code,
                        ),
                ),
            ],
          ),
          const SizedBox(height: 10),
        ],
        OutlinedButton.icon(
          onPressed: () async {
            final picked = await showDatePicker(
              context: context,
              initialDate: _manualDate,
              firstDate: DateTime(2020),
              lastDate: DateTime.now().add(const Duration(days: 30)),
            );
            if (picked != null) setState(() => _manualDate = picked);
          },
          icon: const Icon(Icons.calendar_today_outlined, size: 18),
          label: Text(
            'تاريخ القيد: ${DateFormat('yyyy-MM-dd').format(_manualDate)}',
          ),
        ),
        if (dateInClosed) ...[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: AppColors.warningLight,
              borderRadius: AppDecorations.roundedMedium,
              border: Border.all(color: AppColors.warning),
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.lock_outline_rounded,
                  size: 18,
                  color: AppColors.warningStrong,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'التاريخ المختار يقع داخل فترة محاسبية مقفلة ولا يمكن الترحيل إليه.',
                    style: AppTypography.caption(
                      color: AppColors.warningStrong,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 10),
        TextField(
          controller: _descCtrl,
          maxLength: 500,
          decoration: const InputDecoration(
            labelText: 'بيان القيد اليدوي',
            counterText: '',
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _refCtrl,
          decoration: const InputDecoration(labelText: 'مرجع السند (اختياري)'),
        ),
        const SizedBox(height: 14),
        Row(
          children: [
            Expanded(
              child: Text(
                'أسطر القيد (${_lines.length})',
                style: AppTypography.titleSmall(color: AppColors.textPrimary),
              ),
            ),
            TextButton.icon(
              onPressed: _showAddAccountSheet,
              icon: const Icon(Icons.add_chart_rounded, size: 18),
              label: const Text('حساب جديد'),
            ),
            TextButton.icon(
              onPressed: () =>
                  setState(() => _lines.add(_ManualLineDraft(isDebit: true))),
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('إضافة سطر'),
            ),
          ],
        ),
        for (var i = 0; i < _lines.length; i++)
          Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: AppColors.white,
              borderRadius: AppDecorations.roundedMedium,
              border: Border.all(color: AppColors.borderLight),
            ),
            child: Column(
              children: [
                Row(
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        key: ValueKey(
                          'line_${i}_${_lines[i].accountId}_${manualAccounts.length}',
                        ),
                        initialValue: manualAccountIds.contains(
                          _lines[i].accountId,
                        )
                            ? _lines[i].accountId
                            : null,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'الحساب',
                          isDense: true,
                        ),
                        items: [
                          for (final a in manualAccounts)
                            DropdownMenuItem(
                              value: a['id'].toString(),
                              child: Text(
                                '${a['account_code']} - ${localizedAccountingAccountName(a['account_code']?.toString(), a['account_name']?.toString() ?? '')}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: (v) =>
                            setState(() => _lines[i].accountId = v),
                      ),
                    ),
                    if (_lines.length > 2)
                      IconButton(
                        tooltip: 'حذف السطر',
                        onPressed: () => setState(() {
                          _lines.removeAt(i).dispose();
                        }),
                        icon: const Icon(
                          Icons.delete_outline_rounded,
                          color: AppColors.error,
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    SegmentedButton<bool>(
                      showSelectedIcon: false,
                      segments: const [
                        ButtonSegment(value: true, label: Text('مدين')),
                        ButtonSegment(value: false, label: Text('دائن')),
                      ],
                      selected: {_lines[i].isDebit},
                      onSelectionChanged: (s) =>
                          setState(() => _lines[i].isDebit = s.first),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: _lines[i].amountCtrl,
                        textDirection: TextDirection.ltr,
                        inputFormatters: const [AmountInputFormatter()],
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        onChanged: (_) => setState(() {}),
                        decoration: const InputDecoration(
                          labelText: 'المبلغ',
                          isDense: true,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _lines[i].noteCtrl,
                  maxLength: 200,
                  decoration: const InputDecoration(
                    labelText: 'بيان السطر (اختياري)',
                    isDense: true,
                    counterText: '',
                  ),
                ),
              ],
            ),
          ),
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: live.balanced
                ? AppColors.successSurfaceSoft
                : AppColors.warningLight,
            borderRadius: AppDecorations.roundedMedium,
          ),
          child: Text(
            live.balanced
                ? 'القيد متوازن (مدين ${formatMoneyAmount(live.debit.toDouble(), journalCurrency)} = دائن ${formatMoneyAmount(live.credit.toDouble(), journalCurrency)})'
                : 'مجموع المدين: ${formatMoneyAmount(live.debit.toDouble(), journalCurrency)} • مجموع الدائن: ${formatMoneyAmount(live.credit.toDouble(), journalCurrency)}',
            textAlign: TextAlign.center,
            style: AppTypography.bodySmall(color: AppColors.textPrimary),
          ),
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: (_postingManual || dateInClosed)
              ? null
              : _submitManualJournal,
          icon: _postingManual
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: AppColors.white,
                  ),
                )
              : const Icon(Icons.check_rounded),
          label: const Text('ترحيل القيد اليدوي'),
        ),
      ],
    );
  }

  Widget _buildPeriodsTab({required bool canWrite}) {
    final hasDiscrepancy = _reconciliation.any(
      (r) => !ReconciliationStatus.fromMap(r).isReconciled,
    );
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Container(
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: AppColors.surfaceContainerSoft,
            borderRadius: AppDecorations.roundedMedium,
            border: Border.all(color: AppColors.borderLight),
          ),
          child: Text(
            'قفل الفترة المحاسبية يمنع إضافة أو تعديل أو ترحيل أي عمليات بتاريخ داخل الفترة المقفلة لحماية سلامة الدفاتر التاريخية.',
            style: AppTypography.caption(color: AppColors.textSecondary),
          ),
        ),
        if (hasDiscrepancy)
          Container(
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.warningLight,
              borderRadius: AppDecorations.roundedMedium,
              border: Border.all(color: AppColors.warning),
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.warning_amber_rounded,
                  color: AppColors.warningStrong,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'توجد فروقات مطابقة حاليًا؛ يجب حلها قبل قفل أي فترة جديدة.',
                    style: AppTypography.caption(
                      color: AppColors.warningStrong,
                    ),
                  ),
                ),
              ],
            ),
          ),
        if (canWrite) ...[
          FilledButton.icon(
            onPressed: (_closingPeriod || hasDiscrepancy) ? null : _closePeriod,
            icon: _closingPeriod
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: AppColors.white,
                    ),
                  )
                : const Icon(Icons.lock_outline_rounded),
            label: const Text('قفل فترة محاسبية جديدة'),
          ),
          const SizedBox(height: 16),
        ],
        if (_periods.isEmpty)
          const EmptyState(
            icon: Icons.lock_clock_outlined,
            title: 'لا توجد فترات محاسبية مقفلة بعد.',
          )
        else
          for (final p in _periods)
            Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AppColors.white,
                borderRadius: AppDecorations.roundedMedium,
                border: Border.all(color: AppColors.borderLight),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.lock_clock_outlined,
                    color: AppColors.primary,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${p['period_start']}  ←  ${p['period_end']}',
                          style: AppTypography.titleSmall(
                            color: AppColors.textPrimary,
                          ),
                        ),
                        if (p['closed_at'] != null)
                          Text(
                            'أُقفلت في ${DateFormat('yyyy/MM/dd').format(DateTime.parse(p['closed_at'].toString()).toLocal())}',
                            style: AppTypography.caption(
                              color: AppColors.textSecondary,
                            ),
                          ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: AppColors.primaryContainer,
                      borderRadius: BorderRadius.circular(
                        AppDecorations.radiusSmall,
                      ),
                    ),
                    child: Text(
                      p['status'] == 'closed' ? 'مقفلة' : 'مفتوحة',
                      style: AppTypography.caption(color: AppColors.primary),
                    ),
                  ),
                ],
              ),
            ),
      ],
    );
  }
}

class _ManualLineDraft {
  _ManualLineDraft({required this.isDebit});
  String? accountId;
  bool isDebit;
  final TextEditingController amountCtrl = TextEditingController();
  final TextEditingController noteCtrl = TextEditingController();

  void dispose() {
    amountCtrl.dispose();
    noteCtrl.dispose();
  }
}
