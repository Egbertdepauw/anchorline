import 'package:ccrlogger/ui/util/format.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('formatDepth', () {
    test('formats depth in meters from mm', () {
      expect(formatDepth(28400), equals('28.4m'));
    });
    test('formats shallow depth', () {
      expect(formatDepth(1200), equals('1.2m'));
    });
    test('formats zero depth', () {
      expect(formatDepth(0), equals('0.0m'));
    });
  });

  group('formatDuration', () {
    test('formats minutes only', () {
      expect(formatDuration(3428), equals('57min'));
    });
    test('formats hours and minutes', () {
      expect(formatDuration(7200), equals('2h 0min'));
    });
    test('formats hours and minutes mixed', () {
      expect(formatDuration(5520), equals('1h 32min'));
    });
  });

  group('formatDate', () {
    test('formats unix timestamp to short date', () {
      expect(formatDateShort(1776591525), equals('19 Apr'));
    });
  });

  group('formatMonthYear', () {
    test('formats unix timestamp to month year', () {
      expect(formatMonthYear(1776591525), equals('April 2026'));
    });
  });

  group('formatGf', () {
    test('formats GF low/high', () {
      expect(formatGf(35, 75), equals('GF 35/75'));
    });
    test('returns empty for null values', () {
      expect(formatGf(null, null), equals(''));
    });
  });

  group('formatStackHm', () {
    test('formats end-of-dive remaining with zero-padded minutes', () {
      // 20293s → 5h 38m
      expect(formatStackHm(20293), equals('5:38'));
    });
    test('pads single-digit minutes', () {
      // 7 * 3600 + 4 * 60 = 25440 → 7:04
      expect(formatStackHm(25440), equals('7:04'));
    });
    test('handles exact-hour values', () {
      expect(formatStackHm(7 * 3600), equals('7:00'));
      expect(formatStackHm(3600), equals('1:00'));
    });
    test('truncates to whole minutes', () {
      expect(formatStackHm(0), equals('0:00'));
      expect(formatStackHm(59), equals('0:00'));
      expect(formatStackHm(3484), equals('0:58'));
      expect(formatStackHm(3599), equals('0:59'));
    });
    test('does not wrap above ten hours', () {
      expect(formatStackHm(12 * 3600 + 5 * 60), equals('12:05'));
    });
    test('signs negative values and truncates them toward zero', () {
      expect(formatStackHm(-60), equals('-0:01'));
      expect(formatStackHm(-3484), equals('-0:58'));
      expect(formatStackHm(-3661), equals('-1:01'));
      // Under a minute is zero, which carries no sign.
      expect(formatStackHm(-59), equals('0:00'));
    });
  });
}
