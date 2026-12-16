import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/app/theme/app_colors.dart';
import 'package:muthbat/app/theme/app_theme.dart';
import 'package:muthbat/app/theme/app_typography.dart';
import 'package:muthbat/core/constants/asset_paths.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('brand and status text retain contrast', () {
    for (final bg in [
      AppColors.primary,
      AppColors.primaryLight,
      AppColors.error,
      AppColors.warning,
      AppColors.textMuted,
    ]) {
      expect(
        1.05 / (bg.computeLuminance() + .05),
        greaterThanOrEqualTo(4.5),
        reason: bg.toString(),
      );
    }
    for (final ink in [AppColors.summaryPayable, AppColors.summaryReceivable]) {
      expect(
        (ink.computeLuminance() + .05) /
            (AppColors.summaryTile.computeLuminance() + .05),
        greaterThanOrEqualTo(4.5),
      );
    }
  });
  testWidgets('bundled Tajawal renders Arabic and totals', (tester) async {
    final loader = FontLoader(AppTypography.fontFamily)
      ..addFont(rootBundle.load(AssetPaths.fontRegular))
      ..addFont(rootBundle.load(AssetPaths.fontBold));
    await tester.runAsync(loader.load);
    final theme = AppTheme.lightTheme;
    expect(theme.textTheme.bodyMedium!.fontFamily, 'Tajawal');
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: Scaffold(
          body: Directionality(
            textDirection: TextDirection.rtl,
            child: Column(
              children: [
                const Text('إجمالي الرصيد'),
                Text('12,345.67 SAR', style: AppTypography.financialAmount()),
              ],
            ),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
  });
}
