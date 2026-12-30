import 'package:subsurface_core/subsurface_core.dart';
import 'package:test/test.dart';

void main() {
  test('the most common gap wins, not the smallest', () {
    expect(mostCommonGap([0, 4, 8, 12, 13], fallback: 1), 4);
  });

  test('the smaller gap wins a tie, whichever comes first', () {
    expect(mostCommonGap([0, 5, 7], fallback: 1), 2);
    expect(mostCommonGap([0, 2, 7], fallback: 1), 2);
  });

  test('gaps of zero or less do not count', () {
    expect(mostCommonGap([0, 0, 0, 3, 1], fallback: 1), 3);
  });

  test('without a gap to measure it is the fallback', () {
    expect(mostCommonGap([], fallback: 1000), 1000);
    expect(mostCommonGap([7], fallback: 1000), 1000);
    expect(mostCommonGap([7, 7], fallback: 1000), 1000);
  });
}
