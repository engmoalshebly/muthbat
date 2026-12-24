import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/database/app_database.dart';
import '../../../core/database/saved_pages.dart';
import '../../../core/security/cloud_session.dart';
import '../../../core/services/cloud_error_text.dart';

/// The roles an owner can give, with what each one may do.
enum StoreRole {
  cashier(
    'أمين صندوق',
    'يسجّل الديون والسداد ومصروفات الصندوق، ويضيف العملاء.',
    Icons.point_of_sale_outlined,
  ),
  accountant(
    'محاسب',
    'كل عمل أمين الصندوق، مع الخصم وعكس القيود والكشوف والمحاسبة والأرباح.',
    Icons.calculate_outlined,
  ),
  admin(
    'مدير',
    'كل عمل المحاسب، مع بيانات المتجر والعملات وطلبات العملاء.',
    Icons.manage_accounts_outlined,
  );

  const StoreRole(this.label, this.about, this.icon);
  final String label, about;
  final IconData icon;

  static String labelOf(String? code) =>
      values.where((r) => r.name == code).firstOrNull?.label ?? 'عضو فريق';
}

class StoreMember {
  const StoreMember({
    required this.userId,
    required this.name,
    required this.role,
    required this.suspended,
    this.phone,
  });

  final String userId, name, role;
  final String? phone;
  final bool suspended;
}

class StoreInvite {
  const StoreInvite({
    required this.id,
    required this.name,
    required this.role,
    required this.expiresAt,
    this.phone,
  });

  final String id;

  /// The invited person for the owner; the store for the invited person.
  final String name;
  final String role;
  final String? phone;
  final DateTime? expiresAt;
}

class StoreTeam {
  const StoreTeam(this.members, this.invites);

  factory StoreTeam.fromMap(Map<String, dynamic> map) => StoreTeam(
    [
      for (final m in SavedPages.rows(map['members']))
        StoreMember(
          userId: m['user_id'] as String,
          name: (m['name'] as String?)?.trim() ?? '',
          role: m['role'] as String,
          suspended: m['status'] == 'suspended',
          phone: m['phone'] as String?,
        ),
    ],
    [
      for (final i in SavedPages.rows(map['invites']))
        StoreInvite(
          id: i['id'] as String,
          name: (i['name'] as String?)?.trim() ?? '',
          role: i['role'] as String,
          phone: i['phone'] as String?,
          expiresAt: DateTime.tryParse('${i['expires_at']}')?.toLocal(),
        ),
    ],
  );

  final List<StoreMember> members;
  final List<StoreInvite> invites;
}

/// The people who work in a store. The server decides every change; only the
/// last list read is kept on the device.
class StoreTeamRepository {
  StoreTeamRepository({SupabaseClient? client}) : _injected = client;

  final SupabaseClient? _injected;
  static const _timeout = Duration(seconds: 15);

  SupabaseClient get _client => _injected ?? Supabase.instance.client;

  /// Owners manage the team, and only once the store is on the server.
  static bool isOnServer(String businessId) =>
      businessId.isNotEmpty && !businessId.startsWith('biz-');

  Future<String> serverId(String businessId) async =>
      await AppDatabase.instance.getServerId(businessId) ?? businessId;

  Future<T> _call<T>(String name, [Map<String, dynamic>? params]) async {
    await openCloudSession(injected: _injected != null);
    requireCloudSession(_client, AppDatabase.instance.accountId);
    return await _client.rpc(name, params: params).timeout(_timeout) as T;
  }

  Future<StoreTeam?> saved(String businessId) async {
    final page = await SavedPages.read('store_team:$businessId');
    return page == null ? null : StoreTeam.fromMap(page);
  }

  Future<StoreTeam> load(String businessId) async {
    final owner = AppDatabase.instance.accountId;
    final map = Map<String, dynamic>.from(
      await _call<Map<dynamic, dynamic>>('store_team', {
        'p_business_id': businessId,
      }),
    );
    await SavedPages.write(owner, 'store_team:$businessId', map);
    return StoreTeam.fromMap(map);
  }

  Future<void> invite(
    String businessId, {
    required String phone,
    required String name,
    required StoreRole role,
  }) => _call<Object?>('invite_store_member', {
    'p_business_id': businessId,
    'p_phone': phone,
    'p_name': name.trim(),
    'p_role': role.name,
  });

  Future<void> cancelInvite(String id) =>
      _call<Object?>('cancel_store_invite', {'p_invite_id': id});

  /// [status] is active, suspended or removed.
  Future<void> update(
    String businessId,
    StoreMember member, {
    String? role,
    String? status,
  }) => _call<Object?>('update_store_member', {
    'p_business_id': businessId,
    'p_user_id': member.userId,
    'p_role': role ?? member.role,
    'p_status': status ?? (member.suspended ? 'suspended' : 'active'),
  });

  /// Invitations sent to the signed-in person's own confirmed number.
  Future<List<StoreInvite>> myInvites() async => [
    for (final row in SavedPages.rows(
      await _call<List<dynamic>>('my_store_invites'),
    ))
      StoreInvite(
        id: row['id'] as String,
        name: row['store_name'] as String,
        role: row['role'] as String,
        expiresAt: DateTime.tryParse('${row['expires_at']}')?.toLocal(),
      ),
  ];

  Future<void> respond(String inviteId, {required bool accept}) =>
      _call<Object?>('respond_store_invite', {
        'p_invite_id': inviteId,
        'p_accept': accept,
      });
}

/// The app was updated before the server.
bool isTeamUnavailable(Object error) =>
    error is PostgrestException &&
    const {'PGRST202', '42883'}.contains(error.code);

String teamErrorText(Object error) {
  if (isTeamUnavailable(error)) {
    return 'هذه الميزة لم تُفعّل على الخادم بعد. حاول لاحقًا.';
  }
  if (error is PostgrestException && error.code == '42901') {
    return 'أرسلت دعوات كثيرة اليوم. حاول غدًا.';
  }
  return cloudErrorText(
    error,
    known: const {
      'own_phone': 'هذا رقمك أنت. أدخل رقم الموظف.',
      'invalid_phone': 'رقم الهاتف غير صحيح.',
      'invalid_name': 'أدخل اسمًا من حرفين إلى 80 حرفًا.',
      'invalid_role': 'اختر دورًا من القائمة.',
      'already_member': 'هذا الشخص يعمل في متجرك بالفعل.',
      'team_full': 'بلغ فريقك الحد الأقصى: 20 شخصًا مع الدعوات.',
      'invite_accepted': 'قُبلت هذه الدعوة، ويمكنك إزالة الموظف من القائمة.',
      'invite_expired': 'انتهت هذه الدعوة أو أُلغيت. اطلب دعوة جديدة.',
      'owns_a_store':
          'صاحب هذا الحساب يملك متجرًا، ولا يمكنه العمل في متجر آخر بالحساب نفسه.',
      'in_another_store':
          'صاحب هذا الحساب يعمل في متجر آخر، ويلزم أن يغادره أولًا.',
      'member_not_found':
          'لم يعد هذا الشخص في الفريق. أرسل له دعوة جديدة لإعادته.',
      'Owner permission required': 'إدارة الموظفين متاحة لمالك المتجر فقط.',
    },
  );
}
