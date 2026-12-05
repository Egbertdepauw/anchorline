// A Petrel can log every 500 ms. The replays used to truncate the interval
// to whole seconds, so a 500 ms dive loaded no gas at all (#299).
import 'dart:typed_data';

import 'package:ccrlogger/analysis/deco/replay_result.dart';
import 'package:ccrlogger/analysis/deco/vpmb.dart';
import 'package:ccrlogger/analysis/deco/zhl16c.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;

/// Depth (m) at [t] seconds: 2 min down to 40 m, 25 min there, 18 m/min up
/// to 6 m, 10 min at 6 m, then up to the surface.
double _depthAt(double t) {
  if (t < 120) return 40 * t / 120;
  t -= 120;
  if (t < 25 * 60) return 40;
  t -= 25 * 60;
  final up = (40 - 6) / 18 * 60;
  if (t < up) return 40 - 18 * t / 60;
  t -= up;
  if (t < 10 * 60) return 6;
  t -= 10 * 60;
  return t < 20 ? 6 - 6 * t / 20 : 0;
}

const _totalSec = 120 + 25 * 60 + 34 / 18 * 60 + 10 * 60 + 20;

SampleStub _profile(int intervalMs) {
  final n = (_totalSec * 1000 / intervalMs).floor();
  final depth = Float32List(n);
  for (var i = 0; i < n; i++) {
    depth[i] = _depthAt(i * intervalMs / 1000.0);
  }
  return SampleStub(
    depthMeters: depth,
    gasMixIndex: Uint8List(n),
    sampleIntervalMs: intervalMs,
  );
}

final _air = [DiveGasMix(oxygenPercent: 21, heliumPercent: 0, isDiluent: true)];

/// Index of the sample at [t] seconds.
int _at(SampleStub s, double t) => (t * 1000 / s.sampleIntervalMs).round();

void main() {
  // End of the bottom phase: tissues loaded, ceiling well below the surface.
  const tBottomEnd = 120 + 25 * 60 - 10.0;

  for (final algorithm in DecoAlgorithm.values) {
    DecoReplayResult replay(SampleStub s) => switch (algorithm) {
          DecoAlgorithm.zhl16c =>
            Zhl16cReplay().run(samples: s, gasMixes: _air, gfLow: 30, gfHigh: 85),
          DecoAlgorithm.vpmb =>
            VpmbReplay().run(samples: s, gasMixes: _air, conservatism: 2),
        };

    group('${algorithm.name}: sample interval', () {
      final s500 = _profile(500);
      final s1 = _profile(1000);
      final s10 = _profile(10000);
      final r500 = replay(s500);
      final r1 = replay(s1);
      final r10 = replay(s10);

      test('500 ms samples load the tissues', () {
        expect(r500.maxSurfGf, greaterThan(50));
        expect(r500.ceilingMeters[_at(s500, tBottomEnd)], greaterThan(3));
      });

      test('500 ms, 1 s and 10 s give the same tissue loading', () {
        for (var c = 0; c < 16; c++) {
          expect(r500.finalN2Bar[c], closeTo(r1.finalN2Bar[c], 0.005),
              reason: 'compartment $c, 500 ms vs 1 s');
          expect(r500.finalN2Bar[c], closeTo(r10.finalN2Bar[c], 0.02),
              reason: 'compartment $c, 500 ms vs 10 s');
        }
      });

      test('500 ms, 1 s and 10 s give the same ceiling and SurfGF', () {
        final c500 = r500.ceilingMeters[_at(s500, tBottomEnd)];
        final c1 = r1.ceilingMeters[_at(s1, tBottomEnd)];
        final c10 = r10.ceilingMeters[_at(s10, tBottomEnd)];
        expect(c500, closeTo(c1, 0.1));
        expect(c500, closeTo(c10, 0.5));

        final g500 = r500.surfGfSeries[_at(s500, tBottomEnd)];
        final g1 = r1.surfGfSeries[_at(s1, tBottomEnd)];
        final g10 = r10.surfGfSeries[_at(s10, tBottomEnd)];
        expect(g500, closeTo(g1, 0.5));
        expect(g500, closeTo(g10, 2));

        expect(r500.surfaceGfFinal, closeTo(r1.surfaceGfFinal, 0.5));
        expect(r500.surfaceGfFinal, closeTo(r10.surfaceGfFinal, 3));
      });
    });
  }
}
