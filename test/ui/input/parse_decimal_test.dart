import 'package:ccrlogger/ui/input/parse_decimal.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('parseDecimal', () {
    test('accepts a dot or a comma as the separator', () {
      expect(parseDecimal('1.4'), 1.4);
      expect(parseDecimal('1,4'), 1.4);
      expect(parseDecimal('11,1'), 11.1);
      expect(parseDecimal('12'), 12);
    });

    test('trims and handles signs and partial forms', () {
      expect(parseDecimal('  1,4 '), 1.4);
      expect(parseDecimal('-3,5'), -3.5);
      expect(parseDecimal('0,5'), 0.5);
      expect(parseDecimal(',5'), 0.5);
    });

    test('empty and blank input is null', () {
      expect(parseDecimal(''), isNull);
      expect(parseDecimal('   '), isNull);
    });

    test('rejects garbage and several separators', () {
      expect(parseDecimal('1,2,3'), isNull);
      expect(parseDecimal('1.2.3'), isNull);
      expect(parseDecimal('1,2.3'), isNull);
      expect(parseDecimal('abc'), isNull);
      expect(parseDecimal('21o'), isNull);
      expect(parseDecimal(','), isNull);
    });

    test('rejects NaN and infinity', () {
      expect(parseDecimal('NaN'), isNull);
      expect(parseDecimal('Infinity'), isNull);
      expect(parseDecimal('-Infinity'), isNull);
      expect(parseDecimal('1e999'), isNull);
    });
  });
}
