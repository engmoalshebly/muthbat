import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/config/supabase_config.dart';
import '../../core/database/app_database.dart';
import '../../core/security/cloud_session.dart';
import '../../core/services/cloud_error_text.dart';

/// What a store's customers think of it. The server sends none until three
/// customers rated it.
@immutable
class StoreRating {
  const StoreRating({required this.average, required this.count});

  static StoreRating? fromMap(Object? map) {
    if (map is! Map) return null;
    final average = map['average'], count = map['count'];
    if (average is! num || count is! num) return null;
    return StoreRating(average: average.toDouble(), count: count.toInt());
  }

  Map<String, Object> toMap() => {'average': average, 'count': count};

  final double average;
  final int count;

  /// «4.6 من 5 • 12 زبونًا»
  String get text {
    final rest = count % 100;
    final people = rest >= 3 && rest <= 10
        ? 'زبائن'
        : rest > 10
        ? 'زبونًا'
        : 'زبون';
    return '${average.toStringAsFixed(1)} من 5 • $count $people';
  }
}

/// Which side of the relation writes the rating.
enum RatingSide {
  merchant,
  customer;

  /// What this side rates, by the server's names.
  Map<String, String> items({required bool disputes}) => switch (this) {
    merchant => const {'payment': 'الالتزام بالسداد', 'conduct': 'حسن التعامل'},
    customer => {
      'accuracy': 'دقة الحساب',
      'conduct': 'حسن التعامل',
      if (disputes) 'dispute_response': 'سرعة الرد على الاعتراضات',
    },
  };
}

/// The rating this side wrote, and whether it may write one now.
class MyRating {
  const MyRating({
    this.refusal,
    this.asksDisputes = false,
    this.editableFrom,
    this.stars,
  });

  factory MyRating.fromMap(Map<String, dynamic> map) {
    final rating = map['rating'];
    return MyRating(
      refusal: map['refusal'] as String?,
      asksDisputes: map['asks_disputes'] == true,
      editableFrom: DateTime.tryParse(
        map['editable_from']?.toString() ?? '',
      )?.toLocal(),
      stars: rating is! Map
          ? null
          : {
              for (final item in const [
                'payment',
                'accuracy',
                'conduct',
                'dispute_response',
              ])
                if (rating[item] is num) item: (rating[item] as num).toInt(),
            },
    );
  }

  /// The server's code for why it can't be written now, or null.
  final String? refusal;
  final bool asksDisputes;

  /// Set while the day after an edit has not passed.
  final DateTime? editableFrom;

  /// Null when nothing is written.
  final Map<String, int>? stars;
}

class MyStoreRating {
  const MyStoreRating({
    this.rating,
    this.canReport = false,
    this.reported = false,
  });

  final StoreRating? rating;
  final bool canReport;
  final bool reported;
}

/// Ratings live on the server only: nothing is queued or kept on the phone.
class RatingsRepository {
  RatingsRepository({SupabaseClient? client}) : _injected = client;

  final SupabaseClient? _injected;

  Future<dynamic> _call(String name, Map<String, Object?> params) async {
    if (_injected == null && !SupabaseConfig.cloudReady) {
      throw CloudSessionRequired();
    }
    await openCloudSession(injected: _injected != null);
    return (_injected ?? Supabase.instance.client)
        .rpc(name, params: params)
        .timeout(const Duration(seconds: 15));
  }

  static Future<String> _serverId(String id) async =>
      await AppDatabase.instance.getServerId(id) ?? id;

  static MyRating _mine(Object? data) =>
      MyRating.fromMap(Map<String, dynamic>.from(data! as Map));

  Future<MyRating> mine(String businessCustomerId, RatingSide side) async =>
      _mine(
        await _call('my_rating', {
          'p_business_customer_id': await _serverId(businessCustomerId),
          'p_workspace': side.name,
        }),
      );

  Future<MyRating> save(
    String businessCustomerId,
    RatingSide side,
    Map<String, int> stars,
  ) async => _mine(
    await _call('save_rating', {
      'p_business_customer_id': await _serverId(businessCustomerId),
      'p_workspace': side.name,
      'p_conduct': stars['conduct'],
      'p_payment': stars['payment'],
      'p_accuracy': stars['accuracy'],
      'p_dispute_response': stars['dispute_response'],
    }),
  );

  Future<MyRating> delete(String businessCustomerId, RatingSide side) async =>
      _mine(
        await _call('delete_rating', {
          'p_business_customer_id': await _serverId(businessCustomerId),
          'p_workspace': side.name,
        }),
      );

  Future<MyStoreRating> store(String businessId) async {
    final data =
        await _call('my_store_rating', {
              'p_business_id': await _serverId(businessId),
            })
            as Map;
    return MyStoreRating(
      rating: StoreRating.fromMap(data['rating']),
      canReport: data['can_report'] == true,
      reported: data['reported'] == true,
    );
  }

  Future<void> reportStore(String businessId, String message) async => _call(
    'report_store_rating',
    {'p_business_id': await _serverId(businessId), 'p_message': message.trim()},
  );

  static const refusals = {
    'rating_too_early': 'يمكنك التقييم بعد 3 عمليات و14 يومًا من التعامل.',
    'rating_not_informed': 'لا يمكن تقييم هذا الزبون بعد.',
    'rating_not_linked': 'التقييم متاح ما دام الحساب مربوطًا.',
    'rating_own_store': 'لا يمكن تقييم متجر تعمل فيه أو تملكه.',
  };

  static String errorText(Object e) => cloudErrorText(
    e is CloudSessionRequired
        ? const FormatException('session')
        : isNetworkError(e)
        ? const FormatException('Connection')
        : e,
    known: const {
      ...refusals,
      'rating_edited_today':
          'يمكن تعديل التقييم مرة واحدة كل 24 ساعة. حاول لاحقًا.',
      'rating_incomplete': 'اختر النجوم لكل البنود.',
      'rating_not_shown': 'لا يظهر متوسط لمتجرك الآن.',
      'already_reported': 'اعتراضك السابق قيد المراجعة.',
      'daily_limit': 'بلغت حد الاعتراضات اليومي. حاول غدًا.',
      'message_required': 'اكتب من 5 إلى 2000 حرف.',
      'FormatException: session': 'سجّل الدخول من جديد لإكمال التقييم.',
    },
  );
}

final ratingsRepositoryProvider = Provider((_) => RatingsRepository());
