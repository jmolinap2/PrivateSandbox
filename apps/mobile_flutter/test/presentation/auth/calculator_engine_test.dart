import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_flutter/presentation/screens/auth/calculator_engine.dart';

CalculatorEngine _typed(String keys) {
  final engine = CalculatorEngine();
  for (final key in keys.split('')) {
    engine.press(key);
  }
  return engine;
}

void main() {
  test('multiplication and division come before addition', () {
    expect(_typed('2+3×4=').display, '14');
    expect(_typed('10−8÷2=').display, '6');
  });

  test('keeps a typed PIN exactly, leading zeros included', () {
    expect(_typed('012345').plainNumber, '012345');
    expect(_typed('012345=').display, '012345');
    expect(_typed('1+2').plainNumber, isNull);
  });

  test('handles decimals, negative results and division by zero', () {
    expect(_typed('1.5+2=').display, '3.5');
    expect(_typed('2−5=').display, '-3');
    expect(_typed('2−5=+10=').display, '7');
    expect(_typed('5÷0=').display, 'Error');
    expect((_typed('5÷0=')..press('7')).display, '7');
  });
}
