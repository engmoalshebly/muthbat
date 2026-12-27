import 'package:muthbat/app/theme/app_decorations.dart';
import 'package:muthbat/shared/widgets/top_notice.dart';
import 'package:muthbat/app/theme/app_scale.dart';
import '../../../auth/presentation/widgets/compact_auth_layout.dart';
import '../../../auth/presentation/widgets/entry_visual_theme.dart';
import '../widgets/welcome_illustration.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../../app/router/app_routes.dart';
import '../../../../app/theme/app_colors.dart';

class WelcomeScreen extends StatefulWidget {
  const WelcomeScreen({super.key});
  static const completedKey = 'welcome_completed_v1';

  @override
  State<WelcomeScreen> createState() => _WelcomeScreenState();
}

class _WelcomeScreenState extends State<WelcomeScreen> {
  var _pages = PageController(keepPage: false);
  int _step = 0;
  bool _choosing = false;
  bool _busy = false;
  static const _slides = [
    (
      Icons.auto_stories_outlined,
      'كل حق… مُثبَت',
      'دفتر بسيط يجمع حساباتك، لتعرف ما لك وما عليك بوضوح.',
    ),
    (
      Icons.receipt_long_outlined,
      'سجّلها في لحظتها',
      'أضف العملاء وسجّل الديون والدفعات، وتابع الحركة من مكان واحد.',
    ),
    (
      Icons.phonelink_lock_outlined,
      'ابدأ بالطريقة التي تناسبك',
      'استخدم دفتر جهازك دون حساب، أو أنشئ حساب متجر أو زبون للخدمات المرتبطة بالحساب.',
    ),
  ];

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  Future<void> _choose(String role) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!await prefs.setBool(WelcomeScreen.completedKey, true)) {
        throw StateError('Unable to save welcome preference');
      }
      if (!mounted) return;
      if (role == 'local') {
        Navigator.pushNamedAndRemoveUntil(
          context,
          AppRoutes.localLedger,
          (_) => false,
        );
        return;
      }
      // This page stays under sign-up, so back returns to the choice.
      setState(() => _busy = false);
      Navigator.pushNamed(context, AppRoutes.register, arguments: role);
    } catch (_) {
      if (!mounted) return;
      setState(() => _busy = false);
      TopNotice.of(context).showSnackBar(
        const SnackBar(content: Text('تعذر حفظ اختيارك. حاول مجددًا.')),
      );
    }
  }

  Widget _role(IconData icon, String title, String subtitle, String role) {
    final (surface, ink) = switch (role) {
      'merchant' => (AppColors.badgeRefBg, entryBlue),
      'customer' => (AppColors.secondaryContainer, AppColors.roleCustomerInk),
      _ => (AppColors.roleLocalSurface, AppColors.roleLocalInk),
    };
    return Material(
      color: AppColors.transparent,
      child: InkWell(
        onTap: _busy ? null : () => _choose(role),
        borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 4),
          child: Row(
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: surface,
                  borderRadius: BorderRadius.circular(
                    AppDecorations.radiusMedium,
                  ),
                ),
                child: Icon(icon, color: ink),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: AppTypeSize.action,
                        fontWeight: FontWeight.w700,
                        color: entryInk,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      subtitle,
                      style: const TextStyle(
                        fontSize: AppTypeSize.caption,
                        color: AppColors.textMuted,
                        height: 1.45,
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right, color: AppColors.textMuted),
            ],
          ),
        ),
      ),
    );
  }

  Widget _chooser() => CompactAuthLayout(
    title: 'كيف تحب تستخدم مُثبَت؟',
    subtitle: 'اختر ما يناسبك الآن. يمكنك إنشاء حساب لاحقًا من دفتر الجهاز.',
    onBack: _stepBack,
    footer: [
      AuthSwitchLink(
        question: 'لديك حساب بالفعل؟',
        action: 'تسجيل الدخول',
        onPressed: _busy
            ? null
            : () => Navigator.pushNamed(context, AppRoutes.login),
      ),
    ],
    children: [
      _role(
        Icons.storefront_outlined,
        'صاحب متجر',
        'إنشاء حساب متجر وتنظيم حسابات العملاء',
        'merchant',
      ),
      const Divider(height: 1, color: AppColors.borderLight),
      _role(
        Icons.person_outline,
        'زبون',
        'إنشاء حساب زبون ومتابعة حساباتك المرتبطة',
        'customer',
      ),
      const Divider(height: 1, color: AppColors.borderLight),
      _role(
        Icons.edit_note_outlined,
        'مستخدم عادي',
        'دفتر على جهازك · بدون تسجيل أو حساب',
        'local',
      ),
      if (_busy)
        const Padding(
          padding: EdgeInsets.only(top: 8),
          child: Center(child: CircularProgressIndicator()),
        ),
    ],
  );

  /// The system back button retraces the steps, like the arrow on the page.
  void _stepBack() {
    if (_busy) return;
    if (_choosing) {
      // The slides were closed; open them again where they were left.
      _pages.dispose();
      _pages = PageController(initialPage: _step, keepPage: false);
      setState(() => _choosing = false);
    } else {
      _pages.previousPage(
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOut,
      );
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_choosing && _step == 0,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) _stepBack();
    },
    child: _content(),
  );

  Widget _content() => _choosing
      ? _chooser()
      : EntryVisualTheme(
          child: Scaffold(
            backgroundColor: AppColors.transparent,
            body: EntryBackdrop(
              child: SafeArea(
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 12,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          const Text(
                            'مُثبَت',
                            style: TextStyle(
                              fontSize: AppTypeSize.amount,
                              fontWeight: FontWeight.bold,
                              color: entryInk,
                            ),
                          ),
                          const Spacer(),
                          if (!_choosing)
                            TextButton(
                              onPressed: () => setState(() => _choosing = true),
                              child: const Text('تخطي المقدمة'),
                            ),
                        ],
                      ),
                      Expanded(
                        child: PageView.builder(
                          controller: _pages,
                          itemCount: _slides.length,
                          onPageChanged: (v) => setState(() => _step = v),
                          itemBuilder: (context, index) {
                            final slide = _slides[index];
                            return LayoutBuilder(
                              builder: (context, size) => SingleChildScrollView(
                                child: ConstrainedBox(
                                  constraints: BoxConstraints(
                                    minHeight: size.maxHeight,
                                  ),
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      WelcomeIllustration(step: index),
                                      const SizedBox(height: 32),
                                      Text(
                                        slide.$2,
                                        textAlign: TextAlign.center,
                                        style: const TextStyle(
                                          fontSize: AppTypeSize.headline,
                                          fontWeight: FontWeight.bold,
                                          color: entryInk,
                                        ),
                                      ),
                                      const SizedBox(height: 16),
                                      Text(
                                        slide.$3,
                                        textAlign: TextAlign.center,
                                        style: const TextStyle(
                                          fontSize: AppTypeSize.action,
                                          height: 1.7,
                                        ),
                                      ),
                                      const SizedBox(height: 24),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                      if (!_choosing) ...[
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: List.generate(
                            3,
                            (i) => AnimatedContainer(
                              duration: const Duration(milliseconds: 200),
                              margin: const EdgeInsets.all(AppSpace.xs),
                              width: i == _step ? 24 : 8,
                              height: 8,
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(
                                  AppDecorations.radiusSmall,
                                ),
                                color: i == _step
                                    ? entryBlue
                                    : AppColors.borderLight,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 16),
                        FilledButton(
                          onPressed: () {
                            if (_step == 2) {
                              setState(() => _choosing = true);
                            } else {
                              _pages.nextPage(
                                duration: const Duration(milliseconds: 280),
                                curve: Curves.easeOut,
                              );
                            }
                          },
                          child: Text(
                            _step == 2 ? 'اختر طريقة الاستخدام' : 'التالي',
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
}
