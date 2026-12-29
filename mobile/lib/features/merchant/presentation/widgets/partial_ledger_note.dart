import 'package:flutter/material.dart';

import '../../../../app/theme/app_colors.dart';
import '../../../../app/theme/app_typography.dart';
import '../../../../core/database/app_database.dart';

/// Shown beside totals that add up entries while the older entries of a large
/// store are still being downloaded.
class PartialLedgerNote extends StatelessWidget {
  const PartialLedgerNote({super.key, required this.businessId});

  final String businessId;

  @override
  Widget build(BuildContext context) => FutureBuilder<bool>(
    future: AppDatabase.instance.isLedgerPartial(businessId),
    builder: (context, partial) => partial.data == true
        ? Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              'ما زالت العمليات الأقدم تُنزَّل، فالمجاميع غير مكتملة.',
              style: AppTypography.bodySmall(color: AppColors.textSecondary),
            ),
          )
        : const SizedBox.shrink(),
  );
}
