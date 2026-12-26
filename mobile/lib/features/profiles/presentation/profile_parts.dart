import 'package:flutter/material.dart';

import '../../../app/theme/app_colors.dart';
import '../../../app/theme/app_decorations.dart';
import '../../../app/theme/app_scale.dart';
import '../../../app/theme/app_typography.dart';
import '../../../shared/widgets/top_notice.dart';

class ProfileAction {
  const ProfileAction(this.icon, this.label, this.onTap);
  final IconData icon;
  final String label;
  final VoidCallback onTap;
}

/// Who this is: picture, name, one line about them, and how to reach them.
class ProfileHeader extends StatelessWidget {
  const ProfileHeader({
    super.key,
    required this.avatar,
    required this.name,
    this.note,
    this.line,
    required this.actions,
  });

  final Widget avatar;
  final String name;
  final String? note;
  final String? line;
  final List<ProfileAction> actions;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      avatar,
      const SizedBox(height: 12),
      Text(
        name,
        textAlign: TextAlign.center,
        style: AppTypography.titleMedium(color: AppColors.textPrimary),
      ),
      if (note != null) ...[
        const SizedBox(height: 4),
        Text(
          note!,
          textAlign: TextAlign.center,
          style: AppTypography.caption(color: AppColors.textSecondary),
        ),
      ],
      if (line != null) ...[
        const SizedBox(height: 4),
        Text(
          line!,
          textAlign: TextAlign.center,
          style: AppTypography.bodySmall(color: AppColors.textSecondary),
        ),
      ],
      if (actions.isNotEmpty) ...[
        const SizedBox(height: AppSpace.lg),
        Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final action in actions)
              OutlinedButton.icon(
                onPressed: action.onTap,
                icon: Icon(action.icon, size: 18),
                label: Text(action.label),
              ),
          ],
        ),
      ],
    ],
  );
}

/// A card of labels and values. Draws nothing without rows.
class ProfileFacts extends StatelessWidget {
  const ProfileFacts(this.rows, {super.key});

  final List<(String, String)> rows;

  @override
  Widget build(BuildContext context) => rows.isEmpty
      ? const SizedBox.shrink()
      : ProfileCard(
          child: Column(
            children: [
              for (final (label, value) in rows)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: SizedBox(
                    width: double.infinity,
                    // Large text puts the value under its label.
                    child: Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      spacing: 12,
                      children: [
                        Text(
                          label,
                          style: AppTypography.bodySmall(
                            color: AppColors.textSecondary,
                          ),
                        ),
                        Text(
                          value,
                          style: AppTypography.bodySmall(
                            color: AppColors.textPrimary,
                          ).copyWith(fontWeight: FontWeight.w700),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        );
}

class ProfileCard extends StatelessWidget {
  const ProfileCard({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
    width: double.infinity,
    margin: const EdgeInsets.only(top: 12),
    padding: const EdgeInsets.symmetric(horizontal: AppSpace.lg, vertical: 10),
    decoration: BoxDecoration(
      color: AppColors.white,
      borderRadius: AppDecorations.roundedMedium,
      border: Border.all(color: AppColors.borderLight),
    ),
    child: child,
  );
}

/// Runs a call or a chat, and says so when the phone could not open it.
Future<void> openContact(
  BuildContext context,
  Future<bool> opening,
  String failure,
) async {
  if (await opening || !context.mounted) return;
  TopNotice.of(context).showSnackBar(
    SnackBar(content: Text(failure), backgroundColor: AppColors.warning),
  );
}
