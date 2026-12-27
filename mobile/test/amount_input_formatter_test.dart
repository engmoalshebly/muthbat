import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:muthbat/core/finance/amount_input_formatter.dart';
import 'package:muthbat/core/finance/money.dart';

TextEditingValue _type(String text) =>
    const AmountInputFormatter().formatEditUpdate(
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

  test('the Arabic comma is kept as a comma, not dropped', () {
    expect(_type('١٢،٥').text, '12,5');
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

  test('a comma that can only be a decimal point is read as one', () {
    for (final (text, minor) in [
      ('12,5', 125000),
      ('12,50', 125000),
      ('1250,75', 12507500),
      ('0,250', 2500),
      ('-12,5', -125000),
      ('١٢،٥', 125000),
    ]) {
      expect(Money.fromText(text).minorUnits, minor, reason: text);
    }
  });

  test('a comma between thousands is still only a separator', () {
    for (final (text, minor) in [
      ('1,250', 12500000),
      ('12,500', 125000000),
      ('1,250,000', 12500000000),
      ('1,250.5', 12505000),
      ('٢٬٥٠١٫٠١', 25010100),
    ]) {
      expect(Money.fromText(text).minorUnits, minor, reason: text);
    }
  });

  test('a comma that could mean two amounts is refused, not guessed', () {
    for (final text in [
      '1250,500',
      '12,5000',
      '1,25.5',
      '1,2,3',
      '1.250,5',
      '12,',
      ',5',
    ]) {
      expect(Money.tryParse(text), isNull, reason: text);
    }
  });
}
