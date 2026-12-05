import 'dart:typed_data';

import 'package:ccrlogger/ui/widgets/profile_chart.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a 6 m stop is marked only where the ceiling allows 3 m', () {
    final stops = Float32List.fromList([9, 6, 6, 6, 6, 0]);
    final ceilings = Float32List.fromList([7.5, 5.2, 3.4, 3.0, 0, 0]);
    expect(
      shallowerStopAllowed(stops, ceilings, 6),
      [false, false, false, true, true, false],
    );
  });

  test('a 3 m stop is never marked', () {
    final stops = Float32List.fromList([3, 3]);
    final ceilings = Float32List.fromList([1.0, 0]);
    expect(shallowerStopAllowed(stops, ceilings, 2), [false, false]);
  });

  test('a NaN or missing ceiling is not marked', () {
    final stops = Float32List.fromList([6, 6, 6]);
    final ceilings = Float32List.fromList([double.nan, 0]);
    expect(shallowerStopAllowed(stops, ceilings, 3), [false, true, false]);
  });
}
