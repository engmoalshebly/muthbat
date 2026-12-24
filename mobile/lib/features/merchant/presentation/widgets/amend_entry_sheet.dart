import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import 'package:muthbat/app/theme/app_colors.dart';
import 'package:muthbat/app/theme/app_decorations.dart';
import 'package:muthbat/app/theme/app_typography.dart';
import 'package:muthbat/core/config/supabase_config.dart';
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/core/finance/currency_info.dart';
import 'package:muthbat/core/services/cloud_error_text.dart';
import 'package:muthbat/core/formatting/entry_description.dart';
import 'package:muthbat/core/security/cloud_session.dart';
import 'package:muthbat/core/sync/sync_engine.dart';
import 'package:muthbat/core/sync/sync_policy.dart';
import 'package:muthbat/features/merchant/data/correction_refusals.dart';
import 'package:muthbat/features/merchant/data/models/ledger_entry_item_model.dart';
import 'package:muthbat/features/merchant/data/models/ledger_entry_model.dart';
import 'package:muthbat/core/finance/amount_input_formatter.dart';
import 'package:muthbat/shared/widgets/form_sheet_components.dart';
import 'package:muthbat/shared/widgets/offline_note.dart';

class LedgerAmendment {
  const LedgerAmendment({
    required this.id,
    required this.reason,
    required this.createdAt,
    required this.before,
    required this.after,
    required this.originalEntryId,
    required this.replacementEntryId,
    this.syncStatus = 'synced',
  });

  /// A row of this device's copy, including amendments not sent yet.
  factory LedgerAmendment.fromLocalMap(Map<String, dynamic> map) =>
      LedgerAmendment(
        id: map['id'] as String,
        reason: map['reason'] as String,
        createdAt: DateTime.parse(map['created_at'] as String).toLocal(),
        before: Map<String, dynamic>.from(
          jsonDecode(map['before_json'] as String) as Map,
        ),
        after: Map<String, dynamic>.from(
          jsonDecode(map['after_json'] as String) as Map,
        ),
        originalEntryId: map['original_entry_id'] as String,
        replacementEntryId: map['replacement_entry_id'] as String,
        syncStatus: map['sync_status'] as String,
      );

  factory LedgerAmendment.fromMap(Map<String, dynamic> map) => LedgerAmendment(
    id: map['id'] as String,
    reason: map['reason'] as String? ?? '',
    createdAt: DateTime.parse(map['created_at'] as String).toLocal(),
    before: Map<String, dynamic>.from(map['before_data'] as Map? ?? const {}),
    after: Map<String, dynamic>.from(map['after_data'] as Map? ?? const {}),
    originalEntryId: map['original_entry_id'] as String,
    replacementEntryId: map['replacement_entry_id'] as String,
  );

  final String id, reason, originalEntryId, replacementEntryId, syncStatus;
  final DateTime createdAt;
  final Map<String, dynamic> before, after;
}

class LedgerEntryEvent {
  const LedgerEntryEvent(this.type, this.createdAt);
  final String type;
  final DateTime createdAt;

  String get label => switch (type) {
    'created' => 'أُنشئ القيد',
    'notification_queued' => 'أُرسل إشعار للعميل',
    'viewed' => 'اطّلع عليه العميل',
    'confirmed' => 'أكّده العميل',
    'disputed' => 'اعترض عليه العميل',
    'dispute_resolved' => 'حُسم الاعتراض',
    'reversed' => 'عُكس القيد',
    _ => type,
  };

  IconData get icon => switch (type) {
    'created' => Icons.add_circle_outline,
    'notification_queued' => Icons.notifications_none_rounded,
    'viewed' => Icons.visibility_outlined,
    'confirmed' => Icons.verified_outlined,
    'disputed' => Icons.report_problem_outlined,
    'dispute_resolved' => Icons.gavel_rounded,
    'reversed' => Icons.undo_rounded,
    _ => Icons.circle_outlined,
  };
}

/// What became of an amendment by the time its form closes.
enum AmendmentOutcome {
  /// The server posted it.
  posted,

  /// It is saved here and will be sent when the server can be reached.
  saved,
}

/// The server refused an amendment that was just saved here.
class AmendmentRefused implements Exception {
  const AmendmentRefused(this.message, this.code);
  final String message;
  final String? code;

  @override
  String toString() => message;
}

/// Amends a posted entry (reversal + replacement + audit record). It is saved
/// on this device first and sent by the sync engine.
class LedgerAmendmentRepository {
  LedgerAmendmentRepository({
    SupabaseClient? client,
    Future<void> Function()? sync,
    bool Function()? syncing,
  }) : _injected = client,
       _sync = sync ?? SyncEngine.instance.triggerSync,
       _syncing = syncing ?? (() => SyncEngine.instance.isBusy);
  final SupabaseClient? _injected;
  final Future<void> Function() _sync;
  final bool Function() _syncing;
  static const _timeout = Duration(seconds: 20);

  /// How long the form waits for the server's answer before it closes with
  /// the amendment still to be sent.
  static const _answerWait = Duration(seconds: 8);

  /// The signed-in client; throws when the server cannot be asked now.
  Future<SupabaseClient> _open() async {
    await openCloudSession(injected: _injected != null);
    return _injected ?? Supabase.instance.client;
  }

  Future<String> resolveServerId(String entryId) async {
    if (AppDatabase.instance.accountId == null) return entryId;
    return await AppDatabase.instance.getServerId(entryId) ?? entryId;
  }

  /// The entry's items, or an error when this device does not have them and
  /// the server cannot be asked: not the same as an entry without items.
  Future<List<LedgerEntryItemModel>> fetchItems(String entryId) async {
    if (AppDatabase.instance.accountId != null) {
      final local = await AppDatabase.instance.getLedgerEntryItems(entryId);
      if (local.isNotEmpty) {
        return local.map(LedgerEntryItemModel.fromMap).toList();
      }
    }
    final serverId = await resolveServerId(entryId);
    if (AppDatabase.instance.accountId != null &&
        await AppDatabase.instance.wasEntryRecordedHere(serverId)) {
      // Its items would be on this device if it had any.
      return const [];
    }
    final client = await _open();
    final rows = await client
        .from('ledger_entry_items')
        .select(
          'entry_id, line_no, item_name, unit, quantity, unit_price, line_total',
        )
        .eq('entry_id', serverId)
        .order('line_no')
        .timeout(_timeout);
    final parsed = rows.map(LedgerEntryItemModel.fromMap).toList();
    if (parsed.isNotEmpty && AppDatabase.instance.accountId != null) {
      await AppDatabase.instance.saveLedgerEntryItems(
        serverId,
        parsed.map((e) => e.toLocalMap(serverId)).toList(),
      );
    }
    return parsed;
  }

  /// Saves the amendment here, sends it, and waits a moment for the answer.
  /// Throws [AmendmentRefused] when the server refuses it meanwhile; it is then
  /// in the list of refused operations until [discard] removes it.
  Future<AmendmentOutcome> amend({
    required String entryId,
    required double amount,
    required String description,
    required String reason,
    required String requestId,
    required String reversalRequestId,
    required String expectedRequestId,
    List<Map<String, dynamic>>? items,
    List<Map<String, dynamic>>? localItems,
  }) async {
    final store = AppDatabase.instance;
    await store.saveEntryAmendmentOptimistic(
      entryId: entryId,
      amount: amount,
      description: description,
      reason: reason,
      requestId: requestId,
      reversalRequestId: reversalRequestId,
      expectedRequestId: expectedRequestId,
      rpcItems: items,
      localItems: localItems,
    );
    var ended = false;
    _sync().whenComplete(() => ended = true).ignore();
    final waited = Stopwatch()..start();
    while (true) {
      final idle = ended && !_syncing();
      final command = await store.getMutationByClientRequestId(requestId);
      if (command == null) return AmendmentOutcome.posted;
      final status = command['status'];
      final code = command['last_error_code'] as String?;
      if (status == 'dead_letter' && code != 'dependency_failed') {
        throw AmendmentRefused(command['last_error'] as String? ?? '', code);
      }
      if (idle || status == 'failed' || waited.elapsed > _answerWait) {
        return AmendmentOutcome.saved;
      }
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
  }

  /// Removes a refused amendment; the original entry already stands again.
  Future<void> discard(String requestId) =>
      AppDatabase.instance.discardDeadLetterMutation(requestId);

  /// Amendments kept on this device where [entryId] is either the original or
  /// the replacement, oldest first.
  Future<List<LedgerAmendment>> localAmendmentsFor(String entryId) async {
    if (AppDatabase.instance.accountId == null) return const [];
    final rows = await AppDatabase.instance.getLocalEntryAmendments(entryId);
    return rows.map(LedgerAmendment.fromLocalMap).toList();
  }

  /// The server's amendments of [entryId], which are also kept here.
  Future<List<LedgerAmendment>> amendmentsFor(String entryId) async {
    final client = await _open();
    final rows = await client
        .from('ledger_entry_amendments')
        .select()
        .or('original_entry_id.eq.$entryId,replacement_entry_id.eq.$entryId')
        .order('created_at')
        .timeout(_timeout);
    if (AppDatabase.instance.accountId != null) {
      await AppDatabase.instance.saveEntryAmendments(rows);
    }
    return rows.map(LedgerAmendment.fromMap).toList();
  }

  Future<List<LedgerEntryEvent>> events(String entryId) async {
    final client = await _open();
    final rows = await client
        .from('ledger_entry_events')
        .select('event_type, created_at')
        .eq('entry_id', entryId)
        .order('created_at')
        .timeout(_timeout);
    return [
      for (final r in rows)
        LedgerEntryEvent(
          r['event_type'] as String,
          DateTime.parse(r['created_at'] as String).toLocal(),
        ),
    ];
  }

  static String errorText(Object e) {
    // This device's own checks already explain themselves.
    if (e is FormatException) return e.message;
    if (e is StateError && RegExp(r'[\u0600-\u06FF]').hasMatch(e.message)) {
      return e.message;
    }
    return cloudErrorText(
      e is AmendmentRefused
          ? PostgrestException(message: e.message, code: e.code)
          : e,
      known: const {
        ...correctionRefusals,
        'Accounting period is closed': closedPeriodAmendment,
        'Invalid amendment data':
            'تحقق من المبلغ (أكبر من صفر)، والبيان والسبب (حرفان على الأقل).',
        'Entry not found':
            'القيد غير موجود على الخادم بعد. انتظر المزامنة ثم أعد المحاولة.',
        'Amendment request changed':
            'تعارض في طلب التعديل. أغلق النافذة وأعد المحاولة.',
        'Amendment identifier already used':
            'تعارض في طلب التعديل. أغلق النافذة وأعد المحاولة.',
        'Items': 'تحقق من صحة قائمة الأصناف ومجموعها.',
      },
      fallback: 'تعذر تعديل القيد. أعد المحاولة.',
    );
  }
}

class _EditableAmendmentItem {
  _EditableAmendmentItem({
    required String name,
    String? unit,
    required String qty,
    required String price,
  }) : nameController = TextEditingController(text: name),
       unitController = TextEditingController(text: unit ?? ''),
       qtyController = TextEditingController(text: qty),
       priceController = TextEditingController(text: price);

  final TextEditingController nameController;
  final TextEditingController unitController;
  final TextEditingController qtyController;
  final TextEditingController priceController;

  void dispose() {
    nameController.dispose();
    unitController.dispose();
    qtyController.dispose();
    priceController.dispose();
  }
}

/// نموذج تعديل قيد مُرحّل: المبلغ والبيان والأصناف (إن وُجدت) مع سبب إلزامي.
class AmendEntrySheet extends StatefulWidget {
  const AmendEntrySheet({super.key, required this.entry, this.repository});
  final LedgerEntryModel entry;
  final LedgerAmendmentRepository? repository;

  static bool canAmend(LedgerEntryModel entry) =>
      !entry.isReversed &&
      entry.syncStatus == 'synced' &&
      const {
        'debt',
        'payment',
        'discount',
        'opening_balance',
      }.contains(entry.entryType) &&
      entry.disputeStatus != 'open';

  static Future<AmendmentOutcome?> open(
    BuildContext context,
    LedgerEntryModel entry,
  ) => showModalBottomSheet<AmendmentOutcome>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (_) => AmendEntrySheet(entry: entry),
      );

  @override
  State<AmendEntrySheet> createState() => _AmendEntrySheetState();
}

class _AmendEntrySheetState extends State<AmendEntrySheet> {
  late final _repository = widget.repository ?? LedgerAmendmentRepository();
  late final _amount = TextEditingController(
    text: NumberFormat('0.####', 'en').format(widget.entry.amount),
  );
  late final _description = TextEditingController(
    text: widget.entry.description,
  );
  final _reason = TextEditingController();
  final _formKey = GlobalKey<FormState>();
  static const _uuid = Uuid();
  String _requestId = _uuid.v4();
  String _reversalId = _uuid.v4();
  final List<_EditableAmendmentItem> _items = [];
  bool _loadingItems = false;
  bool _hadOriginalItems = false;

  /// Whether the entry has items could not be checked without the server.
  bool _itemsUnknown = false;
  bool _saving = false;
  String? _error;

  int get _decimalScale =>
      CurrencyCatalog.forCode(widget.entry.currencyCode).decimalScale;

  @override
  void initState() {
    super.initState();
    if (widget.entry.entryType == 'debt') {
      _loadExistingItems();
    }
  }

  Future<void> _loadExistingItems() async {
    setState(() => _loadingItems = true);
    try {
      final loaded = await _repository.fetchItems(widget.entry.id);
      if (!mounted) return;
      if (loaded.isNotEmpty) {
        setState(() {
          _hadOriginalItems = true;
          for (final item in loaded) {
            _items.add(
              _EditableAmendmentItem(
                name: item.itemName,
                unit: item.unit,
                qty: LedgerEntryItemModel.formatTrimmedDecimal(
                  item.quantity,
                  3,
                ),
                price: LedgerEntryItemModel.formatTrimmedDecimal(
                  item.unitPrice,
                  LedgerEntryItemModel.unitPriceDecimals,
                ),
              ),
            );
          }
        });
        _recalculateTotalFromItems();
      }
    } catch (_) {
      // Non-blocking: user can still amend amount and description.
      if (mounted) setState(() => _itemsUnknown = true);
    } finally {
      if (mounted) setState(() => _loadingItems = false);
    }
  }

  @override
  void dispose() {
    _amount.dispose();
    _description.dispose();
    _reason.dispose();
    for (final row in _items) {
      row.dispose();
    }
    super.dispose();
  }

  double? _parseNum(String raw) =>
      double.tryParse(raw.trim().replaceAll(',', '').replaceAll('٫', '.'));

  double? get _parsed => _parseNum(_amount.text);

  void _recalculateTotalFromItems() {
    if (_items.isEmpty) return;
    final sum = LedgerEntryItemModel.sumQuantityPrices([
      for (final row in _items)
        if ((_parseNum(row.qtyController.text) ?? 0) > 0 &&
            (_parseNum(row.priceController.text) ?? 0) >= 0)
          (
            _parseNum(row.qtyController.text)!,
            _parseNum(row.priceController.text) ?? 0,
          ),
    ], decimalScale: _decimalScale);
    _amount.text = LedgerEntryItemModel.formatTrimmedDecimal(
      sum,
      _decimalScale,
    );
  }

  List<LedgerEntryItemModel>? _collectValidatedItems() {
    if (_items.isEmpty) return null;
    final list = <LedgerEntryItemModel>[];
    for (var i = 0; i < _items.length; i++) {
      final row = _items[i];
      final name = row.nameController.text.trim();
      final unit = row.unitController.text.trim();
      final qty = _parseNum(row.qtyController.text);
      final price = _parseNum(row.priceController.text);
      if (name.isEmpty || name.length > 120) {
        setState(
          () => _error = 'تحقق من اسم الصنف في السطر ${i + 1} (1 إلى 120 حرفًا).',
        );
        return null;
      }
      if (qty == null || qty <= 0) {
        setState(() => _error = 'أدخل كمية موجبة للصنف «$name».');
        return null;
      }
      if (price == null || price < 0) {
        setState(() => _error = 'أدخل سعر وحدة صالحًا للصنف «$name».');
        return null;
      }
      list.add(
        LedgerEntryItemModel(
          lineNo: i + 1,
          itemName: name,
          unit: unit.isEmpty ? null : unit,
          quantity: qty,
          unitPrice: price,
          lineTotal: LedgerEntryItemModel.computeLineTotal(
            qty,
            price,
            decimalScale: _decimalScale,
          ),
        ),
      );
    }
    return list;
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    List<LedgerEntryItemModel>? validatedItems;
    if (_items.isNotEmpty) {
      validatedItems = _collectValidatedItems();
      if (validatedItems == null) return;
      _recalculateTotalFromItems();
    }

    final amount = _parsed!;
    final itemsUnchanged = !_hadOriginalItems && _items.isEmpty;
    if (itemsUnchanged &&
        amount == widget.entry.amount &&
        _description.text.trim() == widget.entry.description.trim()) {
      setState(() => _error = 'لم تغيّر المبلغ ولا البيان.');
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final serverId = await _repository.resolveServerId(widget.entry.id);
      // null keeps the original items on an amount-preserving amendment, so a
      // merchant who removed every item must send an explicit empty list.
      final rpcItems = validatedItems
              ?.map((e) => e.toRpcJson(decimalScale: _decimalScale))
              .toList() ??
          (_hadOriginalItems ? const <Map<String, dynamic>>[] : null);
      final outcome = await _repository.amend(
        entryId: serverId,
        amount: amount,
        description: _description.text,
        reason: _reason.text,
        requestId: _requestId,
        reversalRequestId: _reversalId,
        expectedRequestId: widget.entry.clientRequestId,
        items: rpcItems,
        localItems: validatedItems
            ?.map((e) => e.toLocalMap('entry-$_requestId'))
            .toList(),
      );
      if (mounted) Navigator.pop(context, outcome);
    } on AmendmentRefused catch (e) {
      // Closed meanwhile: it stays in the list of refused operations.
      if (!mounted) return;
      final refused = _requestId;
      // The reason is shown here, so the merchant can correct it and send
      // again as a new amendment.
      _requestId = _uuid.v4();
      _reversalId = _uuid.v4();
      try {
        await _repository.discard(refused);
      } catch (_) {
        // Still listed among the refused operations.
      }
      _showError(LedgerAmendmentRepository.errorText(e));
    } catch (e) {
      _showError(LedgerAmendmentRepository.errorText(e));
    }
  }

  void _showError(String text) {
    if (!mounted) return;
    setState(() {
      _saving = false;
      _error = text;
    });
  }

  @override
  Widget build(BuildContext context) {
    final symbol = CurrencyCatalog.forCode(widget.entry.currencyCode).symbol;
    final hasItems = _items.isNotEmpty;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        0,
        20,
        20 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: Form(
        key: _formKey,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'تعديل القيد',
                style: AppTypography.titleMedium(color: AppColors.textPrimary),
              ),
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppColors.warningLight,
                  borderRadius: BorderRadius.circular(
                    AppDecorations.radiusControl,
                  ),
                ),
                child: Text(
                  'لا يُحذف القيد الأصلي. سيُسجَّل قيد عكسي له وقيد بديل بالقيم الجديدة، '
                  'ويُحفظ سجل بالتعديل وسببه يراه العميل في كشفه.',
                  style: AppTypography.caption(color: AppColors.textPrimary),
                ),
              ),
              if (_loadingItems)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 10),
                  child: LinearProgressIndicator(minHeight: 2),
                ),
              if (_itemsUnknown)
                const FormNote(
                  icon: Icons.info_outline_rounded,
                  text:
                      'أصناف هذا القيد لم تُنزَّل على جهازك. إن كانت له أصناف '
                      'وغيّرت المبلغ فلن تظهر في القيد البديل.',
                ),
              if (hasItems) ...[
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'الأصناف التفصيلية (${_items.length})',
                        style: AppTypography.titleSmall(
                          color: AppColors.textPrimary,
                        ),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: _saving || _items.length >= 50
                          ? null
                          : () {
                              setState(() {
                                _items.add(
                                  _EditableAmendmentItem(
                                    name: '',
                                    qty: '1',
                                    price: '0',
                                  ),
                                );
                              });
                            },
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: const Text('إضافة صنف'),
                    ),
                  ],
                ),
                for (var i = 0; i < _items.length; i++)
                  Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: AppColors.backgroundLight,
                      borderRadius: BorderRadius.circular(
                        AppDecorations.radiusControl,
                      ),
                      border: Border.all(color: AppColors.borderLight),
                    ),
                    child: Column(
                      children: [
                        Row(
                          children: [
                            Expanded(
                              flex: 3,
                              child: TextField(
                                controller: _items[i].nameController,
                                enabled: !_saving,
                                decoration: const InputDecoration(
                                  labelText: 'اسم الصنف',
                                  isDense: true,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              flex: 2,
                              child: TextField(
                                controller: _items[i].unitController,
                                enabled: !_saving,
                                decoration: const InputDecoration(
                                  labelText: 'الوحدة',
                                  isDense: true,
                                ),
                              ),
                            ),
                            IconButton(
                              tooltip: 'حذف الصنف',
                              onPressed: _saving
                                  ? null
                                  : () {
                                      setState(() {
                                        final removed = _items.removeAt(i);
                                        removed.dispose();
                                        _recalculateTotalFromItems();
                                      });
                                    },
                              icon: const Icon(
                                Icons.delete_outline_rounded,
                                size: 20,
                                color: AppColors.error,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _items[i].qtyController,
                                enabled: !_saving,
                                inputFormatters: const [AmountInputFormatter()],
                                keyboardType:
                                    const TextInputType.numberWithOptions(
                                      decimal: true,
                                    ),
                                onChanged: (_) => setState(
                                  _recalculateTotalFromItems,
                                ),
                                decoration: const InputDecoration(
                                  labelText: 'الكمية',
                                  isDense: true,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextField(
                                controller: _items[i].priceController,
                                enabled: !_saving,
                                inputFormatters: const [AmountInputFormatter()],
                                keyboardType:
                                    const TextInputType.numberWithOptions(
                                      decimal: true,
                                    ),
                                onChanged: (_) => setState(
                                  _recalculateTotalFromItems,
                                ),
                                decoration: InputDecoration(
                                  labelText: 'سعر الوحدة',
                                  suffixText: symbol,
                                  isDense: true,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
              ],
              const SizedBox(height: 14),
              TextFormField(
                controller: _amount,
                enabled: !_saving,
                readOnly: hasItems,
                inputFormatters: const [AmountInputFormatter()],
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: InputDecoration(
                  labelText: 'المبلغ الصحيح',
                  suffixText: symbol,
                  helperText: hasItems
                      ? 'يُحسب تلقائيًا من مجموع الأصناف'
                      : null,
                ),
                validator: (_) {
                  final v = _parsed;
                  if (v == null || v <= 0) return 'أدخل مبلغًا أكبر من صفر';
                  return null;
                },
              ),
              const SizedBox(height: 10),
              TextFormField(
                controller: _description,
                enabled: !_saving,
                maxLength: 500,
                decoration: const InputDecoration(labelText: 'البيان'),
                validator: (v) =>
                    (v ?? '').trim().length < 2 ? 'البيان قصير جدًا' : null,
              ),
              TextFormField(
                controller: _reason,
                enabled: !_saving,
                maxLength: maxAmendmentReason,
                minLines: 2,
                maxLines: 4,
                decoration: const InputDecoration(
                  labelText: 'سبب التعديل',
                  hintText: 'مثال: خطأ في إدخال المبلغ',
                  alignLabelWithHint: true,
                ),
                validator: (v) =>
                    (v ?? '').trim().length < 2 ? 'اذكر سبب التعديل' : null,
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    _error!,
                    style: AppTypography.bodySmall(color: AppColors.error),
                  ),
                ),
              FilledButton.icon(
                onPressed: _saving ? null : _submit,
                icon: _saving
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.edit_note_rounded),
                label: const Text('حفظ التعديل'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Amendment history (before/after) and the entry's event timeline.
class EntryHistorySection extends StatefulWidget {
  const EntryHistorySection({
    super.key,
    required this.entryId,
    this.isSynced = true,
    this.repository,
  });
  final String entryId;
  final bool isSynced;
  final LedgerAmendmentRepository? repository;

  @override
  State<EntryHistorySection> createState() => _EntryHistorySectionState();
}

class _EntryHistorySectionState extends State<EntryHistorySection> {
  late final _repository = widget.repository ?? LedgerAmendmentRepository();
  List<LedgerAmendment> _amendments = const [];
  List<LedgerEntryEvent> _events = const [];
  String? _resolvedId;
  late bool _loading = _asksServer;

  /// Why the server's part of the history is not shown.
  String? _note;

  bool get _asksServer => widget.isSynced && SupabaseConfig.cloudReady;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant EntryHistorySection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entryId != widget.entryId ||
        oldWidget.isSynced != widget.isSynced) {
      _amendments = const [];
      _events = const [];
      _load();
    }
  }

  /// Shows what this device knows at once, then adds what the server has.
  Future<void> _load() async {
    final entryId = widget.entryId;
    bool current() => mounted && widget.entryId == entryId;
    String id = entryId;
    var local = const <LedgerAmendment>[];
    try {
      id = await _repository.resolveServerId(entryId);
      local = await _repository.localAmendmentsFor(id);
    } catch (e) {
      debugPrint('[EntryHistory] local copy unavailable: $e');
    }
    if (!current()) return;
    setState(() {
      _resolvedId = id;
      _amendments = local;
      _note = null;
      _loading = _asksServer;
    });
    if (!_asksServer) return;
    try {
      final results = await Future.wait([
        _repository.amendmentsFor(id),
        _repository.events(id),
      ]);
      final remote = results[0] as List<LedgerAmendment>;
      final known = {for (final a in remote) a.id};
      if (!current()) return;
      setState(() {
        _amendments = [
          ...remote,
          for (final a in local)
            if (!known.contains(a.id)) a,
        ]..sort((a, b) => a.createdAt.compareTo(b.createdAt));
        _events = results[1] as List<LedgerEntryEvent>;
        _loading = false;
      });
    } catch (e) {
      final signIn = await needsSignIn(e);
      if (!current()) return;
      setState(() {
        _loading = false;
        _note = signIn
            ? OfflineNote.signIn
            : isWaitingForConnection(e)
            ? 'يكتمل سجل القيد عند الاتصال بالإنترنت.'
            : 'تعذر تحميل سجل القيد. أعد فتح التفاصيل للمحاولة مرة أخرى.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_amendments.isEmpty && _events.isEmpty && !_loading && _note == null) {
      return const SizedBox.shrink();
    }
    final date = DateFormat('yyyy/MM/dd - hh:mm a', 'ar');
    final number = NumberFormat('#,##0.##');
    final currentId = _resolvedId ?? widget.entryId;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_amendments.isNotEmpty) ...[
          const SizedBox(height: 16),
          Text(
            'سجل التعديلات',
            style: AppTypography.titleSmall(
              color: AppColors.textPrimary,
            ).copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          for (final a in _amendments)
            Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppColors.backgroundLight,
                borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
                border: Border.all(color: AppColors.borderLight),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    a.originalEntryId == currentId
                        ? 'عُدّل هذا القيد • ${date.format(a.createdAt)}'
                        : 'هذا القيد بديل عن قيد معدَّل • ${date.format(a.createdAt)}',
                    style: AppTypography.caption(
                      color: AppColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 6),
                  _diff(
                    'المبلغ',
                    number.format(num.tryParse('${a.before['amount']}') ?? 0),
                    number.format(num.tryParse('${a.after['amount']}') ?? 0),
                  ),
                  _diff(
                    'البيان',
                    readableEntryDescription(a.before['description']),
                    readableEntryDescription(a.after['description']),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'السبب: ${a.reason}',
                    style: AppTypography.bodySmall(color: AppColors.textPrimary),
                  ),
                  if (a.syncStatus != 'synced') ...[
                    const SizedBox(height: 4),
                    Text(
                      a.syncStatus == 'dead_letter'
                          ? 'رفضه الخادم. راجعه في «عمليات رفضها الخادم».'
                          : 'محفوظ على جهازك، ويُرسل عند توفر الإنترنت.',
                      style: AppTypography.caption(
                        color: a.syncStatus == 'dead_letter'
                            ? AppColors.error
                            : AppColors.textSecondary,
                      ),
                    ),
                  ],
                ],
              ),
            ),
        ],
        if (_events.isNotEmpty) ...[
          const SizedBox(height: 16),
          Text(
            'الخط الزمني للقيد',
            style: AppTypography.titleSmall(
              color: AppColors.textPrimary,
            ).copyWith(fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 6),
          for (final e in _events)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  Icon(e.icon, size: 18, color: AppColors.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      e.label,
                      style: AppTypography.bodySmall(
                        color: AppColors.textPrimary,
                      ),
                    ),
                  ),
                  Text(
                    date.format(e.createdAt),
                    style: AppTypography.caption(color: AppColors.textMuted),
                  ),
                ],
              ),
            ),
        ],
        if (_loading)
          const Padding(
            padding: EdgeInsets.all(12),
            child: Center(
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          ),
        if (_note != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              _note!,
              style: AppTypography.caption(color: AppColors.textMuted),
            ),
          ),
      ],
    );
  }

  Widget _diff(String label, String before, String after) {
    if (before == after) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: '$label: ',
              style: AppTypography.caption(color: AppColors.textSecondary),
            ),
            TextSpan(
              text: before,
              style: AppTypography.bodySmall(
                color: AppColors.error,
              ).copyWith(decoration: TextDecoration.lineThrough),
            ),
            const TextSpan(text: '  ←  '),
            TextSpan(
              text: after,
              style: AppTypography.bodySmall(
                color: AppColors.success,
              ).copyWith(fontWeight: FontWeight.w700),
            ),
          ],
        ),
      ),
    );
  }
}
