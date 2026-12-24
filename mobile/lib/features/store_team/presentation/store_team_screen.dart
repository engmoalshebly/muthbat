import 'package:flutter/material.dart';
import 'package:intl/intl.dart' hide TextDirection;

import '../../../app/router/app_routes.dart';
import '../../../app/theme/app_colors.dart';
import '../../../core/security/cloud_session.dart';
import '../../../core/services/cloud_error_text.dart';
import '../../../shared/widgets/account_components.dart';
import '../../../shared/widgets/empty_state.dart';
import '../../../shared/widgets/form_sheet_components.dart';
import '../../../shared/widgets/offline_note.dart';
import '../../../shared/widgets/thread_components.dart';
import '../../../shared/widgets/top_notice.dart';
import '../../auth/presentation/validators/auth_validators.dart';
import '../../auth/presentation/widgets/country_code_picker.dart';
import '../data/store_team_repository.dart';

/// Isolated so a number keeps its order inside Arabic text.
String _ltr(String value) => '\u2066$value\u2069';

/// The owner's page for the people who work in the store.
class StoreTeamScreen extends StatefulWidget {
  const StoreTeamScreen({super.key, required this.businessId, this.repository});

  final String businessId;
  final StoreTeamRepository? repository;

  static Future<void> open(BuildContext context, String businessId) =>
      Navigator.of(context).push(
        AppRoutes.accountPage(
          builder: (_) => StoreTeamScreen(businessId: businessId),
        ),
      );

  @override
  State<StoreTeamScreen> createState() => _StoreTeamScreenState();
}

class _StoreTeamScreenState extends State<StoreTeamScreen> {
  late final _repository = widget.repository ?? StoreTeamRepository();
  late String _businessId = widget.businessId;
  StoreTeam? _team;
  Object? _error;
  bool _signIn = false;
  bool _busy = false;

  bool get _waiting => _error != null && isWaitingForConnection(_error!);

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    try {
      _businessId = await _repository.serverId(widget.businessId);
      if (!mounted) return;
      if (!StoreTeamRepository.isOnServer(_businessId)) {
        setState(() {});
        return;
      }
      final saved = await _repository.saved(_businessId);
      if (mounted && saved != null) setState(() => _team = saved);
    } catch (e) {
      debugPrint('[StoreTeam] saved copy: ${e.runtimeType}');
    }
    if (mounted) await _load();
  }

  Future<void> _load() async {
    try {
      final team = await _repository.load(_businessId);
      if (mounted) {
        setState(() {
          _team = team;
          _error = null;
        });
      }
    } catch (e) {
      final signIn = await needsSignIn(e);
      if (mounted) {
        setState(() {
          _error = e;
          _signIn = signIn;
        });
      }
    }
  }

  void _say(String text, {bool error = false}) =>
      TopNotice.of(context).showSnackBar(
        SnackBar(
          content: Text(text),
          backgroundColor: error ? AppColors.error : null,
        ),
      );

  /// Runs one change, then reads the team again whatever the outcome.
  Future<void> _change(Future<void> Function() step, String done) async {
    if (_busy || !await requireInternet(context) || !mounted) return;
    setState(() => _busy = true);
    Object? failure;
    try {
      await step();
    } catch (e) {
      failure = e;
    }
    if (!mounted) return;
    if (failure == null) {
      _say(done);
    } else if (isWaitingForConnection(failure)) {
      showConnectionWait(context, failure);
    } else {
      _say(teamErrorText(failure), error: true);
    }
    await _load();
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _invite() async {
    if (_busy || !await requireInternet(context) || !mounted) return;
    final sent = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.transparent,
      builder: (_) =>
          _InviteSheet(repository: _repository, businessId: _businessId),
    );
    if (sent != true || !mounted) return;
    _say('أُرسلت الدعوة. يقبلها الموظف من حسابه في التطبيق.');
    await _load();
  }

  Future<bool> _confirm(String title, String message, String action) async =>
      await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(title),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('رجوع'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: AppColors.error),
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(action),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _openMember(StoreMember member) async {
    final choice = await showModalBottomSheet<_MemberChoice>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.transparent,
      builder: (_) => _MemberSheet(member: member),
    );
    if (choice == null || !mounted) return;
    switch (choice.action) {
      case _MemberAction.role:
        await _change(
          () => _repository.update(_businessId, member, role: choice.role),
          'تغيّر دور ${member.name} إلى ${StoreRole.labelOf(choice.role)}.',
        );
      case _MemberAction.suspend:
        await _change(
          () => _repository.update(_businessId, member, status: 'suspended'),
          'أُوقف دخول ${member.name} إلى المتجر.',
        );
      case _MemberAction.resume:
        await _change(
          () => _repository.update(_businessId, member, status: 'active'),
          'عاد ${member.name} إلى العمل في المتجر.',
        );
      case _MemberAction.remove:
        final sure = await _confirm(
          'إزالة ${member.name}؟',
          'يفقد الوصول إلى المتجر، وتبقى العمليات التي سجّلها في الدفتر. '
              'لإعادته لاحقًا ترسل له دعوة جديدة.',
          'إزالة',
        );
        if (!sure || !mounted) return;
        await _change(
          () => _repository.update(_businessId, member, status: 'removed'),
          'أُزيل ${member.name} من الفريق.',
        );
    }
  }

  Future<void> _openInvite(StoreInvite invite) async {
    final sure = await _confirm(
      'إلغاء دعوة ${invite.name}؟',
      'لن يستطيع قبولها بعد ذلك، ويمكنك دعوته مرة أخرى.',
      'إلغاء الدعوة',
    );
    if (!sure || !mounted) return;
    await _change(
      () => _repository.cancelInvite(invite.id),
      'أُلغيت دعوة ${invite.name}.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final online = StoreTeamRepository.isOnServer(_businessId);
    return Scaffold(
      backgroundColor: AppColors.backgroundLight,
      appBar: AppBar(
        backgroundColor: AppColors.backgroundLight,
        foregroundColor: AppColors.textPrimary,
        title: const Text('الموظفون'),
      ),
      floatingActionButton: _team == null
          ? null
          : FloatingActionButton.extended(
              onPressed: _busy ? null : _invite,
              icon: const Icon(Icons.person_add_alt_1_outlined),
              label: const Text('دعوة موظف'),
            ),
      body: !online
          ? const OfflinePlaceholder(
              title: 'لم يصل متجرك إلى الخادم بعد',
              message: 'اتصل بالإنترنت حتى تكتمل مزامنة المتجر، ثم أضف موظفيك.',
            )
          : _team != null
          ? RefreshIndicator(onRefresh: _load, child: _list(_team!))
          : _error == null
          ? const Center(child: CircularProgressIndicator())
          : _waiting
          ? OfflinePlaceholder(onRefresh: _load, signIn: _signIn)
          : EmptyState(
              icon: Icons.groups_outlined,
              title: 'تعذر فتح قائمة الموظفين',
              subtitle: teamErrorText(_error!),
              action: TextButton(
                onPressed: _load,
                child: const Text('إعادة المحاولة'),
              ),
            ),
    );
  }

  Widget _list(StoreTeam team) => ListView(
    physics: const AlwaysScrollableScrollPhysics(),
    padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
    children: [
      if (_busy) const LinearProgressIndicator(),
      if (_waiting)
        OfflineNote(_signIn ? OfflineNote.signIn : OfflineNote.savedCopy),
      if (_error != null && !_waiting) ...[
        FormNote(
          icon: Icons.error_outline_rounded,
          color: AppColors.error,
          text: teamErrorText(_error!),
        ),
        const SizedBox(height: 12),
      ],
      if (team.members.isEmpty && team.invites.isEmpty)
        const EmptyState(
          icon: Icons.groups_outlined,
          title: 'لا يوجد موظفون بعد',
          subtitle:
              'ادعُ من يعمل معك برقم هاتفه، ويدخل المتجر من حسابه هو دون أن تعطيه كلمة مرورك.',
        ),
      AccountOptionGroup(
        title: 'الفريق',
        children: [
          for (final m in team.members)
            AccountOption(
              icon: Icons.person_outline_rounded,
              title: m.name.isEmpty ? 'موظف' : m.name,
              subtitle: [
                StoreRole.labelOf(m.role),
                if (m.phone != null) _ltr(m.phone!),
              ].join(' • '),
              badge: m.suspended
                  ? const StatusPill('موقوف', color: AppColors.warning)
                  : null,
              onTap: _busy ? null : () => _openMember(m),
            ),
        ],
      ),
      AccountOptionGroup(
        title: 'دعوات بانتظار الرد',
        note: 'تنتهي الدعوة بعد سبعة أيام من إرسالها. اضغط عليها لإلغائها.',
        children: [
          for (final i in team.invites)
            AccountOption(
              icon: Icons.mail_outline_rounded,
              title: i.name,
              subtitle: [
                StoreRole.labelOf(i.role),
                if (i.phone != null) _ltr(i.phone!),
                if (i.expiresAt != null)
                  'حتى ${_ltr(DateFormat('yyyy/MM/dd').format(i.expiresAt!))}',
              ].join(' • '),
              onTap: _busy ? null : () => _openInvite(i),
            ),
        ],
      ),
    ],
  );
}

List<Widget> _roleCards(
  StoreRole selected,
  ValueChanged<StoreRole>? onSelected,
) => [
  for (final role in StoreRole.values) ...[
    ChoiceCard(
      title: role.label,
      subtitle: role.about,
      icon: role.icon,
      color: AppColors.primary,
      selected: role == selected,
      onTap: onSelected == null ? null : () => onSelected(role),
    ),
    const SizedBox(height: 8),
  ],
];

class _InviteSheet extends StatefulWidget {
  const _InviteSheet({required this.repository, required this.businessId});
  final StoreTeamRepository repository;
  final String businessId;

  @override
  State<_InviteSheet> createState() => _InviteSheetState();
}

class _InviteSheetState extends State<_InviteSheet> {
  final _name = TextEditingController();
  final _phone = TextEditingController();
  CountryInfo _country = supportedCountries.first;
  StoreRole _role = StoreRole.cashier;
  String? _nameError, _phoneError, _error;
  bool _sending = false;

  @override
  void dispose() {
    _name.dispose();
    _phone.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    if (_sending) return;
    final name = _name.text.trim();
    setState(() {
      _error = null;
      _nameError = name.length < 2 ? 'أدخل اسم الموظف' : null;
      _phoneError = AuthValidators.phoneError(
        raw: _phone.text,
        dialCode: _country.dialCode,
      );
    });
    if (_nameError != null || _phoneError != null) return;
    setState(() => _sending = true);
    try {
      await widget.repository.invite(
        widget.businessId,
        phone: AuthValidators.normalizePhone(
          raw: _phone.text.trim(),
          dialCode: _country.dialCode,
        ),
        name: name,
        role: _role,
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _sending = false;
          _error = teamErrorText(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => FormSheet(
    title: 'دعوة موظف',
    subtitle: 'يدخل متجرك من حسابه هو، وتوقفه متى شئت',
    icon: Icons.person_add_alt_1_outlined,
    actions: [
      FilledButton(
        onPressed: _sending ? null : _send,
        child: Text(_sending ? 'جارٍ الإرسال…' : 'إرسال الدعوة'),
      ),
      OutlinedButton(
        onPressed: _sending ? null : () => Navigator.pop(context),
        child: const Text('إلغاء'),
      ),
    ],
    children: [
      if (_error != null) ...[
        FormNote(
          icon: Icons.error_outline_rounded,
          color: AppColors.error,
          text: _error!,
        ),
        const SizedBox(height: 12),
      ],
      TextField(
        key: const Key('invite-name'),
        controller: _name,
        enabled: !_sending,
        maxLength: 80,
        textInputAction: TextInputAction.next,
        decoration: InputDecoration(
          labelText: 'اسم الموظف',
          errorText: _nameError,
          counterText: '',
        ),
      ),
      const SizedBox(height: 12),
      TextField(
        key: const Key('invite-phone'),
        controller: _phone,
        enabled: !_sending,
        keyboardType: TextInputType.phone,
        textDirection: TextDirection.ltr,
        decoration: InputDecoration(
          labelText: 'رقم الهاتف الذي يسجّل به في مثبت',
          errorText: _phoneError,
          prefixIcon: CountryCodePickerButton(
            selectedCountry: _country,
            onSelected: (c) => setState(() => _country = c),
          ),
        ),
      ),
      const SizedBox(height: 14),
      const SheetSectionLabel('دوره في المتجر'),
      ..._roleCards(
        _role,
        _sending ? null : (role) => setState(() => _role = role),
      ),
      const FormNote(
        text:
            'إن لم يكن لديه حساب، فلينشئ حساب زبون بهذا الرقم. تظهر له الدعوة في «مساحاتي».',
      ),
    ],
  );
}

enum _MemberAction { role, suspend, resume, remove }

class _MemberChoice {
  const _MemberChoice(this.action, [this.role]);
  final _MemberAction action;
  final String? role;
}

class _MemberSheet extends StatefulWidget {
  const _MemberSheet({required this.member});
  final StoreMember member;

  @override
  State<_MemberSheet> createState() => _MemberSheetState();
}

class _MemberSheetState extends State<_MemberSheet> {
  late StoreRole _role = StoreRole.values.firstWhere(
    (r) => r.name == widget.member.role,
    orElse: () => StoreRole.cashier,
  );

  @override
  Widget build(BuildContext context) {
    final member = widget.member;
    void done(_MemberAction action, [String? role]) =>
        Navigator.pop(context, _MemberChoice(action, role));
    return FormSheet(
      title: member.name.isEmpty ? 'موظف' : member.name,
      subtitle: member.phone == null ? null : _ltr(member.phone!),
      icon: Icons.person_outline_rounded,
      actions: [
        FilledButton(
          onPressed: _role.name == member.role
              ? null
              : () => done(_MemberAction.role, _role.name),
          child: const Text('حفظ الدور'),
        ),
        OutlinedButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('إغلاق'),
        ),
      ],
      children: [
        ..._roleCards(_role, (role) => setState(() => _role = role)),
        const SizedBox(height: 6),
        AccountOptionGroup(
          children: [
            if (member.suspended)
              AccountOption(
                icon: Icons.play_circle_outline_rounded,
                title: 'إعادة إلى العمل',
                subtitle: 'يدخل المتجر من جديد بالدور نفسه',
                onTap: () => done(_MemberAction.resume),
              )
            else
              AccountOption(
                icon: Icons.pause_circle_outline_rounded,
                title: 'إيقاف مؤقت',
                subtitle: 'يفقد الوصول حتى تعيده أنت',
                onTap: () => done(_MemberAction.suspend),
              ),
            AccountOption(
              icon: Icons.person_remove_outlined,
              title: 'إزالة من الفريق',
              subtitle: 'لا يعود إلا بدعوة جديدة',
              destructive: true,
              onTap: () => done(_MemberAction.remove),
            ),
          ],
        ),
      ],
    );
  }
}
