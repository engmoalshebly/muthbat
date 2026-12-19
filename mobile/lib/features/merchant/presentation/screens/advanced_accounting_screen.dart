import 'package:flutter/material.dart';
import 'package:muthbat/shared/widgets/empty_state.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart' hide TextDirection;
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import 'package:muthbat/app/theme/app_colors.dart';
import 'package:muthbat/app/theme/app_decorations.dart';
import 'package:muthbat/app/theme/app_typography.dart';
import 'package:muthbat/core/config/supabase_config.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/core/services/cloud_error_text.dart';
import 'package:muthbat/features/auth/presentation/controllers/auth_controller.dart';
import 'package:muthbat/features/merchant/presentation/controllers/merchant_controller.dart';
import 'package:muthbat/shared/widgets/top_notice.dart';
import 'package:muthbat/core/finance/amount_input_formatter.dart';
import 'package:muthbat/core/finance/currency_info.dart';

/// شاشة المحاسبة المتقدمة: ميزان المراجعة، القيود اليومية، القيد اليدوي، وإقفال الفترات.
class AdvancedAccountingScreen extends ConsumerStatefulWidget {
  const AdvancedAccountingScreen({super.key});

  @override
  ConsumerState<AdvancedAccountingScreen> createState() =>
      _AdvancedAccountingScreenState();
}

class _AdvancedAccountingScreenState
    extends ConsumerState<AdvancedAccountingScreen> {
  static const _timeout = Duration(seconds: 20);
  static const _uuid = Uuid();

  bool _loading = true;
  String? _error;
  String? _serverBusinessId;

  List<Map<String, dynamic>> _trialBalance = const [];
  List<Map<String, dynamic>> _reconciliation = const [];
  List<Map<String, dynamic>> _journals = const [];
  List<Map<String, dynamic>> _accounts = const [];
  List<Map<String, dynamic>> _periods = const [];
  String? _selectedCurrency;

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
  bool _closingPeriod = false;

  bool get _canWrite {
    final role = ref.read(authControllerProvider).businessRole;
    return role == 'owner' || role == 'admin' || role == 'accountant';
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _descCtrl.dispose();
    _refCtrl.dispose();
    for (final line in _lines) {
      line.dispose();
    }
    super.dispose();
  }

  String _localizedAccountName(String? code, String fallback) => switch (code) {
    '1000' => 'النقدية بالصندوق ($fallback)',
    '1010' => 'البنك / الحسابات المصرفية ($fallback)',
    '1100' => 'ذمم العملاء المدينة ($fallback)',
    '3100' => 'رصيد افتتاحي / حقوق الملكية ($fallback)',
    '4000' => 'إيرادات المبيعات ($fallback)',
    '5100' => 'الخصومات المسموح بها ($fallback)',
    _ => fallback,
  };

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
        client
            .from('journal_entries')
            .select(
              'id, entry_number, source_type, source_reference, entry_date, description, status, posted_at, journal_entry_lines(line_number, account_id, description, debit_amount, credit_amount)',
            )
            .eq('business_id', serverBizId)
            .order('entry_number', ascending: false)
            .limit(40)
            .timeout(_timeout),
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
      if (!mounted) return;
      final trial = List<Map<String, dynamic>>.from(results[0] as List);
      final currencies = {
        for (final r in trial)
          if (r['currency_code'] != null) r['currency_code'].toString(),
      }.toList()..sort();
      setState(() {
        _serverBusinessId = serverBizId;
        _trialBalance = trial;
        _reconciliation = List<Map<String, dynamic>>.from(results[1] as List);
        _journals = List<Map<String, dynamic>>.from(results[2] as List);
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

  Future<void> _submitManualJournal() async {
    final bizId = _serverBusinessId;
    if (bizId == null || _postingManual || !_canWrite) return;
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
    if (_lines.length < 2) {
      TopNotice.of(context).showSnackBar(
        const SnackBar(
          content: Text('يتطلب القيد اليدوي سطرين على الأقل.'),
          backgroundColor: AppColors.error,
        ),
      );
      return;
    }
    double totalDebit = 0;
    double totalCredit = 0;
    final payloadLines = <Map<String, dynamic>>[];
    for (var i = 0; i < _lines.length; i++) {
      final line = _lines[i];
      if (line.accountId == null) {
        TopNotice.of(context).showSnackBar(
          SnackBar(
            content: Text('اختر الحساب في السطر ${i + 1}.'),
            backgroundColor: AppColors.error,
          ),
        );
        return;
      }
      final amount = double.tryParse(
        line.amountCtrl.text.trim().replaceAll(',', '').replaceAll('٫', '.'),
      );
      if (amount == null || amount <= 0) {
        TopNotice.of(context).showSnackBar(
          SnackBar(
            content: Text('أدخل مبلغًا أكبر من صفر في السطر ${i + 1}.'),
            backgroundColor: AppColors.error,
          ),
        );
        return;
      }
      if (line.isDebit) {
        totalDebit += amount;
      } else {
        totalCredit += amount;
      }
      payloadLines.add({
        'account_id': line.accountId,
        'debit_amount': line.isDebit ? amount : 0,
        'credit_amount': line.isDebit ? 0 : amount,
        if (line.noteCtrl.text.trim().isNotEmpty)
          'description': line.noteCtrl.text.trim(),
      });
    }
    if ((totalDebit - totalCredit).abs() > 0.0001) {
      TopNotice.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'القيد غير متوازن: يجب أن يساوي إجمالي المدين إجمالي الدائن.',
          ),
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
              'p_lines': payloadLines,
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
                'closed': 'لا يمكن الترحيل في فترة محاسبية مقفلة.',
                'Currency not allowed': 'هذه العملة غير مفعّلة في المتجر.',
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

  Future<void> _closePeriod() async {
    final bizId = _serverBusinessId;
    if (bizId == null || _closingPeriod || !_canWrite) return;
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
      helpText: 'اختر فترة منتهية لإقفالها',
    );
    if (range == null || !mounted) return;
    final fmt = DateFormat('yyyy-MM-dd');
    final startStr = fmt.format(range.start);
    final endStr = fmt.format(range.end);
    final confirm = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('إقفال فترة محاسبية'),
        content: Text(
          'سيتم إقفال الفترة من $startStr إلى $endStr.\n'
          'لن يُسمح بعد ذلك بإضافة أو تعديل أو ترحيل أي قيد بتاريخ داخل هذه الفترة، '
          'ولا يمكن إعادة فتحها. تأكد أن كل عملياتها مسجلة وصحيحة.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, false),
            child: const Text('تراجع'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogCtx, true),
            child: const Text('تأكيد الإقفال'),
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
          content: Text('تم إقفال الفترة المحاسبية'),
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
                'overlaps': 'تتداخل هذه الفترة مع فترة مقفلة سابقًا.',
                'not ended': 'لا يمكن إقفال فترة تشمل اليوم أو أيامًا قادمة.',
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
    return DefaultTabController(
      length: 4,
      child: Scaffold(
        backgroundColor: AppColors.backgroundLight,
        appBar: AppBar(
          backgroundColor: AppColors.backgroundLight,
          title: const Text('المحاسبة المتقدمة'),
          actions: [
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
              Tab(text: 'إقفال الفترات'),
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
            : TabBarView(
                children: [
                  _buildTrialBalanceTab(),
                  _buildJournalsTab(),
                  _buildManualJournalTab(),
                  _buildPeriodsTab(),
                ],
              ),
      ),
    );
  }

  Widget _buildTrialBalanceTab() {
    final currencies = {
      for (final r in _trialBalance)
        if (r['currency_code'] != null) r['currency_code'].toString(),
    }.toList()..sort();
    final activeCurr = _selectedCurrency ?? currencies.firstOrNull;
    final rows = activeCurr == null
        ? _trialBalance
        : _trialBalance
              .where((r) => r['currency_code']?.toString() == activeCurr)
              .toList();
    final rec = _reconciliation
        .where((r) => r['currency_code']?.toString() == activeCurr)
        .firstOrNull;
    final reconciled = rec == null || rec['is_reconciled'] == true;
    final fmt = NumberFormat('#,##0.##');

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
                      label: Text(c),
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
                      reconciled
                          ? 'المطابقة المحاسبية (${activeCurr ?? ''}): الدفتر العام متطابق مع أرصدة العملاء.'
                          : 'فرق مطابقة (${activeCurr ?? ''}): دفتر العملاء ${rec['ledger_balance']} مقابل اليومية ${rec['journal_ar_balance']}',
                      style: AppTypography.bodySmall(
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          for (final r in rows)
            Container(
              margin: const EdgeInsets.only(bottom: 8),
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
                          '${r['account_code']}',
                          style: AppTypography.caption(
                            color: AppColors.primary,
                          ).copyWith(fontWeight: FontWeight.w500),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _localizedAccountName(
                            r['account_code']?.toString(),
                            r['account_name']?.toString() ?? '',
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
                          'مدين: ${fmt.format((r['total_debits'] as num?) ?? 0)}',
                          style: AppTypography.caption(
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ),
                      Expanded(
                        child: Text(
                          'دائن: ${fmt.format((r['total_credits'] as num?) ?? 0)}',
                          style: AppTypography.caption(
                            color: AppColors.textSecondary,
                          ),
                        ),
                      ),
                      Text(
                        'الرصيد: ${fmt.format((r['normal_balance_amount'] as num?) ?? 0)}',
                        style: AppTypography.bodySmall(
                          color: AppColors.primaryDark,
                        ).copyWith(fontWeight: FontWeight.w500),
                      ),
                    ],
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildJournalsTab() {
    if (_journals.isEmpty) {
      return const EmptyState(
        icon: Icons.menu_book_outlined,
        title: 'لا توجد قيود يومية مرحّلة بعد.',
      );
    }
    final accountById = {for (final a in _accounts) a['id'].toString(): a};
    final fmt = NumberFormat('#,##0.##');
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.builder(
        padding: const EdgeInsets.all(16),
        itemCount: _journals.length,
        itemBuilder: (_, i) {
          final j = _journals[i];
          final lines =
              List<Map<String, dynamic>>.from(
                j['journal_entry_lines'] as List? ?? const [],
              )..sort(
                (a, b) => ((a['line_number'] as num?) ?? 0).compareTo(
                  (b['line_number'] as num?) ?? 0,
                ),
              );
          final isManual = j['source_type'] == 'manual_adjustment';
          return Container(
            margin: const EdgeInsets.only(bottom: 10),
            decoration: BoxDecoration(
              color: AppColors.white,
              borderRadius: AppDecorations.roundedMedium,
              border: Border.all(color: AppColors.borderLight),
            ),
            child: ExpansionTile(
              title: Text(
                '#${j['entry_number']} • ${j['description']}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppTypography.titleSmall(color: AppColors.textPrimary),
              ),
              subtitle: Text(
                '${j['entry_date']} • ${isManual ? 'قيد يدوي' : 'ترحيل تلقائي'}',
                style: AppTypography.caption(color: AppColors.textSecondary),
              ),
              childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
              children: [
                for (final l in lines)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            _localizedAccountName(
                              accountById[l['account_id']]?['account_code']
                                  ?.toString(),
                              accountById[l['account_id']]?['account_name']
                                      ?.toString() ??
                                  l['account_id'].toString(),
                            ),
                            style: AppTypography.caption(
                              color: AppColors.textPrimary,
                            ),
                          ),
                        ),
                        Text(
                          ((l['debit_amount'] as num?) ?? 0) > 0
                              ? 'مدين ${fmt.format(l['debit_amount'])}'
                              : 'دائن ${fmt.format(l['credit_amount'])}',
                          style: AppTypography.caption(
                            color: ((l['debit_amount'] as num?) ?? 0) > 0
                                ? AppColors.debtRed
                                : AppColors.paymentGreen,
                          ).copyWith(fontWeight: FontWeight.w500),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildManualJournalTab() {
    if (!_canWrite) {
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
    double debits = 0, credits = 0;
    for (final l in _lines) {
      final v =
          double.tryParse(
            l.amountCtrl.text.trim().replaceAll(',', '').replaceAll('٫', '.'),
          ) ??
          0;
      if (l.isDebit) {
        debits += v;
      } else {
        credits += v;
      }
    }
    final balanced = debits > 0 && (debits - credits).abs() <= 0.0001;
    final merchant = ref.watch(merchantControllerProvider);
    final journalCurrencies = merchant.supportedCurrencies;
    final journalCurrency =
        _manualCurrency != null && journalCurrencies.contains(_manualCurrency)
        ? _manualCurrency!
        : merchant.currencyCode;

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
                        initialValue: _lines[i].accountId,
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
                                '${a['account_code']} - ${_localizedAccountName(a['account_code']?.toString(), a['account_name']?.toString() ?? '')}',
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
              ],
            ),
          ),
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: balanced
                ? AppColors.successSurfaceSoft
                : AppColors.warningLight,
            borderRadius: AppDecorations.roundedMedium,
          ),
          child: Text(
            balanced
                ? 'القيد متوازن (مدين $debits = دائن $credits)'
                : 'مجموع المدين: $debits • مجموع الدائن: $credits',
            textAlign: TextAlign.center,
            style: AppTypography.bodySmall(color: AppColors.textPrimary),
          ),
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: _postingManual ? null : _submitManualJournal,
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

  Widget _buildPeriodsTab() {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (_canWrite) ...[
          FilledButton.icon(
            onPressed: _closingPeriod ? null : _closePeriod,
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
            label: const Text('إقفال فترة محاسبية جديدة'),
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
