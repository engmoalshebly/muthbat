import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/features/profiles/data/profiles_repository.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'profiles_support.dart';

const _bc = 'f7200000-0000-0000-0000-0000000000b1';
const _photo = 'f7200000-0000-0000-0000-0000000000c1/avatar-1.jpg';
const _shared = {
  'shared': true,
  'account_name': 'محمد صالح',
  'city': 'صنعاء',
  'avatar_path': _photo,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final server = ProfilesServer();
  late ProfilesRepository repository;

  setUpAll(server.start);
  setUp(() async {
    await AppDatabase.instance.bindAccount(profilesUser);
    repository = ProfilesRepository(client: server.client);
    server.answer = (_) async => ProfilesServer.reply({'shared': false});
    await repository.fetchCustomer(_bc);
    server.calls.clear();
  });

  /// Photos come back as bytes; everything else as [profile].
  void answerWith(Object? profile) =>
      server.answer = (request) async => request.url.path.contains('/storage/')
      ? http.Response.bytes([1, 2, 3], 200)
      : ProfilesServer.reply(profile);

  test('a shared profile is read and kept', () async {
    answerWith(_shared);
    final fetched = await repository.fetchCustomer(_bc);
    expect(fetched?.accountName, 'محمد صالح');
    expect(jsonDecode(server.calls.single.body), {
      'p_business_customer_id': _bc,
    });
    final saved = await repository.savedCustomer(_bc);
    expect((saved?.city, saved?.avatarPath), ('صنعاء', _photo));
  });

  test('withdrawn permission removes the saved name and city', () async {
    answerWith(_shared);
    await repository.fetchCustomer(_bc);
    answerWith({'shared': false});
    expect(await repository.fetchCustomer(_bc), isNull);
    expect(await repository.savedCustomer(_bc), isNull);
  });

  test('a refused read removes them too', () async {
    answerWith(_shared);
    await repository.fetchCustomer(_bc);
    server.answer = (_) async => ProfilesServer.refused();
    expect(await repository.fetchCustomer(_bc), isNull);
    expect(await repository.savedCustomer(_bc), isNull);
  });

  test('the photo is downloaded once, then comes from memory', () async {
    answerWith(_shared);
    await repository.fetchCustomer(_bc);
    server.calls.clear();
    expect(await repository.customerPhoto(_photo), [1, 2, 3]);
    expect(await repository.customerPhoto(_photo), [1, 2, 3]);
    expect(server.calls, hasLength(1));
  });

  test('withdrawn permission drops the photo from memory', () async {
    answerWith(_shared);
    await repository.fetchCustomer(_bc);
    await repository.customerPhoto(_photo);
    answerWith({'shared': false});
    await repository.fetchCustomer(_bc);
    server.answer = (_) async => ProfilesServer.reply({'error': 'x'}, 400);
    expect(await repository.customerPhoto(_photo), isNull);
  });

  test('a photo still on its way when permission ends is not kept', () async {
    answerWith(_shared);
    await repository.fetchCustomer(_bc);
    server.answer = (request) async {
      if (!request.url.path.contains('/storage/')) {
        return ProfilesServer.reply({'shared': false});
      }
      await repository.fetchCustomer(_bc);
      return http.Response.bytes([1, 2, 3], 200);
    };
    expect(await repository.customerPhoto(_photo), isNull);
  });

  test('no connection keeps the saved profile', () async {
    answerWith(_shared);
    await repository.fetchCustomer(_bc);
    server.answer = (_) async => throw const SocketException('offline');
    await expectLater(repository.fetchCustomer(_bc), throwsA(anything));
    expect((await repository.savedCustomer(_bc))?.city, 'صنعاء');
  });

  test('a session that ended is not a withdrawal: saved pages stay', () async {
    answerWith(_shared);
    await repository.fetchCustomer(_bc);
    answerWith({'name': 'بقالة', 'city': 'صنعاء'});
    await repository.fetchStore(_bc);
    server.calls.clear();
    // Without a session the server refuses everything with 42501.
    server.answer = (_) async => ProfilesServer.refused();
    final signedOut = ProfilesRepository(client: server.signedOut);
    await expectLater(signedOut.fetchCustomer(_bc), throwsStateError);
    await expectLater(signedOut.fetchStore(_bc), throwsStateError);
    expect(server.calls, isEmpty);
    expect((await repository.savedCustomer(_bc))?.city, 'صنعاء');
    expect((await repository.savedStore(_bc))?.city, 'صنعاء');
  });

  test('another account on the phone does not see it', () async {
    answerWith(_shared);
    await repository.fetchCustomer(_bc);
    await repository.customerPhoto(_photo);
    await AppDatabase.instance.bindAccount(
      'f7200000-0000-0000-0000-000000000002',
    );
    expect(await repository.savedCustomer(_bc), isNull);
    server.answer = (_) async => ProfilesServer.reply({'error': 'x'}, 400);
    expect(await repository.customerPhoto(_photo), isNull);
  });

  test('a customer not sent to the server yet makes no request', () async {
    expect(await repository.fetchCustomer('cust-123'), isNull);
    expect(server.calls, isEmpty);
  });

  test('a store profile is read, kept and blank fields are left out', () async {
    answerWith({
      'name': 'بقالة الأمانة',
      'business_type': 'groceries',
      'city': ' ',
      'address': null,
      'contact_phone': '777123456',
      'logo_path': '',
      'since': '2026-03-05T00:00:00+00:00',
      'disputes_waiting_store': 1,
      'disputes_waiting_me': 2,
    });
    await repository.fetchStore(_bc);
    final saved = (await repository.savedStore(_bc))!;
    expect((saved.name, saved.contactPhone), ('بقالة الأمانة', '777123456'));
    expect((saved.city, saved.address, saved.logoPath), (null, null, null));
    expect(saved.since?.toUtc(), DateTime.utc(2026, 3, 5));
    expect((saved.disputesWaitingStore, saved.disputesWaitingMe), (1, 2));
  });

  test('losing the link (42501) removes the saved store profile', () async {
    answerWith({'name': 'بقالة'});
    await repository.fetchStore(_bc);
    server.answer = (_) async => ProfilesServer.refused();
    await expectLater(
      repository.fetchStore(_bc),
      throwsA(isA<PostgrestException>()),
    );
    expect(await repository.savedStore(_bc), isNull);
  });
}
