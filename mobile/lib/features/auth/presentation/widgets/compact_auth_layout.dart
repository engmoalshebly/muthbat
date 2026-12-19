import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:muthbat/app/theme/app_decorations.dart';
import 'package:muthbat/app/theme/app_scale.dart';

import '../../../../app/theme/app_colors.dart';
import '../../../../shared/widgets/brand_logo.dart';
import 'entry_visual_theme.dart';

/// The one frame for every entry screen (sign-in, sign-up, verification,
/// recovery, store setup): a green header in the same family as the home
/// balance card, and the form on a white card that overlaps it.
///
/// It scrolls only when the keyboard or a large text size needs it.
class CompactAuthLayout extends StatelessWidget {
  const CompactAuthLayout({
    super.key,
    required this.title,
    required this.subtitle,
    required this.children,
    this.icon,
    this.footer = const [],
    this.onBack,
  });

  final String title;
  final String subtitle;

  /// The form, shown on the card.
  final List<Widget> children;

  /// A badge for single-purpose screens (verification, recovery). Without
  /// one, the header carries the app mark.
  final IconData? icon;

  /// Shown under the card, for the "switch screen" links.
  final List<Widget> footer;

  /// Replaces the default back action (a plain pop).
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    final canPop = onBack != null || Navigator.of(context).canPop();
    return EntryVisualTheme(
      child: Scaffold(
        backgroundColor: AppColors.backgroundLight,
        body: CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _AuthHero(
                    title: title,
                    subtitle: subtitle,
                    icon: icon,
                    onBack: canPop
                        ? (onBack ?? () => Navigator.maybePop(context))
                        : null,
                  ),
                  // Pulled up over the header; the space it leaves below
                  // becomes the gap above the trust line.
                  Transform.translate(
                    offset: const Offset(0, -AuthLayoutMetrics.overlap),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 460),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Container(
                                    padding: const EdgeInsets.fromLTRB(
                                      18,
                                      20,
                                      18,
                                      18,
                                    ),
                                    decoration: BoxDecoration(
                                      color: AppColors.white,
                                      borderRadius: BorderRadius.circular(
                                        AppDecorations.radiusLarge,
                                      ),
                                      border: Border.all(
                                        color: AppColors.borderLight,
                                      ),
                                      boxShadow: [
                                        BoxShadow(
                                          color: AppColors.primaryDark
                                              .withValues(alpha: .05),
                                          blurRadius: 22,
                                          offset: const Offset(0, 8),
                                        ),
                                      ],
                                    ),
                                    child: AutofillGroup(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: children,
                                      ),
                                    ),
                                  )
                                  .animate()
                                  .fadeIn(duration: 320.ms)
                                  .slideY(
                                    begin: .04,
                                    end: 0,
                                    curve: Curves.easeOutCubic,
                                  ),
                              if (footer.isNotEmpty) ...[
                                const SizedBox(height: AppSpace.sm),
                                ...footer,
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SliverFillRemaining(
              hasScrollBody: false,
              child: Align(
                alignment: Alignment.bottomCenter,
                child: SafeArea(
                  top: false,
                  child: Padding(
                    padding: EdgeInsets.only(bottom: AppSpace.md),
                    child: AuthTrustLine(),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

abstract final class AuthLayoutMetrics {
  /// How far the form card rides up over the header.
  static const double overlap = 44;
}

class _AuthHero extends StatelessWidget {
  const _AuthHero({
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.onBack,
  });

  final String title;
  final String subtitle;
  final IconData? icon;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) => Container(
    clipBehavior: Clip.antiAlias,
    decoration: const BoxDecoration(
      gradient: LinearGradient(
        begin: AlignmentDirectional.topStart,
        end: AlignmentDirectional.bottomEnd,
        colors: [
          AppColors.primaryLight,
          AppColors.primary,
          AppColors.primaryDark,
        ],
      ),
      borderRadius: BorderRadius.vertical(
        bottom: Radius.circular(AppDecorations.radiusHero),
      ),
    ),
    child: Stack(
      children: [
        const PositionedDirectional(
          end: -70,
          top: -90,
          child: AuthHeroRing(size: 230, alpha: .07),
        ),
        const PositionedDirectional(
          start: -60,
          bottom: -120,
          child: AuthHeroRing(size: 200, alpha: .05),
        ),
        SafeArea(
          bottom: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(
              20,
              6,
              20,
              AuthLayoutMetrics.overlap + 26,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  height: 44,
                  child: Row(
                    children: [
                      if (onBack != null)
                        AuthGlassButton(
                          tooltip: MaterialLocalizations.of(
                            context,
                          ).backButtonTooltip,
                          icon: Icons.arrow_back_rounded,
                          onPressed: onBack!,
                        ),
                      const Spacer(),
                      const Text(
                        'مُثبَت',
                        style: TextStyle(
                          color: AppColors.white,
                          fontSize: AppTypeSize.section,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: AppSpace.lg),
                AuthBadge(icon: icon),
                const SizedBox(height: AppSpace.md),
                Text(
                  title,
                  style: const TextStyle(
                    color: AppColors.white,
                    fontSize: AppTypeSize.headline,
                    fontWeight: FontWeight.w700,
                    height: 1.25,
                  ),
                ),
                const SizedBox(height: AppSpace.xs),
                Text(
                  subtitle,
                  style: TextStyle(
                    color: AppColors.white.withValues(alpha: .82),
                    fontSize: AppTypeSize.detail,
                    height: 1.55,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    ),
  );
}

/// The app mark on a white tile, or a white glyph on a glass tile.
class AuthBadge extends StatelessWidget {
  const AuthBadge({super.key, this.icon, this.size = 56});

  final IconData? icon;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: icon == null
          ? AppColors.white
          : AppColors.white.withValues(alpha: .14),
      borderRadius: BorderRadius.circular(size * .3),
      border: icon == null
          ? null
          : Border.all(color: AppColors.white.withValues(alpha: .22)),
      boxShadow: icon == null
          ? [
              BoxShadow(
                color: AppColors.primaryDark.withValues(alpha: .25),
                blurRadius: 16,
                offset: const Offset(0, 6),
              ),
            ]
          : null,
    ),
    child: icon == null
        ? BrandLogo.icon(width: size * .64, height: size * .64)
        : Icon(icon, color: AppColors.white, size: size * .48),
  );
}

/// Thick, faint rings that give the flat green some depth, as on the home
/// balance card.
class AuthHeroRing extends StatelessWidget {
  const AuthHeroRing({super.key, required this.size, required this.alpha});

  final double size;
  final double alpha;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      border: Border.all(
        color: AppColors.white.withValues(alpha: alpha),
        width: 28,
      ),
    ),
  );
}

/// A round, translucent button for the green surfaces.
class AuthGlassButton extends StatelessWidget {
  const AuthGlassButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Material(
    color: AppColors.white.withValues(alpha: .14),
    shape: const CircleBorder(),
    child: IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      icon: Icon(icon, color: AppColors.white, size: 22),
    ),
  );
}

/// A quiet reassurance under every entry form.
class AuthTrustLine extends StatelessWidget {
  const AuthTrustLine({super.key});

  @override
  Widget build(BuildContext context) => const Row(
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      Icon(Icons.verified_user_outlined, size: 16, color: AppColors.textMuted),
      SizedBox(width: 6),
      Text(
        'اتصال مشفّر يحمي بياناتك',
        style: TextStyle(
          color: AppColors.textMuted,
          fontSize: AppTypeSize.caption,
        ),
      ),
    ],
  );
}

/// A short, tinted explanation inside the form card.
class AuthCardNote extends StatelessWidget {
  const AuthCardNote({super.key, required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
    decoration: BoxDecoration(
      color: AppColors.primaryContainer,
      borderRadius: BorderRadius.circular(AppDecorations.radiusControl),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 18, color: AppColors.primary),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: const TextStyle(
              color: AppColors.textSecondary,
              fontSize: AppTypeSize.caption,
              height: 1.5,
            ),
          ),
        ),
      ],
    ),
  );
}

/// "Question? Action" under the card, with the action in the brand colour.
class AuthSwitchLink extends StatelessWidget {
  const AuthSwitchLink({
    super.key,
    required this.question,
    required this.action,
    required this.onPressed,
  });

  final String question;
  final String action;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Center(
    child: TextButton(
      onPressed: onPressed,
      child: Text.rich(
        TextSpan(
          text: '$question ',
          style: const TextStyle(
            color: AppColors.textSecondary,
            fontWeight: FontWeight.w400,
          ),
          children: [
            TextSpan(
              text: action,
              style: const TextStyle(
                color: entryBlue,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

InputDecoration compactAuthDecoration(
  String label, {
  Widget? suffix,
  Widget? prefix,
  IconData? icon,
  String? error,
  Color? fillColor,
}) => InputDecoration(
  labelText: label,
  errorText: error,
  errorMaxLines: 3,
  suffixIcon: suffix,
  prefixIcon:
      prefix ??
      (icon == null ? null : Icon(icon, size: 20, color: AppColors.textMuted)),
  filled: true,
  fillColor: fillColor ?? AppColors.fieldSurface,
  labelStyle: const TextStyle(
    color: AppColors.fieldLabel,
    fontSize: AppTypeSize.detail,
  ),
  floatingLabelStyle: const TextStyle(
    color: entryBlue,
    fontSize: AppTypeSize.detail,
    fontWeight: FontWeight.w500,
  ),
  contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
  border: _fieldBorder(AppColors.borderLight),
  enabledBorder: _fieldBorder(AppColors.borderLight),
  disabledBorder: _fieldBorder(AppColors.borderLight),
  focusedBorder: _fieldBorder(entryBlue, width: 1.6),
  errorBorder: _fieldBorder(AppColors.error),
  focusedErrorBorder: _fieldBorder(AppColors.error, width: 1.6),
);

OutlineInputBorder _fieldBorder(Color color, {double width = 1}) =>
    OutlineInputBorder(
      borderRadius: BorderRadius.circular(AppDecorations.radiusMedium),
      borderSide: BorderSide(color: color, width: width),
    );

/// A small spinner beside the busy label of a primary button.
class AuthButtonProgress extends StatelessWidget {
  const AuthButtonProgress({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      const SizedBox(
        width: 18,
        height: 18,
        child: CircularProgressIndicator(
          strokeWidth: 2,
          color: AppColors.white,
        ),
      ),
      const SizedBox(width: 10),
      Text(label),
    ],
  );
}
