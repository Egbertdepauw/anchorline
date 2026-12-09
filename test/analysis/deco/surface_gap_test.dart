import 'dart:typed_data';

import 'package:ccrlogger/analysis/deco/vpmb.dart';
import 'package:ccrlogger/analysis/deco/zhl16c.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;

// Two 1 s-sample segments on trimix 18/45 at 12 m with a one-minute surface
// gap between them, shaped like merged_sample_builder's fillSurface: depth 0,
// gas index 0 (a placeholder) and a NaN setpoint (#399).
const _segment = 60;
const _gap = 60;

SampleStub _merged({required double gapSetpoint}) {
  const n = _segment + _gap + _segment;
  final depth = Float32List(n);
  final setpoint = Float32List(n);
  for (var i = 0; i < n; i++) {
    final inGap = i >= _segment && i < _segment + _gap;
    depth[i] = inGap ? 0.0 : 12.0;
    setpoint[i] = inGap ? gapSetpoint : 0.0;
  }
  return SampleStub(
    depthMeters: depth,
    gasMixIndex: Uint8List(n),
    sampleIntervalMs: 1000,
    setpointBar: setpoint,
  );
}

final _mixes = [
  DiveGasMix(oxygenPercent: 18, heliumPercent: 45, isDiluent: false),
];

// Compartment 0 is the fastest for helium.
double _heAt(List<double> trigger) => trigger.first;

DecoHe _zhl(SampleStub s, int idx) => Zhl16cReplay()
    .run(
      samples: s,
      gasMixes: _mixes,
      gfLow: 50,
      gfHigh: 80,
      triggerSampleIdx: idx,
    )
    .triggerHeBar;

DecoHe _vpm(SampleStub s, int idx) => VpmbReplay()
    .run(
      samples: s,
      gasMixes: _mixes,
      conservatism: 2,
      triggerSampleIdx: idx,
    )
    .triggerHeBar;

typedef DecoHe = List<double>;

void main() {
  group('merged dive surface gap is replayed on air (#399)', () {
    test('ZHL-16C: helium falls across the gap', () {
      final s = _merged(gapSetpoint: double.nan);
      final before = _heAt(_zhl(s, _segment - 1));
      final after = _heAt(_zhl(s, _segment + _gap - 1));
      expect(after, lessThan(before));
    });

    test('VPM-B: helium falls across the gap', () {
      final s = _merged(gapSetpoint: double.nan);
      final before = _heAt(_vpm(s, _segment - 1));
      final after = _heAt(_vpm(s, _segment + _gap - 1));
      expect(after, lessThan(before));
    });

    test('a finite-setpoint surface sample is not treated as a gap', () {
      // A real CCR surface sample keeps its loop; only NaN marks a gap.
      final loop = _heAt(_zhl(_merged(gapSetpoint: 0.7), _segment + _gap - 1));
      final gap =
          _heAt(_zhl(_merged(gapSetpoint: double.nan), _segment + _gap - 1));
      expect(loop, isNot(closeTo(gap, 1e-6)));
    });
  });
}
