import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/app/theme/app_theme.dart';
import 'package:muthbat/features/assistant/presentation/assistant_mark.dart';
import 'package:muthbat/shared/widgets/muthbat_bottom_nav.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await (FontLoader('Tajawal')
          ..addFont(rootBundle.load('assets/fonts/Tajawal-Regular.ttf'))
          ..addFont(rootBundle.load('assets/fonts/Tajawal-Bold.ttf')))
        .load();
  });
  for (final width in [320.0, 390.0]) {
    for (final scale in [1.0, 1.5, 2.0]) {
      testWidgets('nav width=$width scale=$scale', (tester) async {
        await tester.binding.setSurfaceSize(Size(width, 740));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          MaterialApp(
            theme: AppTheme.lightTheme,
            home: Scaffold(
              bottomNavigationBar: MediaQuery(
                data: MediaQueryData(
                  size: Size(width, 740),
                  textScaler: TextScaler.linear(scale),
                ),
                child: MuthbatBottomNav(
                  currentIndex: 0,
                  onTap: (_) {},
                  items: [
                    for (final label in [
                      'الرئيسية',
                      'العملاء',
                      'التقارير',
                      'الإعدادات',
                    ])
                      MuthbatNavItem(
                        icon: Icons.home_outlined,
                        selectedIcon: Icons.home,
                        label: label,
                      ),
                  ],
                  action: MuthbatNavAction(
                    label: 'المساعد',
                    emblem: const AssistantMark(),
                    onTap: () {},
                    badge: 1,
                  ),
                ),
              ),
            ),
          ),
        );
        expect(tester.takeException(), isNull);
      });
    }
  }
}
