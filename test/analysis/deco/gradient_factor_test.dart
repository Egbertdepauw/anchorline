import 'package:ccrlogger/analysis/deco/gradient_factor.dart';
import 'package:flutter_test/flutter_test.dart';

// Compartment 1 N2 coefficients (ZHL-16C): a = 1.2599, b = 0.5050.
const _a = 1.2599;
const _b = 0.5050;

void main() {
  group('gradientFactorPct', () {
    test('GF99 at 10 m: gradient against the M-value at depth', () {
      // P_amb 2.0, P_tissue 2.5. M(2.0) = 1.2599 + 2.0 / 0.505 = 5.220296.
      // (2.5 − 2.0) / (5.220296 − 2.0) × 100 = 15.5265 %.
      final gf = gradientFactorPct(
          tissueLoadBar: 2.5, ambientBar: 2.0, a: _a, b: _b);
      expect(gf, closeTo(15.5265, 1e-3));
    });

    test('SurfGF of the same tissue: gradient against the surface M-value',
        () {
      // P_amb 1.0. M(1.0) = 1.2599 + 1.0 / 0.505 = 3.240098.
      // (2.5 − 1.0) / (3.240098 − 1.0) × 100 = 66.9614 %.
      final gf = gradientFactorPct(
          tissueLoadBar: 2.5, ambientBar: 1.0, a: _a, b: _b);
      expect(gf, closeTo(66.9614, 1e-3));
    });

    test('a tissue that is not supersaturated reads 0', () {
      expect(
          gradientFactorPct(tissueLoadBar: 1.8, ambientBar: 2.0, a: _a, b: _b),
          0.0);
      expect(
          gradientFactorPct(tissueLoadBar: 2.0, ambientBar: 2.0, a: _a, b: _b),
          0.0);
    });

    test('a non-positive allowed gradient reads 0', () {
      expect(
          gradientFactorPct(
              tissueLoadBar: 2.5, ambientBar: 2.0, a: _a, b: _b,
              allowedScale: 0),
          0.0);
    });

    test('allowedScale shrinks the allowed gradient', () {
      final gf = gradientFactorPct(
          tissueLoadBar: 2.5, ambientBar: 2.0, a: _a, b: _b,
          allowedScale: 0.5);
      expect(gf, closeTo(31.053, 1e-3));
    });
  });
}
