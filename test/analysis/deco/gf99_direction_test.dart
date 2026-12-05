import 'dart:typed_data';

import 'package:ccrlogger/analysis/deco/gradient_factor.dart';
import 'package:ccrlogger/analysis/deco/zhl16c.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;

/// 30 min at 30 m on air, then [o2Minutes] at 6 m on oxygen (open circuit),
/// then 5 min at the surface on air, at 10 s per sample.
({SampleStub samples, List<DiveGasMix> mixes, int bottomEnd, int o2End})
    _profile({int o2Minutes = 40}) {
  const ms = 10000;
  const bottom = 30 * 6, surface = 5 * 6;
  final o2 = o2Minutes * 6;
  final n = bottom + o2 + surface;
  final depth = Float32List(n);
  final mix = Uint8List(n);
  for (var i = 0; i < n; i++) {
    if (i < bottom) {
      depth[i] = 30;
    } else if (i < bottom + o2) {
      depth[i] = 6;
      mix[i] = 1;
    }
  }
  return (
    samples: SampleStub(
      depthMeters: depth,
      gasMixIndex: mix,
      sampleIntervalMs: ms,
      setpointBar: Float32List(n),
    ),
    mixes: const [
      DiveGasMix(oxygenPercent: 21, heliumPercent: 0, isDiluent: false),
      DiveGasMix(oxygenPercent: 100, heliumPercent: 0, isDiluent: false),
    ],
    bottomEnd: bottom,
    o2End: bottom + o2,
  );
}

void main() {
  test('signedGradientFactorPct is negative below ambient and matches the '
      'floored value above it', () {
    const a = 0.5, b = 0.8;
    expect(signedGradientFactorPct(tissueLoadBar: 1.0, ambientBar: 2.0, a: a, b: b),
        lessThan(0));
    expect(
        signedGradientFactorPct(tissueLoadBar: 2.5, ambientBar: 2.0, a: a, b: b),
        closeTo(gradientFactorPct(tissueLoadBar: 2.5, ambientBar: 2.0, a: a, b: b),
            1e-9));
  });

  group('GF99 direction', () {
    final p = _profile();
    final r = Zhl16cReplay().run(
        samples: p.samples, gasMixes: p.mixes, gfLow: 50, gfHigh: 95);

    test('on the bottom the leading tissue on-gasses below ambient', () {
      final i = p.bottomEnd ~/ 2;
      expect(r.gf99OnGassing![i], 1);
      expect(r.gf99SignedSeries![i], lessThan(0));
      expect(r.gf99Series[i], 0);
    });

    test('on oxygen at 6 m it off-gasses, below ambient late in the stop',
        () {
      final i = p.o2End - 1;
      expect(r.gf99OnGassing![i], 0);
      expect(r.gf99SignedSeries![i], lessThan(0));
      expect(r.gf99Series[i], 0);
    });

    test('surfacing after a short stop it off-gasses above ambient, the same '
        'as GF99', () {
      final q = _profile(o2Minutes: 2);
      final s = Zhl16cReplay().run(
          samples: q.samples, gasMixes: q.mixes, gfLow: 50, gfHigh: 95);
      final i = q.o2End + 1;
      expect(s.gf99OnGassing![i], 0);
      expect(s.gf99SignedSeries![i], greaterThan(0));
      expect(s.gf99SignedSeries![i], closeTo(s.gf99Series[i], 1e-3));
    });
  });
}
