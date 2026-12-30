import 'package:ccrlogger/ui/format/byte_size_format.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('under 1 KB reads as plain bytes', () {
    expect(formatBinarySize(0), '0 B');
    expect(formatBinarySize(1023), '1023 B');
  });

  test('one decimal, without a trailing .0', () {
    expect(formatBinarySize(1024), '1 KB');
    expect(formatBinarySize(12345), '12.1 KB');
    expect(formatBinarySize(25 * 1024 * 1024), '25 MB');
    expect(formatBinarySize(3 * 1024 * 1024 * 1024 ~/ 2), '1.5 GB');
  });

  test('rounding up does not move to the next unit', () {
    expect(formatBinarySize(1024 * 1024 - 1), '1024 KB');
  });

  test('TB is the largest unit', () {
    expect(formatBinarySize(2048 * 1024 * 1024 * 1024 * 1024), '2048 TB');
  });
}
