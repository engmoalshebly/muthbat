import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../app/router/app_routes.dart';
import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_decorations.dart';
import '../../../app/theme/app_typography.dart';
import '../../../shared/widgets/home_components.dart';
import '../../../shared/widgets/top_notice.dart';
import '../data/support_inbox_repository.dart';

/// «صندوق الدعم»: the team reads people's requests and answers them.
class SupportInboxScreen extends StatefulWidget {
  const SupportInboxScreen({super.key, this.repository});
  final SupportInboxRepository? repository;

  static Future<void> open(BuildContext context) => Navigator.of(
    context,
  ).push(AppRoutes.accountPage(builder: (_) => const SupportInboxScreen()));

  @override
  State<SupportInboxScreen> createState() => _SupportInboxScreenState();
}

class _SupportInboxScreenState extends State<SupportInboxScreen> {
  late final _repository = widget.repository ?? SupportInboxRepository();
  List<SupportInboxItem> _items = const [];
  bool _closed = false;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final closed = _closed;
    try {
      final items = await _repository.load(closed: closed);
      if (!mounted || closed != _closed) return;
      setState(() {
        _items = items;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted || closed != _closed) return;
      setState(() {
        _loading = false;
        _error = SupportInboxRepository.errorText(e);
      });
    }
  }

  Future<void> _answer(SupportInboxItem item) async {
    final sent = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _AnswerSheet(item: item, repository: _repository),
    );
    if (sent != true || !mounted) return;
    await _load();
    if (!mounted) return;
    TopNotice.of(context).showSnackBar(
      const SnackBar(
        content: Text('تم. يجد صاحب الطلب آخر رد في «طلبات الدعم».'),
        backgroundColor: AppColors.success,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: AppColors.backgroundLight,
    appBar: AppBar(
      backgroundColor: AppColors.backgroundLight,
      title: const Text('صندوق الدعم'),
    ),
    body: RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        children: [
          SegmentedPills<bool>(
            options: const [(false, 'المفتوحة'), (true, 'المغلقة')],
            selected: _closed,
            onSelected: (value) {
              if (value == _closed) return;
              setState(() {
                _closed = value;
                _loading = true;
                _error = null;
                _items = const [];
              });
              _load();
            },
          ),
          const SizedBox(height: 14),
          if (_loading)
            const Padding(
              padding: EdgeInsets.all(32),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_error != null) ...[
            Text(_error!, textAlign: TextAlign.center),
            const SizedBox(height: 8),
            Center(
              child: OutlinedButton(
                onPressed: _load,
                child: const Text('إعادة المحاولة'),
              ),
            ),
          ] else if (_items.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 48),
              child: Text(
                _closed ? 'لا توجد طلبات مغلقة.' : 'لا توجد طلبات مفتوحة.',
                textAlign: TextAlign.center,
                style: AppTypography.bodySmall(color: AppColors.textSecondary),
              ),
            )
          else
            for (final item in _items) _card(item),
        ],
      ),
    ),
  );

  Widget _card(SupportInboxItem item) {
    final phone = item.personPhone?.trim() ?? '';
    final name = item.personName?.trim() ?? '';
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.white,
        borderRadius: AppDecorations.roundedMedium,
        border: Border.all(color: AppColors.borderLight),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            name.isEmpty ? 'مستخدم' : name,
            style: AppTypography.titleSmall(color: AppColors.textPrimary),
          ),
          Text(
            [
              if (phone.isNotEmpty) '\u2066+$phone\u2069',
              DateFormat('yyyy/MM/dd - hh:mm a', 'ar').format(item.createdAt),
            ].join(' • '),
            style: AppTypography.caption(color: AppColors.textMuted),
          ),
          const SizedBox(height: 4),
          Text(
            '${item.kindLabel} • ${item.statusLabel}',
            style: AppTypography.caption(
              color: item.status == 'pending'
                  ? AppColors.warning
                  : AppColors.primary,
            ).copyWith(fontWeight: FontWeight.w500),
          ),
          const SizedBox(height: 8),
          SelectableText(
            item.message.isEmpty ? 'لم يكتب رسالة.' : item.message,
            style: AppTypography.bodySmall(color: AppColors.textPrimary),
          ),
          if (item.response?.trim().isNotEmpty == true) ...[
            const Divider(height: 20),
            Text(
              'رد الفريق',
              style: AppTypography.caption(color: AppColors.primary),
            ),
            SelectableText(
              item.response!,
              style: AppTypography.bodySmall(color: AppColors.textSecondary),
            ),
          ],
          if (item.isOpen) ...[
            const SizedBox(height: 10),
            FilledButton.icon(
              onPressed: () => _answer(item),
              icon: const Icon(Icons.reply_rounded),
              label: const Text('رد'),
            ),
          ],
        ],
      ),
    );
  }
}

class _AnswerSheet extends StatefulWidget {
  const _AnswerSheet({required this.item, required this.repository});
  final SupportInboxItem item;
  final SupportInboxRepository repository;

  @override
  State<_AnswerSheet> createState() => _AnswerSheetState();
}

class _AnswerSheetState extends State<_AnswerSheet> {
  final _text = TextEditingController();
  bool _close = true;
  bool _sending = false;
  String? _error;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  bool get _answered => widget.item.response?.trim().isNotEmpty == true;

  /// An answered request can be closed without writing anything more.
  bool get _closeOnly => _close && _answered && _text.text.trim().isEmpty;

  Future<void> _send() async {
    if (_text.text.trim().isEmpty && !_closeOnly) {
      setState(() => _error = 'اكتب الرد أولًا.');
      return;
    }
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      await widget.repository.answer(widget.item.id, _text.text, close: _close);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _sending = false;
        _error = SupportInboxRepository.errorText(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(
      20,
      0,
      20,
      20 + MediaQuery.viewInsetsOf(context).bottom,
    ),
    child: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'الرد على ${widget.item.personName?.trim().isNotEmpty == true ? widget.item.personName!.trim() : 'الطلب'}',
            style: AppTypography.titleMedium(color: AppColors.textPrimary),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _text,
            enabled: !_sending,
            onChanged: (_) => setState(() => _error = null),
            minLines: 3,
            maxLines: 7,
            maxLength: 2000,
            decoration: InputDecoration(
              labelText: 'نص الرد',
              alignLabelWithHint: true,
              errorText: _error,
              errorMaxLines: 3,
            ),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _close,
            onChanged: _sending ? null : (v) => setState(() => _close = v),
            title: const Text('إغلاق الطلب بعد الرد'),
            subtitle: const Text('أوقفه إن كنت تنتظر معلومات من صاحب الطلب.'),
          ),
          const SizedBox(height: 8),
          FilledButton.icon(
            onPressed: _sending ? null : _send,
            icon: const Icon(Icons.send_rounded),
            label: Text(
              _sending
                  ? 'جارٍ الإرسال…'
                  : _closeOnly
                  ? 'إغلاق دون رد جديد'
                  : 'إرسال الرد',
            ),
          ),
        ],
      ),
    ),
  );
}
