import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;

import 'package:muthbat/core/database/app_database.dart';
import 'package:muthbat/core/database/pending_settings.dart';
import 'package:muthbat/core/sync/settings_sync.dart';
import 'package:muthbat/app/theme/app_colors.dart';
import 'package:muthbat/app/theme/app_decorations.dart';
import 'package:muthbat/app/theme/app_typography.dart';
import 'package:muthbat/core/services/user_avatar_service.dart';
import 'package:muthbat/features/auth/presentation/controllers/auth_controller.dart';
import 'package:muthbat/shared/widgets/top_notice.dart';

/// تعديل الاسم المستقل لحساب العميل (أو الاسم الشخصي للتاجر)، المدينة، والصورة الشخصية.
class PersonalProfileSheet extends ConsumerStatefulWidget {
  const PersonalProfileSheet({
    super.key,
    required this.customerWorkspace,
  });

  final bool customerWorkspace;

  static Future<void> open(
    BuildContext context, {
    required bool customerWorkspace,
  }) => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => PersonalProfileSheet(customerWorkspace: customerWorkspace),
  );

  @override
  ConsumerState<PersonalProfileSheet> createState() =>
      _PersonalProfileSheetState();
}

class _PersonalProfileSheetState extends ConsumerState<PersonalProfileSheet> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _nameController;
  late final TextEditingController _cityController;
  bool _saving = false;
  bool _uploadingAvatar = false;
  String? _error;

  /// Changes saved earlier that the server refused later: (key, reason).
  List<(String, String)> _refusals = const [];

  @override
  void initState() {
    super.initState();
    final auth = ref.read(authControllerProvider);
    if (widget.customerWorkspace) {
      _nameController = TextEditingController(text: auth.effectiveCustomerName);
      _cityController = TextEditingController(
        text: (auth.customerCity ?? '').trim(),
      );
    } else {
      _nameController = TextEditingController(
        text: (auth.displayName ?? '').trim(),
      );
      _cityController = TextEditingController(text: (auth.city ?? '').trim());
    }
    _loadRefusals();
  }

  Future<void> _loadRefusals() async {
    final owner = AppDatabase.instance.accountId;
    if (owner == null) return;
    try {
      final found = [
        for (final key in const [
          SettingsSync.profileKey,
          SettingsSync.avatarKey,
        ])
          if ((await const PendingSettings().read(owner, key))?.error
              case final reason?)
            (key, reason),
      ];
      if (mounted) setState(() => _refusals = found);
    } catch (_) {
      // Read again the next time the sheet opens.
    }
  }

  Future<void> _dismissRefusal(String key) async {
    final owner = AppDatabase.instance.accountId;
    if (owner == null) return;
    await const PendingSettings().forget(owner, key);
    await _loadRefusals();
  }

  @override
  void dispose() {
    _nameController.dispose();
    _cityController.dispose();
    super.dispose();
  }

  Future<void> _pickAvatar() async {
    if (_uploadingAvatar || _saving) return;
    final picked = await ImagePicker().pickImage(
      source: ImageSource.gallery,
      maxWidth: 1024,
      imageQuality: 85,
    );
    if (picked == null || !mounted) return;
    setState(() {
      _uploadingAvatar = true;
      _error = null;
    });
    try {
      final bytes = await picked.readAsBytes();
      final ext = p.extension(picked.path).replaceAll('.', '');
      final err = await ref
          .read(authControllerProvider.notifier)
          .updateAvatar(bytes, ext);
      if (!mounted) return;
      if (err != null) {
        setState(() => _error = err);
      } else {
        TopNotice.of(context).showSnackBar(
          const SnackBar(
            content: Text('تم تحديث الصورة الشخصية'),
            backgroundColor: AppColors.success,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _uploadingAvatar = false);
    }
  }

  Future<void> _save() async {
    if (_saving || !_formKey.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    final notifier = ref.read(authControllerProvider.notifier);
    final err = widget.customerWorkspace
        ? await notifier.updateCustomerProfile(
            customerDisplayName: _nameController.text,
            customerCity: _cityController.text,
          )
        : await notifier.updateMerchantPersonalProfile(
            displayName: _nameController.text,
            city: _cityController.text,
          );
    if (!mounted) return;
    if (err != null) {
      setState(() {
        _saving = false;
        _error = err;
      });
      return;
    }
    Navigator.pop(context);
    TopNotice.of(context).showSnackBar(
      const SnackBar(
        content: Text('تم حفظ بيانات الملف الشخصي'),
        backgroundColor: AppColors.success,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final auth = ref.watch(authControllerProvider);
    final isCustomer = widget.customerWorkspace;
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Padding(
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
                  isCustomer ? 'ملف العميل الشخصي' : 'الملف الشخصي',
                  style: AppTypography.titleMedium(color: AppColors.textPrimary),
                ),
                const SizedBox(height: 6),
                if (isCustomer)
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: AppColors.primaryContainer,
                      borderRadius: BorderRadius.circular(
                        AppDecorations.radiusControl,
                      ),
                    ),
                    child: Text(
                      'اسمك ومدينتك كعميل مستقلان تمامًا عن اسمك في مساحة التاجر.',
                      style: AppTypography.caption(color: AppColors.primaryDark),
                    ),
                  ),
                for (final (key, reason) in _refusals)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(
                      Icons.info_outline_rounded,
                      color: AppColors.warningStrong,
                    ),
                    title: Text(
                      key == SettingsSync.avatarKey
                          ? 'لم تُقبل الصورة الأخيرة وعادت السابقة'
                          : 'لم يُقبل آخر تعديل وعادت بياناتك السابقة',
                    ),
                    subtitle: Text(reason),
                    trailing: TextButton(
                      onPressed: () => _dismissRefusal(key),
                      child: const Text('حسنًا'),
                    ),
                  ),
                const SizedBox(height: 14),
                Center(
                  child: Stack(
                    alignment: AlignmentDirectional.bottomEnd,
                    children: [
                      UserAvatarWidget(
                        userId: auth.userId,
                        avatarPath: auth.avatarPath,
                        radius: 36,
                        onTap: _pickAvatar,
                      ),
                      Container(
                        decoration: const BoxDecoration(
                          color: AppColors.primary,
                          shape: BoxShape.circle,
                        ),
                        child: IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: 'تغيير الصورة',
                          onPressed: _uploadingAvatar ? null : _pickAvatar,
                          icon: _uploadingAvatar
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: AppColors.white,
                                  ),
                                )
                              : const Icon(
                                  Icons.camera_alt_outlined,
                                  size: 16,
                                  color: AppColors.white,
                                ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                TextFormField(
                  controller: _nameController,
                  enabled: !_saving,
                  maxLength: 120,
                  decoration: InputDecoration(
                    labelText: isCustomer
                        ? 'الاسم في حساب العميل'
                        : 'الاسم الشخصي',
                    prefixIcon: const Icon(Icons.person_outline_rounded),
                    counterText: '',
                  ),
                  validator: (v) {
                    final t = (v ?? '').trim();
                    if (t.length < 2) return 'أدخل اسمًا من حرفين على الأقل';
                    return null;
                  },
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _cityController,
                  enabled: !_saving,
                  maxLength: 120,
                  decoration: const InputDecoration(
                    labelText: 'المدينة (اختياري)',
                    prefixIcon: Icon(Icons.location_city_outlined),
                    counterText: '',
                  ),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    _error!,
                    style: AppTypography.bodySmall(color: AppColors.error),
                  ),
                ],
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: _saving ? null : _save,
                  icon: _saving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: AppColors.white,
                          ),
                        )
                      : const Icon(Icons.save_outlined),
                  label: const Text('حفظ التعديلات'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
