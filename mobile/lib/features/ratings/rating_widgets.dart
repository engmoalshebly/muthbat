import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;

import '../../app/theme/app_colors.dart';
import '../../app/theme/app_typography.dart';
import '../../core/formatting/date_display.dart';
import '../../core/sync/sync_engine.dart';
import '../../shared/widgets/form_sheet_components.dart';
import '../../shared/widgets/thread_components.dart';
import '../../shared/widgets/top_notice.dart';
import '../profiles/presentation/profile_parts.dart';
import 'ratings_repository.dart';

void _say(BuildContext context, String text, {bool failed = false}) =>
    TopNotice.of(context).showSnackBar(
      SnackBar(
        content: Text(text),
        backgroundColor: failed ? AppColors.error : AppColors.success,
      ),
    );

/// A store's average, or that there is none yet.
class StoreAverage extends StatelessWidget {
  const StoreAverage(this.rating, {super.key});

  final StoreRating? rating;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Icon(
        rating == null ? Icons.star_outline_rounded : Icons.star_rounded,
        size: 20,
        color: rating == null ? AppColors.textMuted : AppColors.accentGold,
      ),
      const SizedBox(width: 6),
      Flexible(
        child: Text(
          rating?.text ?? 'لا توجد تقييمات كافية بعد',
          style: AppTypography.bodySmall(
            color: rating == null
                ? AppColors.textSecondary
                : AppColors.textPrimary,
          ),
        ),
      ),
    ],
  );
}

/// The rating this side wrote about the other, on the other's profile. Draws
/// nothing until the server answered, and for whoever may not rate.
class RatingCard extends ConsumerStatefulWidget {
  const RatingCard({
    super.key,
    required this.businessCustomerId,
    required this.side,
    required this.name,
    this.refreshes = 0,
    this.awaitsLink = false,
  });

  final String businessCustomerId;
  final RatingSide side;

  /// Who is rated.
  final String name;

  /// Another number reads the rating again.
  final int refreshes;

  /// Whether a link may still come, so the card says that it waits for one.
  final bool awaitsLink;

  @override
  ConsumerState<RatingCard> createState() => _RatingCardState();
}

class _RatingCardState extends ConsumerState<RatingCard> {
  MyRating? _mine;
  bool _deleting = false;
  int _read = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(RatingCard old) {
    super.didUpdateWidget(old);
    if (old.refreshes != widget.refreshes) unawaited(_load());
  }

  Future<void> _load() async {
    final read = ++_read;
    try {
      final mine = await ref
          .read(ratingsRepositoryProvider)
          .mine(widget.businessCustomerId, widget.side);
      if (mounted && read == _read) setState(() => _mine = mine);
    } catch (e) {
      // Offline, an older server, or a member who may not rate.
      debugPrint('[Ratings] mine: ${e.runtimeType}');
      final refused = e is PostgrestException && e.code == '42501';
      if (refused && mounted && read == _read) setState(() => _mine = null);
    }
  }

  void _show(MyRating mine) {
    _read++;
    setState(() => _mine = mine);
  }

  Future<void> _rate(MyRating mine) async {
    final saved = await showModalBottomSheet<MyRating>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: AppColors.transparent,
      builder: (_) => _RatingSheet(
        businessCustomerId: widget.businessCustomerId,
        side: widget.side,
        name: widget.name,
        mine: mine,
      ),
    );
    if (saved == null || !mounted) return;
    _show(saved);
    _say(context, 'حُفظ تقييمك.');
  }

  Future<void> _delete() async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('حذف تقييمك؟'),
        content: const Text(
          'تُحذف النجوم ولا تدخل في أي متوسط. يمكنك التقييم من جديد لاحقًا.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('إلغاء'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            style: TextButton.styleFrom(foregroundColor: AppColors.debtRed),
            child: const Text('حذف'),
          ),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    setState(() => _deleting = true);
    try {
      final mine = await ref
          .read(ratingsRepositoryProvider)
          .delete(widget.businessCustomerId, widget.side);
      if (!mounted) return;
      _show(mine);
      _say(context, 'حُذف تقييمك.');
    } catch (e) {
      if (mounted) _say(context, RatingsRepository.errorText(e), failed: true);
    } finally {
      if (mounted) setState(() => _deleting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final mine = _mine;
    if (mine == null) return const SizedBox.shrink();
    final stars = mine.stars;
    final refusal = mine.refusal;
    final notLinked = refusal == 'rating_not_linked';
    // Nothing to say to someone who no longer can.
    if (stars == null && notLinked && !widget.awaitsLink) {
      return const SizedBox.shrink();
    }
    final waits = mine.editableFrom;
    final caption = AppTypography.caption(color: AppColors.textSecondary);
    return ProfileCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            widget.side == RatingSide.merchant
                ? 'تقييمك لهذا الزبون'
                : 'تقييمك لهذا المتجر',
            style: AppTypography.titleSmall(color: AppColors.textPrimary),
          ),
          const SizedBox(height: 6),
          if (stars != null)
            for (final item in widget.side.items(disputes: true).entries)
              if (stars[item.key] case final int count)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: SizedBox(
                    width: double.infinity,
                    child: Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      spacing: 12,
                      children: [
                        Text(
                          item.value,
                          style: AppTypography.bodySmall(
                            color: AppColors.textSecondary,
                          ),
                        ),
                        Semantics(
                          label: '$count من 5',
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (var i = 1; i <= 5; i++)
                                Icon(
                                  i <= count
                                      ? Icons.star_rounded
                                      : Icons.star_outline_rounded,
                                  size: 18,
                                  color: i <= count
                                      ? AppColors.accentGold
                                      : AppColors.textMuted,
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
          if (refusal != null)
            Text(
              notLinked && widget.awaitsLink
                  ? 'يتاح التقييم بعد أن يقبل الزبون طلب الربط.'
                  : refusal == 'rating_own_store' &&
                        widget.side == RatingSide.merchant
                  ? 'لا يُقيَّم مالك المتجر أو من يعمل فيه.'
                  : RatingsRepository.refusals[refusal] ??
                        'التقييم غير متاح الآن.',
              style: caption,
            )
          else if (waits != null)
            Text('يمكنك التعديل بعد ${formatDateTime(waits)}', style: caption),
          Wrap(
            spacing: 8,
            children: [
              if (refusal == null && waits == null)
                TextButton.icon(
                  onPressed: _deleting ? null : () => _rate(mine),
                  icon: const Icon(Icons.star_outline_rounded, size: 18),
                  label: Text(stars == null ? 'أضف تقييمك' : 'تعديل'),
                ),
              if (stars != null)
                TextButton(
                  onPressed: _deleting ? null : _delete,
                  style: TextButton.styleFrom(
                    foregroundColor: AppColors.debtRed,
                  ),
                  child: const Text('حذف'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _RatingSheet extends ConsumerStatefulWidget {
  const _RatingSheet({
    required this.businessCustomerId,
    required this.side,
    required this.name,
    required this.mine,
  });

  final String businessCustomerId;
  final RatingSide side;
  final String name;
  final MyRating mine;

  @override
  ConsumerState<_RatingSheet> createState() => _RatingSheetState();
}

class _RatingSheetState extends ConsumerState<_RatingSheet> {
  late final _items = widget.side.items(disputes: widget.mine.asksDisputes);
  late final _stars = <String, int>{
    for (final item in _items.keys) item: ?widget.mine.stars?[item],
  };
  bool _saving = false;
  String? _error;

  Future<void> _save() async {
    if (_stars.length < _items.length) {
      setState(() => _error = 'اختر النجوم لكل البنود.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final saved = await ref
          .read(ratingsRepositoryProvider)
          .save(widget.businessCustomerId, widget.side, _stars);
      if (mounted) Navigator.pop(context, saved);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = RatingsRepository.errorText(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => FormSheet(
    icon: Icons.star_outline_rounded,
    title: 'تقييم ${widget.name}',
    actions: [
      sheetPrimaryButton(
        label: 'حفظ التقييم',
        icon: Icons.check_rounded,
        busy: _saving,
        onPressed: _save,
      ),
      sheetSecondaryButton(
        label: 'إلغاء',
        onPressed: _saving ? null : () => Navigator.pop(context),
      ),
    ],
    children: [
      for (final item in _items.entries) ...[
        SheetSectionLabel(item.value),
        Wrap(
          children: [
            for (var i = 1; i <= 5; i++)
              IconButton(
                key: ValueKey('${item.key}-$i'),
                tooltip: '${item.value}: $i من 5',
                isSelected: (_stars[item.key] ?? 0) >= i,
                onPressed: _saving
                    ? null
                    : () => setState(() {
                        _stars[item.key] = i;
                        _error = null;
                      }),
                icon: const Icon(
                  Icons.star_outline_rounded,
                  size: 30,
                  color: AppColors.textMuted,
                ),
                selectedIcon: const Icon(
                  Icons.star_rounded,
                  size: 30,
                  color: AppColors.accentGold,
                ),
              ),
          ],
        ),
        const SizedBox(height: 12),
      ],
      FormNote(
        icon: Icons.lock_outline_rounded,
        text: widget.side == RatingSide.merchant
            ? 'لا يرى الزبون تقييمك. قد يدخل في متوسط لا يذكر اسم متجرك، إذا وافق الزبون على مشاركته.'
            : 'لا يرى المتجر تقييمك، ويدخل في متوسطه العام.',
      ),
      if (_error != null) ...[
        const SizedBox(height: 10),
        Text(_error!, style: AppTypography.bodySmall(color: AppColors.error)),
      ],
    ],
  );
}

/// The store's own average in its settings, with the way to object to it.
class MyStoreRatingCard extends ConsumerStatefulWidget {
  const MyStoreRatingCard({
    super.key,
    required this.businessId,
    this.shown = true,
  });

  final String businessId;

  /// Whether its tab is the open one. Read again each time it opens.
  final bool shown;

  @override
  ConsumerState<MyStoreRatingCard> createState() => _MyStoreRatingCardState();
}

class _MyStoreRatingCardState extends ConsumerState<MyStoreRatingCard> {
  MyStoreRating? _store;
  bool _sending = false;
  int _read = 0;
  StreamSubscription<SyncProgress>? _sync;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
    // Back online, or the person's role changed.
    _sync = SyncEngine.instance.progressStream.listen((progress) {
      if (progress.state == SyncState.synced) unawaited(_load());
    });
  }

  @override
  void dispose() {
    _sync?.cancel();
    super.dispose();
  }

  @override
  void didUpdateWidget(MyStoreRatingCard old) {
    super.didUpdateWidget(old);
    if (old.businessId != widget.businessId) {
      _store = null;
      unawaited(_load());
    } else if (widget.shown && !old.shown) {
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    final id = widget.businessId;
    if (!widget.shown || id.isEmpty) return;
    final read = ++_read;
    try {
      final store = await ref.read(ratingsRepositoryProvider).store(id);
      if (mounted && read == _read) setState(() => _store = store);
    } catch (e) {
      debugPrint('[Ratings] store: ${e.runtimeType}');
    }
  }

  Future<void> _report() async {
    final text = await showThreadTextDialog(
      context,
      title: 'متوسط تقييمي غير عادل',
      subtitle:
          'يراجع فريق مُثبَت التقييمات، وقد يستبعد ما يخالف. لن نذكر لك من قيّم متجرك.',
      icon: Icons.flag_outlined,
      label: 'لماذا تراه غير عادل؟',
      confirmLabel: 'إرسال',
      minLength: 5,
      tooShortMessage: 'اكتب توضيحًا أوضح (5 أحرف على الأقل)',
    );
    if (text == null || !mounted) return;
    setState(() => _sending = true);
    String? error;
    try {
      await ref
          .read(ratingsRepositoryProvider)
          .reportStore(widget.businessId, text);
    } catch (e) {
      error = RatingsRepository.errorText(e);
    }
    if (!mounted) return;
    setState(() => _sending = false);
    _say(
      context,
      error ?? 'وصل اعتراضك. تجد الرد في «الدعم وطلبات الحساب».',
      failed: error != null,
    );
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final store = _store;
    if (store == null) return const SizedBox.shrink();
    return ProfileCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'تقييم زبائنك',
            style: AppTypography.titleSmall(color: AppColors.textPrimary),
          ),
          const SizedBox(height: 6),
          StoreAverage(store.rating),
          if (store.reported)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                'اعتراضك على المتوسط قيد المراجعة.',
                style: AppTypography.caption(color: AppColors.textSecondary),
              ),
            )
          else if (store.canReport && store.rating != null)
            TextButton(
              onPressed: _sending ? null : _report,
              child: const Text('متوسط تقييمي غير عادل'),
            ),
        ],
      ),
    );
  }
}
