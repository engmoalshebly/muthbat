import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/features/merchant/presentation/screens/automation_settings_screen.dart';

void main() {
  test('Arabic day counts agree with the noun', () {
    expect(arabicDays(1), 'يوم واحد');
    expect(arabicDays(2), 'يومين');
    expect(arabicDays(3), '3 أيام');
    expect(arabicDays(10), '10 أيام');
    expect(arabicDays(11), '11 يومًا');
    expect(arabicDays(30), '30 يومًا');
  });
}
