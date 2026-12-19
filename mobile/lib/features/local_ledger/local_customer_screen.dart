import 'package:flutter/material.dart';
import 'package:flutter_contacts/flutter_contacts.dart';

import '../../app/theme/app_colors.dart';
import '../../app/theme/app_decorations.dart';
import '../../app/theme/app_icons.dart';
import '../../app/theme/app_scale.dart';
import '../../app/theme/app_typography.dart';
import '../../shared/widgets/top_notice.dart';
import 'local_ledger_store.dart';

/// Adds a customer to the device notebook.
///
/// It is the merchant workspace's "add customer" dialog: same layout,
/// fields and contacts picker. Returns the new customer's id.
class LocalCustomerScreen extends StatefulWidget {
  const LocalCustomerScreen({super.key, required this.store});
  final LocalLedgerStore store;

  static Future<String?> open(BuildContext context, LocalLedgerStore store) =>
      showDialog<String>(
        context: context,
        builder: (_) => LocalCustomerScreen(store: store),
      );

  @override
  State<LocalCustomerScreen> createState() => _LocalCustomerScreenState();
}

class _LocalCustomerScreenState extends State<LocalCustomerScreen> {
  final _formKey = GlobalKey<FormState>();
  final name = TextEditingController();
  final phone = TextEditingController();
  final description = TextEditingController();
  bool saving = false;
  bool pickingContact = false;
  String? error;

  @override
  void dispose() {
    name.dispose();
    phone.dispose();
    description.dispose();
    super.dispose();
  }

  void _notice(String message) => TopNotice.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: AppColors.error,
        behavior: SnackBarBehavior.floating,
        margin: const EdgeInsets.all(AppSpace.lg),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
        ),
      ),
    );

  Future<void> pickFromContacts() async {
    if (pickingContact) return;
    FocusScope.of(context).unfocus();
    setState(() => pickingContact = true);
    try {
      final permission = await FlutterContacts.permissions.request(
        PermissionType.read,
      );
      if (permission != PermissionStatus.granted) {
        if (mounted) {
          _notice(
            'لم يتم السماح بالوصول إلى جهات الاتصال. يمكنك إدخال الرقم يدويًا.',
          );
        }
        return;
      }
      final contact = await FlutterContacts.native.showPicker(
        properties: {ContactProperty.name, ContactProperty.phone},
      );
      if (!mounted || contact == null) return;
      final number = contact.phones
          .map((item) => item.number.trim())
          .firstWhere((item) => item.isNotEmpty, orElse: () => '');
      if (number.isEmpty) {
        _notice('جهة الاتصال المحددة لا تحتوي على رقم هاتف.');
        return;
      }
      setState(() {
        if (name.text.trim().isEmpty) {
          name.text = contact.displayName?.trim() ?? '';
        }
        phone.text = number;
        error = null;
      });
    } catch (_) {
      if (mounted) {
        _notice('تعذر فتح جهات الاتصال. يمكنك إدخال البيانات يدويًا.');
      }
    } finally {
      if (mounted) setState(() => pickingContact = false);
    }
  }

  Future<void> save() async {
    if (saving || !_formKey.currentState!.validate()) return;
    FocusScope.of(context).unfocus();
    setState(() {
      saving = true;
      error = null;
    });
    try {
      final id = await widget.store.addCustomer(
        name.text,
        phone: phone.text,
        description: description.text,
      );
      if (mounted) Navigator.pop(context, id);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        saving = false;
        error = e is FormatException
            ? e.message
            : e is StateError
            ? e.message.toString()
            : 'تعذر حفظ العميل. حاول مجددًا.';
      });
    }
  }

  InputDecoration _decoration({
    required String label,
    required IconData icon,
    String? hint,
    Widget? suffixIcon,
  }) {
    OutlineInputBorder border(Color color, [double width = 1]) =>
        OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
          borderSide: BorderSide(color: color, width: width),
        );
    return InputDecoration(
      isDense: true,
      labelText: label,
      hintText: hint,
      prefixIcon: Icon(icon, color: AppColors.textSecondary, size: 19),
      suffixIcon: suffixIcon,
      filled: true,
      fillColor: AppColors.backgroundLight,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      border: border(AppColors.borderLight),
      enabledBorder: border(AppColors.borderLight),
      focusedBorder: border(AppColors.primary, 1.4),
      errorBorder: border(AppColors.error),
      focusedErrorBorder: border(AppColors.error, 1.4),
    );
  }

  @override
  Widget build(BuildContext context) {
    final availableHeight =
        MediaQuery.of(context).size.height -
        MediaQuery.of(context).viewInsets.bottom;
    return PopScope(
      canPop: !saving,
      child: Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 28),
        backgroundColor: AppColors.transparent,
        elevation: 0,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 460,
            maxHeight: availableHeight * 0.86,
          ),
          child: Material(
            color: AppColors.white,
            borderRadius: BorderRadius.circular(AppDecorations.radiusLarge),
            clipBehavior: Clip.antiAlias,
            child: Form(
              key: _formKey,
              child: SingleChildScrollView(
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                padding: const EdgeInsets.fromLTRB(18, 8, 18, 18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        IconButton(
                          tooltip: 'إغلاق',
                          onPressed: saving
                              ? null
                              : () => Navigator.pop(context),
                          icon: const Icon(AppIcons.close),
                          color: AppColors.textSecondary,
                        ),
                        Expanded(
                          child: Text(
                            'إضافة عميل',
                            textAlign: TextAlign.center,
                            style: AppTypography.titleMedium(
                              color: AppColors.textPrimary,
                            ).copyWith(fontWeight: FontWeight.w700),
                          ),
                        ),
                        const SizedBox(width: 48),
                      ],
                    ),
                    Center(
                      child: Container(
                        width: 48,
                        height: 48,
                        decoration: BoxDecoration(
                          color: AppColors.primary.withValues(alpha: 0.10),
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(
                          AppIcons.customers,
                          color: AppColors.primary,
                          size: 22,
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      'أدخل البيانات الأساسية لفتح الحساب',
                      textAlign: TextAlign.center,
                      style: AppTypography.bodySmall(
                        color: AppColors.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 14),
                    TextFormField(
                      controller: name,
                      enabled: !saving,
                      autofocus: true,
                      maxLength: 120,
                      textInputAction: TextInputAction.next,
                      decoration: _decoration(
                        label: 'اسم العميل *',
                        hint: 'مثال: محمد عبدالله',
                        icon: AppIcons.singleCustomer,
                      ).copyWith(counterText: ''),
                      validator: (value) => (value ?? '').trim().length < 2
                          ? 'اسم العميل من حرفين على الأقل'
                          : null,
                    ),
                    const SizedBox(height: 14),
                    TextFormField(
                      controller: phone,
                      enabled: !saving,
                      keyboardType: TextInputType.phone,
                      textDirection: TextDirection.ltr,
                      textInputAction: TextInputAction.next,
                      decoration: _decoration(
                        label: 'رقم الهاتف *',
                        hint: '+967 7XX XXX XXX',
                        icon: AppIcons.phone,
                        suffixIcon: IconButton(
                          tooltip: 'اختيار من جهات الاتصال',
                          onPressed: pickingContact || saving
                              ? null
                              : pickFromContacts,
                          icon: pickingContact
                              ? const SizedBox(
                                  width: 18,
                                  height: 18,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(AppIcons.customers, size: 20),
                        ),
                      ),
                      validator: (value) => (value ?? '').trim().isEmpty
                          ? 'رقم هاتف العميل مطلوب'
                          : null,
                    ),
                    const SizedBox(height: 14),
                    TextFormField(
                      controller: description,
                      enabled: !saving,
                      maxLength: 500,
                      maxLines: 3,
                      minLines: 1,
                      textInputAction: TextInputAction.newline,
                      decoration: _decoration(
                        label: 'وصف العميل (اختياري)',
                        hint: 'أضف ملاحظة تساعدك على تذكر تفاصيل الحساب',
                        icon: AppIcons.receipt,
                      ).copyWith(counterText: ''),
                    ),
                    if (error != null) ...[
                      const SizedBox(height: 12),
                      Text(
                        error!,
                        style: AppTypography.bodySmall(color: AppColors.error),
                      ),
                    ],
                    const SizedBox(height: 16),
                    SizedBox(
                      height: 46,
                      child: FilledButton.icon(
                        onPressed: saving ? null : save,
                        icon: saving
                            ? const SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2.3,
                                  color: AppColors.white,
                                ),
                              )
                            : const Icon(AppIcons.check),
                        label: Text(
                          saving
                              ? 'جاري حفظ العميل...'
                              : 'حفظ العميل وفتح الحساب',
                        ),
                        style: FilledButton.styleFrom(
                          backgroundColor: AppColors.primary,
                          foregroundColor: AppColors.white,
                          disabledBackgroundColor: AppColors.primary.withValues(
                            alpha: 0.7,
                          ),
                          textStyle: const TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: AppTypeSize.body,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(
                              AppDecorations.radiusControl,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
