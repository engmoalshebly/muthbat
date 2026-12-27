import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/config/supabase_config.dart';
import '../../../core/database/app_database.dart';
import '../../../core/database/saved_pages.dart';
import '../../../core/security/cloud_session.dart';
import '../../ratings/ratings_repository.dart';

String? _text(Object? value) {
  final text = value?.toString().trim();
  return text == null || text.isEmpty ? null : text;
}

/// What a linked customer lets the store see of their account.
class SharedCustomerProfile {
  const SharedCustomerProfile({this.accountName, this.city, this.avatarPath});

  factory SharedCustomerProfile.fromMap(Map<String, dynamic> map) =>
      SharedCustomerProfile(
        accountName: _text(map['account_name']),
        city: _text(map['city']),
        avatarPath: _text(map['avatar_path']),
      );

  final String? accountName;
  final String? city;
  final String? avatarPath;
}

/// A store as its linked customer sees it.
class StoreProfile {
  const StoreProfile({
    required this.name,
    this.businessType,
    this.city,
    this.address,
    this.contactPhone,
    this.logoPath,
    this.since,
    this.disputesWaitingStore = 0,
    this.disputesWaitingMe = 0,
    this.rating,
    this.hasRatings = false,
  });

  factory StoreProfile.fromMap(Map<String, dynamic> map) => StoreProfile(
    name: _text(map['name']) ?? '',
    businessType: _text(map['business_type']),
    city: _text(map['city']),
    address: _text(map['address']),
    contactPhone: _text(map['contact_phone']),
    logoPath: _text(map['logo_path']),
    since: DateTime.tryParse(map['since']?.toString() ?? ''),
    disputesWaitingStore: (map['disputes_waiting_store'] as num?)?.toInt() ?? 0,
    disputesWaitingMe: (map['disputes_waiting_me'] as num?)?.toInt() ?? 0,
    rating: StoreRating.fromMap(map['rating']),
    hasRatings: map.containsKey('rating'),
  );

  final String name;
  final String? businessType;
  final String? city;
  final String? address;
  final String? contactPhone;
  final String? logoPath;
  final DateTime? since;
  final int disputesWaitingStore;
  final int disputesWaitingMe;
  final StoreRating? rating;

  /// False for an answer saved before stores were rated.
  final bool hasRatings;
}

/// Reads both profiles. The last answer is kept in the account's encrypted
/// database for opening offline; it is erased as soon as the server says it
/// may no longer be shown. A lost connection erases nothing.
class ProfilesRepository {
  ProfilesRepository({SupabaseClient? client}) : _injected = client;

  final SupabaseClient? _injected;
  static const _timeout = Duration(seconds: 15);

  /// Customers' photos are never written to the store's phone: no copy may
  /// outlive the customer's permission.
  static final Map<String, Uint8List> _photos = {};
  static String? _photosOwner;

  /// Moves whenever a photo is dropped, so a download in progress is too.
  static int _dropped = 0;

  SupabaseClient get _client {
    final injected = _injected;
    if (injected != null) return injected;
    if (!SupabaseConfig.cloudReady) throw CloudSessionRequired();
    return Supabase.instance.client;
  }

  /// For reads whose refusal erases: without a session the server refuses
  /// everything, and that says nothing about permission.
  Future<SupabaseClient> _signedIn(String? owner) async {
    await openCloudSession(injected: _injected != null);
    final client = _client;
    requireCloudSession(client, owner);
    return client;
  }

  static String _customerKey(String id) => 'customer-profile:$id';
  static String _storeKey(String id) => 'store-profile:$id';

  Future<String> _serverId(String id) async =>
      await AppDatabase.instance.getServerId(id) ?? id;

  static bool _refused(Object e) =>
      e is PostgrestException && e.code == '42501';

  Future<SharedCustomerProfile?> savedCustomer(
    String businessCustomerId,
  ) async {
    final id = await _serverId(businessCustomerId);
    final page = await SavedPages.read(_customerKey(id));
    return page?['shared'] == true
        ? SharedCustomerProfile.fromMap(page!)
        : null;
  }

  /// Null when the customer shares nothing with this store. Throws when the
  /// server could not be asked.
  Future<SharedCustomerProfile?> fetchCustomer(
    String businessCustomerId,
  ) async {
    final owner = AppDatabase.instance.accountId;
    final id = await _serverId(businessCustomerId);
    // Added offline: the server does not know this customer yet.
    if (id.startsWith('cust-')) return null;
    final client = await _signedIn(owner);
    Map<String, dynamic> answer;
    try {
      answer = Map<String, dynamic>.from(
        await client
                .rpc(
                  'store_customer_profile',
                  params: {'p_business_customer_id': id},
                )
                .timeout(_timeout)
            as Map,
      );
    } catch (e) {
      if (!_refused(e)) rethrow;
      answer = const {'shared': false};
    }
    final shared = answer['shared'] == true;
    final before = await SavedPages.read(_customerKey(id));
    final oldPhoto = _text(before?['avatar_path']);
    if (oldPhoto != null && (!shared || oldPhoto != answer['avatar_path'])) {
      _photos.remove(oldPhoto);
      _dropped++;
    }
    await SavedPages.write(owner, _customerKey(id), shared ? answer : {});
    return shared ? SharedCustomerProfile.fromMap(answer) : null;
  }

  /// Null when it cannot be shown now; the page then shows the initial.
  Future<Uint8List?> customerPhoto(String avatarPath) async {
    final owner = AppDatabase.instance.accountId;
    if (owner == null) return null;
    if (_photosOwner != owner) {
      _photos.clear();
      _photosOwner = owner;
      _dropped++;
    }
    final kept = _photos[avatarPath];
    if (kept != null) return kept;
    final dropped = _dropped;
    try {
      final bytes = await _client.storage
          .from('avatars')
          .download(avatarPath)
          .timeout(_timeout);
      if (dropped != _dropped || AppDatabase.instance.accountId != owner) {
        return null;
      }
      return _photos[avatarPath] = bytes;
    } catch (e) {
      debugPrint('[Profiles] photo: ${e.runtimeType}');
      return null;
    }
  }

  Future<StoreProfile?> savedStore(String businessCustomerId) async {
    final id = await _serverId(businessCustomerId);
    final page = await SavedPages.read(_storeKey(id));
    return _text(page?['name']) == null ? null : StoreProfile.fromMap(page!);
  }

  Future<StoreProfile> fetchStore(String businessCustomerId) async {
    final owner = AppDatabase.instance.accountId;
    final id = await _serverId(businessCustomerId);
    final client = await _signedIn(owner);
    try {
      final answer = Map<String, dynamic>.from(
        await client
                .rpc(
                  'customer_store_profile',
                  params: {'p_business_customer_id': id},
                )
                .timeout(_timeout)
            as Map,
      );
      await SavedPages.write(owner, _storeKey(id), answer);
      return StoreProfile.fromMap(answer);
    } catch (e) {
      if (_refused(e)) await SavedPages.write(owner, _storeKey(id), {});
      rethrow;
    }
  }
}

final profilesRepositoryProvider = Provider((_) => ProfilesRepository());
