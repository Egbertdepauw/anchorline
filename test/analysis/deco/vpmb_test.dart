import 'dart:typed_data';
import 'package:ccrlogger/analysis/deco/vpmb.dart';
import 'package:ccrlogger/analysis/deco/zhl16c.dart';
import 'package:ccrlogger/analysis/deco/replay_result.dart';
import 'package:ccrlogger/analysis/deco/vpmb_constants.dart';
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;
import 'package:flutter_test/flutter_test.dart';

SampleStub _flat(double depthM, int durationSec, int intervalMs) {
  final n = (durationSec * 1000 / intervalMs).round();
  return SampleStub(
    depthMeters: Float32List(n)..fillRange(0, n, depthM),
    gasMixIndex: Uint8List(n),
    sampleIntervalMs: intervalMs,
  );
}

void main() {
  group('vpmbGradientFactor', () {
    test('conservatism 0 → 1.0', () {
      expect(vpmbGradientFactor(0), closeTo(1.0, 0.001));
    });
    test('conservatism 2 → 0.75', () {
      expect(vpmbGradientFactor(2), closeTo(0.75, 0.001));
    });
    test('conservatism 4 → 0.5', () {
      expect(vpmbGradientFactor(4), closeTo(0.5, 0.001));
    });
    test('clamps negative + over-range', () {
      expect(vpmbGradientFactor(-5), 1.0);
      expect(vpmbGradientFactor(99), 0.5);
    });
  });

  group('VpmbReplay — basic invariants', () {
    test('result has algorithm == vpmb and conservatism populated', () {
      final samples = _flat(20, 60, 1000);
      final result = VpmbReplay().run(
        samples: samples,
        gasMixes: [
          DiveGasMix(oxygenPercent: 21, heliumPercent: 0, isDiluent: true)
        ],
        conservatism: 2,
      );
      expect(result.algorithm, DecoAlgorithm.vpmb);
      expect(result.vpmbConservatism, 2);
      expect(result.gfLow, isNull);
      expect(result.gfHigh, isNull);
    });

    test('result series lengths match sample count', () {
      final samples = _flat(20, 60, 1000);
      final result = VpmbReplay().run(
        samples: samples,
        gasMixes: [
          DiveGasMix(oxygenPercent: 21, heliumPercent: 0, isDiluent: true)
        ],
        conservatism: 2,
      );
      expect(result.gf99Series.length, samples.depthMeters.length);
      expect(result.ceilingMeters.length, samples.depthMeters.length);
      expect(result.tissueLoadsPct, hasLength(16));
    });

    test('higher conservatism → deeper ceiling, same GF99 and SurfGF', () {
      final samples = _flat(40, 30 * 60, 10000);
      final lo = VpmbReplay().run(
        samples: samples,
        gasMixes: [
          DiveGasMix(oxygenPercent: 21, heliumPercent: 0, isDiluent: true)
        ],
        conservatism: 0,
      );
      final hi = VpmbReplay().run(
        samples: samples,
        gasMixes: [
          DiveGasMix(oxygenPercent: 21, heliumPercent: 0, isDiluent: true)
        ],
        conservatism: 4,
      );
      double peak(List<double> s) => s.reduce((x, y) => x > y ? x : y);
      // More conservative (allowedFactor smaller) → deeper ceiling.
      expect(peak(hi.ceilingMeters), greaterThan(peak(lo.ceilingMeters)));
      // GF99 and SurfGF are plain Bühlmann readouts, as on a Shearwater,
      // so conservatism leaves them alone.
      expect(hi.maxGf99, lo.maxGf99);
      expect(hi.maxSurfGf, lo.maxSurfGf);
      expect(hi.maxSurfGf, greaterThan(0.0));
    });
  });

  group('VpmbReplay — ceiling agrees with SurfGF (#299)', () {
    final air = [
      DiveGasMix(oxygenPercent: 21, heliumPercent: 0, isDiluent: true)
    ];

    // 30 min at 40 m, then 6 h at 9 m: loads the slow compartments too,
    // whose M-value lines sit closest to the ambient line.
    SampleStub profile() {
      const intervalMs = 10000;
      const bottom = 30 * 6;
      const shallow = 6 * 60 * 6;
      final depth = Float32List(bottom + shallow)
        ..fillRange(0, bottom, 40)
        ..fillRange(bottom, bottom + shallow, 9);
      return SampleStub(
        depthMeters: depth,
        gasMixIndex: Uint8List(depth.length),
        sampleIntervalMs: intervalMs,
      );
    }

    for (var conservatism = 0; conservatism <= 4; conservatism++) {
      test('conservatism $conservatism: a ceiling exactly while SurfGF is '
          'above the allowed share of the M-value', () {
        final r = VpmbReplay()
            .run(samples: profile(), gasMixes: air, conservatism: conservatism);
        final limitPct = vpmbGradientFactor(conservatism) * 100;
        var withCeiling = 0;
        for (var i = 0; i < r.ceilingMeters.length; i++) {
          final ceiling = r.ceilingMeters[i];
          final surfGf = r.surfGfSeries[i];
          if (ceiling > 0) {
            withCeiling++;
            expect(surfGf, greaterThan(limitPct - 0.5),
                reason: 'sample $i: ceiling $ceiling m, SurfGF $surfGf %');
          } else {
            expect(surfGf, lessThan(limitPct + 0.5),
                reason: 'sample $i: no ceiling, SurfGF $surfGf %');
          }
        }
        expect(withCeiling, greaterThan(0));
      });
    }

    test('conservatism 0 gives the plain Bühlmann ceiling', () {
      final r = VpmbReplay()
          .run(samples: profile(), gasMixes: air, conservatism: 0);
      final z = Zhl16cReplay()
          .run(samples: profile(), gasMixes: air, gfLow: 30, gfHigh: 85);
      for (var i = 0; i < r.ceilingMeters.length; i++) {
        expect(r.ceilingMeters[i], closeTo(z.ceilingMeters[i], 0.01));
      }
    });

    test('a NaN setpoint (merged-dive surface gap) off-gasses, as in '
        'ZHL-16C', () {
      final s = profile();
      for (var i = 100; i < 110; i++) {
        s.setpointBar[i] = double.nan;
      }
      final r = VpmbReplay().run(samples: s, gasMixes: air, conservatism: 2);
      final z = Zhl16cReplay()
          .run(samples: s, gasMixes: air, gfLow: 30, gfHigh: 85);
      expect(r.finalN2Bar.every((p) => p.isFinite), isTrue);
      expect(r.surfaceGfFinal, closeTo(z.surfaceGfFinal, 0.01));
    });
  });
}
