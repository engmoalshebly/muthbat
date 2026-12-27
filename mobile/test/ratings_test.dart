import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:muthbat/app/theme/app_theme.dart';
import 'package:muthbat/app/theme/app_typography.dart';
import 'package:muthbat/features/customer/data/models/customer_summary_model.dart';
import 'package:muthbat/features/profiles/data/profiles_repository.dart';
import 'package:muthbat/features/ratings/rating_widgets.dart';
import 'package:muthbat/features/ratings/ratings_repository.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _Ratings extends RatingsRepository {
  MyRating? answer;
  MyStoreRating? ofStore;
  Object? failure, refused;
  Map<String, int>? sent;
  String? objection;
  bool deleted = false;

  @override
  Future<MyRating> mine(String id, RatingSide side) async => refused != null
      ? throw refused!
      : answer ?? (throw const SocketException('offline'));
  @override
  Future<MyRating> save(
    String id,
    RatingSide side,
    Map<String, int> stars,
  ) async {
    if (failure != null) throw failure!;
    sent = {...stars};
    return MyRating(stars: sent);
  }

  @override
  Future<MyRating> delete(String id, RatingSide side) async {
    deleted = true;
    return const MyRating();
  }

  @override
  Future<MyStoreRating> store(String businessId) async =>
      ofStore ?? (throw const SocketException('offline'));
  @override
  Future<void> reportStore(String businessId, String message) async {
    objection = message;
    ofStore = MyStoreRating(
      rating: ofStore?.rating,
      canReport: true,
      reported: true,
    );
  }
}

void main() {
  late _Ratings ratings;
  setUp(() => ratings = _Ratings());
  setUpAll(() async {
    final font = FontLoader(AppTypography.fontFamily);
    for (final name in ['Regular', 'Medium', 'Bold']) {
      font.addFont(rootBundle.load('assets/fonts/Tajawal-$name.ttf'));
    }
    await font.load();
    await initializeDateFormatting('ar');
  });

  Future<void> show(
    WidgetTester tester,
    Widget child, {
    Size size = const Size(400, 900),
    double textScale = 1,
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [ratingsRepositoryProvider.overrideWithValue(ratings)],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          builder: (context, page) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            child: Directionality(
              textDirection: TextDirection.rtl,
              child: page!,
            ),
          ),
          home: Scaffold(body: ListView(children: [child])),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Widget card(RatingSide side) =>
      RatingCard(businessCustomerId: 'c1', side: side, name: 'محمد');
  Future<void> star(WidgetTester tester, String item, int count) async {
    await tester.tap(find.byKey(ValueKey('$item-$count')));
    await tester.pump();
  }

  Future<void> noticeGone(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
  }

  testWidgets('the store gives stars for every item, then sees them', (
    tester,
  ) async {
    ratings.answer = const MyRating();
    await show(tester, card(RatingSide.merchant));
    await tester.tap(find.text('أضف تقييمك'));
    await tester.pumpAndSettle();
    expect(find.text('الالتزام بالسداد'), findsOneWidget);
    expect(find.text('دقة الحساب'), findsNothing);
    expect(find.textContaining('لا يرى الزبون تقييمك'), findsOneWidget);
    await star(tester, 'payment', 4);
    await tester.tap(find.text('حفظ التقييم'));
    await tester.pumpAndSettle();
    expect(find.text('اختر النجوم لكل البنود.'), findsOneWidget);
    expect(ratings.sent, isNull);
    await star(tester, 'conduct', 5);
    await tester.tap(find.text('حفظ التقييم'));
    await tester.pumpAndSettle();
    expect(ratings.sent, {'payment': 4, 'conduct': 5});
    expect(find.text('أضف تقييمك'), findsNothing);
    expect(find.bySemanticsLabel(RegExp('4 من 5')), findsOneWidget);
    await noticeGone(tester);
  });

  testWidgets('a customer is asked about disputes only after opening one', (
    tester,
  ) async {
    ratings.answer = const MyRating();
    await show(tester, card(RatingSide.customer));
    await tester.tap(find.text('أضف تقييمك'));
    await tester.pumpAndSettle();
    expect(find.text('سرعة الرد على الاعتراضات'), findsNothing);
    expect(find.textContaining('لا يرى المتجر تقييمك'), findsOneWidget);
    await tester.tap(find.text('إلغاء'));
    await tester.pumpAndSettle();

    // Rated before the dispute: the old stars are kept, the new item is not.
    ratings.answer = const MyRating(
      asksDisputes: true,
      stars: {'accuracy': 3, 'conduct': 4},
    );
    await tester.pumpWidget(const SizedBox());
    await show(tester, card(RatingSide.customer));
    await tester.tap(find.text('تعديل'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('حفظ التقييم'));
    await tester.pumpAndSettle();
    expect(find.text('اختر النجوم لكل البنود.'), findsOneWidget);
    await star(tester, 'dispute_response', 1);
    await tester.tap(find.text('حفظ التقييم'));
    await tester.pumpAndSettle();
    expect(ratings.sent, {'accuracy': 3, 'conduct': 4, 'dispute_response': 1});
    await noticeGone(tester);
  });

  testWidgets('before the conditions are met it says why', (tester) async {
    ratings.answer = const MyRating(refusal: 'rating_too_early');
    await show(tester, card(RatingSide.customer));
    expect(
      find.text('يمكنك التقييم بعد 3 عمليات و14 يومًا من التعامل.'),
      findsOneWidget,
    );
    expect(find.text('أضف تقييمك'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    ratings.answer = const MyRating(refusal: 'rating_not_informed');
    await show(tester, card(RatingSide.merchant));
    expect(find.text('لا يمكن تقييم هذا الزبون بعد.'), findsOneWidget);
  });

  testWidgets('nothing is drawn offline, or for whoever may not rate', (
    tester,
  ) async {
    await show(tester, card(RatingSide.merchant));
    expect(find.byType(Text), findsNothing);
    ratings.answer = const MyRating(refusal: 'rating_not_linked');
    await tester.pumpWidget(const SizedBox());
    await show(tester, card(RatingSide.customer));
    expect(find.byType(Text), findsNothing);
  });

  testWidgets('it says that it waits for the link, or is not for the owner', (
    tester,
  ) async {
    Widget waiting(int refreshes) => RatingCard(
      businessCustomerId: 'c1',
      side: RatingSide.merchant,
      name: 'محمد',
      refreshes: refreshes,
      awaitsLink: true,
    );
    ratings.answer = const MyRating(refusal: 'rating_not_linked');
    await show(tester, waiting(0));
    expect(
      find.text('يتاح التقييم بعد أن يقبل الزبون طلب الربط.'),
      findsOneWidget,
    );
    expect(find.text('أضف تقييمك'), findsNothing);
    ratings.answer = const MyRating(refusal: 'rating_own_store');
    await show(tester, waiting(1));
    expect(find.text('لا يُقيَّم مالك المتجر أو من يعمل فيه.'), findsOneWidget);
    ratings.answer = const MyRating();
    await show(tester, waiting(2));
    expect(find.text('أضف تقييمك'), findsOneWidget);
  });

  testWidgets('a rating may be deleted while its edit waits', (tester) async {
    ratings.answer = MyRating(
      stars: const {'payment': 2, 'conduct': 3},
      editableFrom: DateTime.now().add(const Duration(hours: 5)),
    );
    await show(tester, card(RatingSide.merchant));
    expect(find.text('تعديل'), findsNothing);
    expect(find.textContaining('يمكنك التعديل بعد'), findsOneWidget);
    await tester.tap(find.text('حذف'));
    await tester.pumpAndSettle();
    expect(ratings.deleted, isFalse);
    await tester.tap(find.widgetWithText(TextButton, 'حذف').last);
    await tester.pumpAndSettle();
    expect(ratings.deleted, isTrue);
    expect(find.text('أضف تقييمك'), findsOneWidget);
    await noticeGone(tester);
  });

  testWidgets('a lost connection keeps the stars in the open sheet', (
    tester,
  ) async {
    ratings
      ..answer = const MyRating()
      ..failure = const SocketException('offline');
    await show(tester, card(RatingSide.merchant));
    await tester.tap(find.text('أضف تقييمك'));
    await tester.pumpAndSettle();
    await star(tester, 'payment', 4);
    await star(tester, 'conduct', 4);
    await tester.tap(find.text('حفظ التقييم'));
    await tester.pumpAndSettle();
    expect(find.textContaining('تعذر الاتصال بالخادم'), findsOneWidget);
    ratings.failure = null;
    await tester.tap(find.text('حفظ التقييم'));
    await tester.pumpAndSettle();
    expect(ratings.sent, {'payment': 4, 'conduct': 4});
    await noticeGone(tester);
  });

  testWidgets('the store objects to its average once', (tester) async {
    ratings.ofStore = const MyStoreRating(
      rating: StoreRating(average: 4.6, count: 12),
      canReport: true,
    );
    await show(tester, const MyStoreRatingCard(businessId: 'b1'));
    expect(find.text('4.6 من 5 • 12 زبونًا'), findsOneWidget);
    await tester.tap(find.text('متوسط تقييمي غير عادل'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'لم يشتر مني أحد منهم');
    await tester.pump();
    await tester.tap(find.text('إرسال'));
    await tester.pumpAndSettle();
    expect(ratings.objection, 'لم يشتر مني أحد منهم');
    expect(find.text('متوسط تقييمي غير عادل'), findsNothing);
    expect(find.text('اعتراضك على المتوسط قيد المراجعة.'), findsOneWidget);
    await noticeGone(tester);
  });

  testWidgets('too few ratings, or a worker: no way to object', (tester) async {
    ratings.ofStore = const MyStoreRating(canReport: true);
    await show(tester, const MyStoreRatingCard(businessId: 'b1'));
    expect(find.text('لا توجد تقييمات كافية بعد'), findsOneWidget);
    expect(find.text('متوسط تقييمي غير عادل'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    ratings.ofStore = const MyStoreRating(
      rating: StoreRating(average: 5, count: 3),
    );
    await show(tester, const MyStoreRatingCard(businessId: 'b1'));
    expect(find.text('5.0 من 5 • 3 زبائن'), findsOneWidget);
    expect(find.text('متوسط تقييمي غير عادل'), findsNothing);
  });

  testWidgets('the average is read again when its tab opens', (tester) async {
    Widget card(bool shown) =>
        MyStoreRatingCard(businessId: 'b1', shown: shown);
    await show(tester, card(false));
    ratings.ofStore = const MyStoreRating();
    await show(tester, card(false));
    expect(find.text('تقييم زبائنك'), findsNothing);
    await show(tester, card(true));
    expect(find.text('لا توجد تقييمات كافية بعد'), findsOneWidget);
    ratings.ofStore = const MyStoreRating(
      rating: StoreRating(average: 4, count: 3),
    );
    await show(tester, card(false));
    await show(tester, card(true));
    expect(find.text('4.0 من 5 • 3 زبائن'), findsOneWidget);
  });

  testWidgets('whoever loses the role stops seeing the stars', (tester) async {
    Widget card(int refreshes) => RatingCard(
      businessCustomerId: 'c1',
      side: RatingSide.merchant,
      name: 'محمد',
      refreshes: refreshes,
    );
    ratings.answer = const MyRating(stars: {'payment': 2, 'conduct': 3});
    await show(tester, card(0));
    expect(find.text('الالتزام بالسداد'), findsOneWidget);
    // Losing the connection keeps them.
    ratings.answer = null;
    await show(tester, card(1));
    expect(find.text('الالتزام بالسداد'), findsOneWidget);
    ratings.refused = const PostgrestException(message: 'x', code: '42501');
    await show(tester, card(2));
    expect(find.byType(Text), findsNothing);
  });

  testWidgets('the largest text on a 320 wide phone does not overflow', (
    tester,
  ) async {
    ratings.answer = const MyRating(
      asksDisputes: true,
      stars: {'accuracy': 3, 'conduct': 4, 'dispute_response': 2},
    );
    await show(
      tester,
      card(RatingSide.customer),
      size: const Size(320, 640),
      textScale: 2,
    );
    await tester.tap(find.text('تعديل'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('accuracy-5')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('answers of the server are read as they are sent', () {
    final mine = MyRating.fromMap(
      jsonDecode(
            '{"refusal":null,"asks_disputes":true,"editable_from":"2026-12-28T10:00:00+00:00",'
            '"rating":{"conduct":4,"payment":null,"accuracy":3,"dispute_response":null,"updated_at":"2026-12-27"}}',
          )
          as Map<String, dynamic>,
    );
    expect(mine.stars, {'accuracy': 3, 'conduct': 4});
    expect(mine.asksDisputes, isTrue);
    expect(mine.editableFrom, DateTime.utc(2026, 12, 28, 10).toLocal());
    expect(StoreRating.fromMap(null), isNull);
    // Saved before stores were rated: says nothing instead of «too few».
    expect(StoreProfile.fromMap({'name': 'x'}).hasRatings, isFalse);
    final rated = StoreProfile.fromMap({
      'name': 'x',
      'rating': {'average': 4, 'count': 3},
    });
    expect(rated.rating?.average, 4.0);
  });

  test('a link request keeps the average on the phone', () {
    final request = CustomerLinkRequestModel.fromMap({
      'id': 'r1',
      'business_rating': {'average': 4.1, 'count': 103},
    });
    final kept = CustomerLinkRequestModel.fromMap(
      jsonDecode(jsonEncode(request.toMap())) as Map<String, dynamic>,
    );
    expect(kept.businessRating?.text, '4.1 من 5 • 103 زبائن');
    expect(CustomerLinkRequestModel.fromMap({'id': 'r'}).businessRating, null);
  });

  test('refusals of the server read in Arabic', () {
    String text(String code) => RatingsRepository.errorText(
      PostgrestException(message: code, code: '55000'),
    );
    expect(text('rating_edited_today'), contains('24 ساعة'));
    expect(text('rating_not_informed'), 'لا يمكن تقييم هذا الزبون بعد.');
    expect(text('already_reported'), 'اعتراضك السابق قيد المراجعة.');
  });
}
