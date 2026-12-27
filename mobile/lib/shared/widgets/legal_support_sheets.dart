import 'package:flutter/material.dart';
import 'package:muthbat/shared/widgets/top_notice.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/router/app_routes.dart';
import '../../app/theme/app_colors.dart';
import '../../app/theme/app_decorations.dart';
import '../../app/theme/app_scale.dart';
import '../../app/theme/app_typography.dart';
import '../../core/config/legal_support_config.dart';
import '../../core/config/supabase_config.dart';
import '../../features/assistant/data/assistant_channel.dart';
import '../../features/assistant/presentation/assistant_view.dart';
import '../../features/support/presentation/account_services_screen.dart';
import 'offline_note.dart';
import 'account_components.dart';

bool _hasActiveCloudUser() {
  if (!SupabaseConfig.cloudReady) return false;
  try {
    return Supabase.instance.client.auth.currentUser != null;
  } catch (_) {
    return false;
  }
}

class _LegalSection {
  const _LegalSection(this.heading, this.body);
  final String heading;
  final String body;
}

const List<_LegalSection> _privacySections = [
  _LegalSection(
    '1. البيانات التي يجمعها التطبيق',
    'يجمع مُثبَت الاسم الظاهر ورقم الهاتف للتحقق عبر واتساب وتسجيل الدخول وربط القيود بين التاجر والعميل، إضافة إلى القيود المالية والمرفقات الاختيارية ومعرّف إشعارات الجهاز (FCM) عند استخدام الحساب السحابي.\n'
        'إذا وافقت، ترى المتاجر المربوطة بحسابك اسمك وصورتك ومدينتك. يمكنك إيقاف ذلك في أي وقت من الإعدادات، ولا يؤثر الرفض في استخدامك للتطبيق. ويرى الزبون المربوط بمتجرك اسم المتجر ونشاطه ومدينته وعنوانه ورقم تواصله وشعاره.\n'
        'يقيّم المتجر زبائنه المربوطين في الالتزام بالسداد وحسن التعامل، ويقيّم الزبون المتجر في دقة الحساب وحسن التعامل والرد على الاعتراضات. لا يرى أحد تقييمًا فرديًا كُتب عنه. يظهر متوسط المتجر وعدد مقيّميه للمتجر ولزبائنه المربوطين ولمن وصله طلب ربط منه، بعد ثلاثة مقيّمين على الأقل. لا يظهر متوسط الزبون لأحد.\n'
        'يطّلع مالك المنصة وموظف الدعم على التقييمات الفردية وأصحابها فقط لمراجعة اعتراض مفتوح على متوسط، ويُسجَّل كل اطلاع. يمكنك تعديل تقييمك أو حذفه، ويُحذف ما كتبته وما كُتب عنك مع حذف حسابك. أما ما كتبته باسم متجر يملكه غيرك فيبقى للمتجر دون اسمك.',
  ),
  _LegalSection(
    '2. الدفتر المحلي المستقل',
    'عند العمل دون حساب، تُحفظ دفاترك على جهازك في قاعدة بيانات مشفرة بـ SQLCipher ولا تُرفع إلى الخادم إلا بطلب صريح منك لنقل الدفتر إلى حساب سحابي أو تفعيل النسخ السحابي، أو عند تصدير نسخة احتياطية ومشاركتها باختيارك.\n'
        'إذا فعّلت «النسخ السحابي» بنفسك، تُرفع نسخة من دفاترك المحلية، وفيها أسماء العملاء وأرقامهم ومبالغهم، إلى خوادمنا وتُحفظ مشفّرة في حسابك. نحتفظ بآخر سبع نسخ لكل جهاز. يمكنك إيقاف النسخ أو حذف النسخ في أي وقت، وتُحذف كلها عند حذف حسابك.',
  ),
  _LegalSection(
    '3. صلاحيات الجهاز',
    '• جهات الاتصال: تُستخدم فقط عند ضغطك على «اختيار من جهات الاتصال» لاختيار عميل محدد.\n'
        '• الصور والكاميرا: لإرفاق إيصال أو شعار متجر عبر منتقي الصور النظامي فقط.\n'
        '• البصمة وقفل الجهاز: للتحقق محليًا ولا تغادر بياناتك الحيوية الجهاز.',
  ),
  _LegalSection(
    '4. المساعد «ثابت»',
    'المساعد اختياري ويجيب عن استخدام التطبيق. يتصل التطبيق عند فتحه بخدمة «داري» الخارجية برقم حسابك الداخلي، أو بمعرّف عشوائي إن لم تسجّل الدخول، ليكون المساعد جاهزًا. ما تكتبه له يُرسل إليها لتجهيز الرد. ويُرسل مع سؤالك اسمك في التطبيق، ومعه رقم هاتفك وصورتك إن كان حسابك حساب تاجر، ليعرفك فريق الدعم. لا نرسل ذلك قبل أول سؤال، ولا نرسل أرصدتك أو بيانات عملائك أبدًا. وقد تحتفظ «داري» بما وصلها.\n'
        'تُحفظ المحادثة مشفّرة على جهازك، ويحذفها منه زر الحذف أعلى المحادثة ولا يمسح ما وصل إلى «داري». عند حذف حسابك نطلب منها إزالة اسمك ورقمك وصورتك من ملفك لديها، أما نص المحادثة فقد يبقى.',
  ),
  _LegalSection(
    '5. حذف الحساب والاحتفاظ بالبيانات',
    'يمكنك حذف حسابك نهائيًا من الإعدادات أو عبر بوابة الويب؛ تُحذف بيانات الهوية والجلسات والأجهزة فورًا، بينما تبقى القيود المحاسبية غير قابلة للتعديل مفكوكة الارتباط بحسابك.',
  ),
];

const List<_LegalSection> _termsSections = [
  _LegalSection(
    '1. طبيعة المنصة',
    'منصة مُثبَت أداة تقنية لتوثيق وإدارة الديون والسداد وكشوف الحساب، وليست بنكًا أو مؤسسة مالية أو وسيط دفع.',
  ),
  _LegalSection(
    '2. مسؤولية المستخدم',
    'تتحمل وحدك دقة المبالغ والعملات والقيود المدخلة وحفظ كلمة المرور، والاحتفاظ بنسخ احتياطية مشفرة عند استخدام الدفتر المحلي المستقل.',
  ),
  _LegalSection(
    '3. ثبات السجل المحاسبي',
    'لا تُعدَّل القيود المالية المعتمدة أو تُحذف مباشرة؛ تُعالج الأخطاء عبر تسجيل قيد عكسي أو عبر نظام الاعتراضات والنزاعات.',
  ),
  _LegalSection(
    '4. الاستخدام المشروع',
    'يُحظر إساءة استخدام التحقق عبر الهاتف أو انتحال الهوية، ويحق للمنصة تقييد الوصول مؤقتًا لحماية الخدمة والمستخدمين.\n'
        'يكون التقييم صادقًا وعن تعامل فعلي، ويُحظر التقييم الوهمي أو الضغط على أحد لتغيير تقييمه. التقييم رأي صاحبه وليس حكمًا من المنصة، ولنا أن نستبعد من المتوسط ما يخالف ذلك.',
  ),
];

/// Opens an offline-readable Privacy Policy sheet with a web link option.
Future<void> openPrivacyPolicy(BuildContext context) {
  return _showLegalDocumentSheet(
    context,
    title: 'سياسة الخصوصية',
    subtitle: 'حماية بياناتك وصلاحيات التطبيق في مُثبَت',
    sections: _privacySections,
    webUrl: LegalSupportConfig.privacyPolicyUrl,
  );
}

/// Opens an offline-readable Terms of Use sheet with a web link option.
Future<void> openTermsOfUse(BuildContext context) {
  return _showLegalDocumentSheet(
    context,
    title: 'شروط الاستخدام',
    subtitle: 'ضوابط استخدام منصة مُثبَت والدفاتر المالية',
    sections: _termsSections,
    webUrl: LegalSupportConfig.termsOfUseUrl,
  );
}

/// Opens a compact picker between Privacy Policy and Terms of Use.
Future<void> openLegalAndPrivacySheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppColors.surfaceLight,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(
        top: Radius.circular(AppDecorations.radiusSheet),
      ),
    ),
    builder: (sheetContext) => Directionality(
      textDirection: TextDirection.rtl,
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _SheetHeader(
                title: 'الخصوصية والشروط',
                onClose: () => Navigator.pop(sheetContext),
              ),
              const SizedBox(height: 10),
              AccountOption(
                icon: Icons.privacy_tip_outlined,
                title: 'سياسة الخصوصية',
                subtitle: 'البيانات المجمعة، التشفير، وحذف الحساب',
                onTap: () {
                  Navigator.pop(sheetContext);
                  openPrivacyPolicy(context);
                },
              ),
              AccountOption(
                icon: Icons.description_outlined,
                title: 'شروط الاستخدام',
                subtitle: 'ضوابط التوثيق المحاسبي ومسؤوليات الاستخدام',
                onTap: () {
                  Navigator.pop(sheetContext);
                  openTermsOfUse(context);
                },
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// Opens the unified Support bottom sheet across all account roles.
Future<void> openSupportSheet(
  BuildContext context, {
  AssistantAudience audience = AssistantAudience.merchant,
}) {
  final values = LegalSupportConfig.current;

  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppColors.surfaceLight,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(
        top: Radius.circular(AppDecorations.radiusSheet),
      ),
    ),
    builder: (sheetContext) => Directionality(
      textDirection: TextDirection.rtl,
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _SheetHeader(
                title: 'التواصل مع الدعم',
                onClose: () => Navigator.pop(sheetContext),
              ),
              const SizedBox(height: 10),
              if (_hasActiveCloudUser()) ...[
                AccountOption(
                  icon: Icons.confirmation_number_outlined,
                  title: 'تذكرة دعم فني ومتابعة الرد',
                  subtitle: 'أرسل استفسارك وتابع رد فريق مُثبَت داخل التطبيق',
                  note: AccountOption.needsInternet,
                  onTap: () {
                    Navigator.pop(sheetContext);
                    AccountServicesScreen.open(context, kind: 'support');
                  },
                ),
                AccountOption(
                  icon: Icons.download_for_offline_outlined,
                  title: 'طلب تصدير بياناتي',
                  subtitle: 'احصل على نسخة من بياناتك وسجلاتك المحفوظة',
                  note: AccountOption.needsInternet,
                  onTap: () {
                    Navigator.pop(sheetContext);
                    AccountServicesScreen.open(context, kind: 'data_export');
                  },
                ),
              ],
              // The conversation belongs to an account; without one the page
              // would send the person to sign in and lose their place.
              if (assistantChannel != null && _hasActiveCloudUser())
                AccountOption(
                  icon: Icons.hub_outlined,
                  title: 'اسأل المساعد ثابت',
                  subtitle: 'مساعد آلي يشرح لك استخدام التطبيق',
                  note: AccountOption.needsInternet,
                  onTap: () {
                    Navigator.pop(sheetContext);
                    Navigator.pushNamed(
                      context,
                      AppRoutes.assistant,
                      arguments: audience,
                    );
                  },
                ),
              if (values.supportWhatsApp.isNotEmpty)
                AccountOption(
                  icon: Icons.chat_outlined,
                  title: 'مراسلة الدعم عبر واتساب',
                  subtitle: '+${values.supportWhatsApp}',
                  onTap: () async {
                    Navigator.pop(sheetContext);
                    await _launchExternal(
                      context,
                      Uri.parse('https://wa.me/${values.supportWhatsApp}'),
                      fallbackMessage: 'تعذر فتح واتساب الدعم حاليًا.',
                    );
                  },
                ),
              AccountOption(
                icon: Icons.email_outlined,
                title: 'مراسلة الدعم عبر البريد',
                subtitle: values.supportEmail,
                onTap: () async {
                  Navigator.pop(sheetContext);
                  final uri = Uri(
                    scheme: 'mailto',
                    path: values.supportEmail,
                    queryParameters: const {'subject': 'دعم تطبيق مُثبَت'},
                  );
                  final opened = await _tryLaunchExternal(uri);
                  if (!opened && context.mounted) {
                    await Clipboard.setData(
                      ClipboardData(text: values.supportEmail),
                    );
                    if (context.mounted) {
                      TopNotice.of(context).showSnackBar(
                        const SnackBar(
                          content: Text(
                            'لا يوجد تطبيق بريد؛ تم نسخ بريد الدعم إلى الحافظة.',
                          ),
                        ),
                      );
                    }
                  }
                },
              ),
              AccountOption(
                icon: Icons.copy_rounded,
                title: 'نسخ بريد الدعم',
                subtitle: values.supportEmail,
                onTap: () async {
                  Navigator.pop(sheetContext);
                  await Clipboard.setData(
                    ClipboardData(text: values.supportEmail),
                  );
                  if (context.mounted) {
                    TopNotice.of(context).showSnackBar(
                      const SnackBar(content: Text('تم نسخ بريد الدعم')),
                    );
                  }
                },
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// Interactive checkbox with clickable Terms of Use and Privacy Policy links.
class TermsConsentCheckbox extends StatelessWidget {
  const TermsConsentCheckbox({
    super.key,
    required this.value,
    required this.onChanged,
    this.errorText,
  });

  final bool value;
  final ValueChanged<bool?>? onChanged;
  final String? errorText;

  @override
  Widget build(BuildContext context) {
    final disabled = onChanged == null;
    final linkStyle = AppTypography.caption(color: AppColors.primary).copyWith(
      fontWeight: FontWeight.w700,
      decoration: TextDecoration.underline,
    );
    final labelStyle = AppTypography.caption(color: AppColors.textSecondary);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Checkbox(
              value: value,
              onChanged: onChanged,
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                runSpacing: 2,
                children: [
                  GestureDetector(
                    onTap: disabled ? null : () => onChanged!(!value),
                    child: Text('أوافق على ', style: labelStyle),
                  ),
                  InkWell(
                    onTap: () => openTermsOfUse(context),
                    borderRadius: BorderRadius.circular(4),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 2,
                        vertical: 2,
                      ),
                      child: Text('شروط الاستخدام', style: linkStyle),
                    ),
                  ),
                  Text(' و', style: labelStyle),
                  InkWell(
                    onTap: () => openPrivacyPolicy(context),
                    borderRadius: BorderRadius.circular(4),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 2,
                        vertical: 2,
                      ),
                      child: Text('سياسة الخصوصية', style: linkStyle),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        if (errorText != null)
          Padding(
            padding: const EdgeInsets.only(top: 2, bottom: 6),
            child: Text(
              errorText!,
              style: const TextStyle(
                color: AppColors.error,
                fontSize: AppTypeSize.caption,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
      ],
    );
  }
}

Future<void> _showLegalDocumentSheet(
  BuildContext context, {
  required String title,
  required String subtitle,
  required List<_LegalSection> sections,
  required String webUrl,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppColors.surfaceLight,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(
        top: Radius.circular(AppDecorations.radiusSheet),
      ),
    ),
    builder: (sheetContext) => Directionality(
      textDirection: TextDirection.rtl,
      child: DraggableScrollableSheet(
        initialChildSize: 0.72,
        minChildSize: 0.45,
        maxChildSize: 0.92,
        expand: false,
        builder: (context, scrollController) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _SheetHeader(
                  title: title,
                  onClose: () => Navigator.pop(sheetContext),
                ),
                Text(
                  subtitle,
                  style: AppTypography.caption(color: AppColors.textMuted),
                ),
                const SizedBox(height: 12),
                const Divider(height: 1),
                const SizedBox(height: 12),
                Expanded(
                  child: ListView.separated(
                    controller: scrollController,
                    itemCount: sections.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 14),
                    itemBuilder: (_, index) {
                      final section = sections[index];
                      return Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: AppColors.backgroundLight,
                          borderRadius: AppDecorations.roundedMedium,
                          border: Border.all(color: AppColors.borderLight),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              section.heading,
                              style: AppTypography.titleSmall(
                                color: AppColors.primary,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              section.body,
                              style: AppTypography.bodySmall(
                                color: AppColors.textPrimary,
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: () async {
                    final uri = Uri.tryParse(webUrl);
                    if (uri == null || !await requireInternet(context)) return;
                    if (!context.mounted) return;
                    await _launchExternal(
                      context,
                      uri,
                      fallbackMessage: 'تعذر فتح الرابط في المتصفح.',
                    );
                  },
                  icon: const Icon(Icons.open_in_new_rounded, size: 18),
                  label: const Text('فتح النسخة الكاملة على الويب'),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

class _SheetHeader extends StatelessWidget {
  const _SheetHeader({required this.title, required this.onClose});
  final String title;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Text(
            title,
            style: AppTypography.titleMedium(color: AppColors.textPrimary),
          ),
        ),
        IconButton(
          tooltip: 'إغلاق',
          onPressed: onClose,
          icon: const Icon(Icons.close_rounded),
        ),
      ],
    );
  }
}

Future<bool> _tryLaunchExternal(Uri uri) async {
  try {
    return await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {
    return false;
  }
}

Future<void> _launchExternal(
  BuildContext context,
  Uri uri, {
  required String fallbackMessage,
}) async {
  final opened = await _tryLaunchExternal(uri);
  if (!opened && context.mounted) {
    TopNotice.of(
      context,
    ).showSnackBar(SnackBar(content: Text(fallbackMessage)));
  }
}
