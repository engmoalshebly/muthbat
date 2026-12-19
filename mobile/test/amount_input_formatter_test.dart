import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/core/finance/amount_input_formatter.dart';
import 'package:muthbat/core/finance/money.dart';

TextEditingValue _type(String text) => const AmountInputFormatter()
    .formatEditUpdate(
      TextEditingValue.empty,
      TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      ),
    );

void main() {
  test('Arabic-Indic and Persian digits become ASCII', () {
    expect(_type('١٥٠').text, '150');
    expect(_type('۱۲۳').text, '123');
    expect(_type('٢٥٠١٫٠١').text, '2501.01');
    expect(_type('١٬٢٥٠').text, '1,250');
  });

  test('letters and other characters are dropped', () {
    final v = _type('108Production discount');
    expect(v.text, '108');
    expect(v.selection.baseOffset, 3);
    expect(_type('12 ر.ي').text, '12.');
  });

  test('plain ASCII input is left untouched', () {
    const value = TextEditingValue(
      text: '1,250.5',
      selection: TextSelection.collapsed(offset: 3),
    );
    expect(
      const AmountInputFormatter().formatEditUpdate(
        TextEditingValue.empty,
        value,
      ),
      same(value),
    );
  });

  test('Money parses amounts typed with Arabic digits', () {
    expect(Money.fromText('١٥٠').minorUnits, 1500000);
    expect(Money.fromText('٢٬٥٠١٫٠١').minorUnits, 25010100);
    expect(Money.tryParse('abc'), isNull);
  });
}
