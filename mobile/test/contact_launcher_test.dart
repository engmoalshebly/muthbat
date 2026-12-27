import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/core/services/contact_launcher.dart';

void main() {
  test('a free-text contact gives its first number', () {
    expect(ContactLauncher.dialable('777 123 456 / 01 234567'), '777123456');
    expect(ContactLauncher.dialable('777123456 - 733123456'), '777123456');
    expect(ContactLauncher.dialable('777123456 733123456'), '777123456');
    expect(ContactLauncher.dialable('هاتف: (01) 234-567'), '01234567');
    expect(ContactLauncher.dialable('+967 777-123-456'), '+967777123456');
    expect(ContactLauncher.dialable('٧٧٧١٢٣٤٥٦'), '777123456');
  });

  test('text without a number gives none', () {
    expect(ContactLauncher.dialable('اتصل بنا'), isNull);
    expect(ContactLauncher.dialable('فرع 2'), isNull);
    expect(ContactLauncher.dialable('  '), isNull);
    expect(ContactLauncher.dialable(null), isNull);
  });

  test('WhatsApp opens an empty chat with the international number', () {
    expect(
      ContactLauncher.whatsAppUri('777123456').toString(),
      'https://wa.me/967777123456',
    );
    expect(
      ContactLauncher.whatsAppUri('+966 501234567').toString(),
      'https://wa.me/966501234567',
    );
    expect(ContactLauncher.whatsAppUri('لا يوجد'), isNull);
  });
}
