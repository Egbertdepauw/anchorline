import 'dart:typed_data';

import 'package:ccrlogger/analysis/deco/sample_set_stream.dart';
import 'package:ccrlogger/analysis/deco/zhl16c.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;
import 'package:subsurface_core/data/models/sample_set.dart';

SampleSet _samples({
  required List<double> depth,
  required List<double> setpoint,
  required List<double> ppo2,
  int intervalMs = 10000,
}) {
  final n = depth.length;
  Float32List f(List<double> v) => Float32List.fromList(v);
  return SampleSet(
    diveId: 'd',
    sampleCount: n,
    sampleIntervalMs: intervalMs,
    depthMeters: f(depth),
    temperatureCelsius: Float32List(n),
    ppo2Bar: f(ppo2),
    cellMv0: Float32List(n),
    cellMv1: Float32List(n),
    cellMv2: Float32List(n),
    setpointBar: f(setpoint),
    cns: Float32List(n),
    decoStopDepthMeters: Float32List(n),
    decoTimeSeconds: Int32List(n),
    ttsSeconds: Int32List(n),
    gasMixIndex: Uint8List(n),
    statusFlags: Uint8List(n),
  );
}

void main() {
  group('loopPpo2Bar', () {
    test('on the loop, the measured ppO2 replaces the setpoint', () {
      expect(loopPpo2Bar(setpointBar: 0.7, measuredPpo2Bar: 1.44), closeTo(1.44, 1e-6));
      expect(loopPpo2Bar(setpointBar: 1.3, measuredPpo2Bar: 1.21), closeTo(1.21, 1e-6));
    });

    test('open circuit stays open circuit, whatever the sensors read', () {
      expect(loopPpo2Bar(setpointBar: 0.0, measuredPpo2Bar: 1.4), 0.0);
    });

    test('falls back to the setpoint when there is no valid measurement', () {
      expect(loopPpo2Bar(setpointBar: 1.3, measuredPpo2Bar: double.nan), closeTo(1.3, 1e-6));
      expect(loopPpo2Bar(setpointBar: 1.3, measuredPpo2Bar: 0.0), closeTo(1.3, 1e-6));
    });

    test('a surface gap without data stays without data', () {
      expect(loopPpo2Bar(setpointBar: double.nan, measuredPpo2Bar: double.nan).isNaN, isTrue);
    });
  });

  test('SampleSetStream feeds the measured loop ppO2 to the replay', () {
    final s = _samples(
      depth: [10, 20, 20, 5],
      setpoint: [0.7, 1.3, 0.0, 0.7],
      ppo2: [0.7, 1.4, 1.4, 1.42],
    );
    final stream = SampleSetStream(s);
    expect(stream.setpointBar.toList(),
        [closeTo(0.7, 1e-6), closeTo(1.4, 1e-6), 0.0, closeTo(1.42, 1e-6)]);
    expect(stream.depthMeters, same(s.depthMeters));
    expect(stream.sampleIntervalMs, 10000);
  });

  // Dive #741 in short: 40 m on Tx19/43 at setpoint 1.3, then a long 6 m
  // stop on which the logged setpoint reads 0.7 while the measured loop
  // stays at 1.4 bar. The Petrel (GF 50/95) cleared the stop; a replay on
  // the 0.7 setpoint ended at SurfGF 104 %.
  test('a dive whose logged setpoint drops on the stop surfaces under GF high',
      () {
    const intervalMs = 10000;
    final depth = <double>[], sp = <double>[], ppo2 = <double>[];
    void seg(double d, int minutes, double setpoint, double measured) {
      for (var i = 0; i < minutes * 6; i++) {
        depth.add(d);
        sp.add(setpoint);
        ppo2.add(measured);
      }
    }

    // Replayed on the logged setpoint this profile ends at SurfGF ~114 %;
    // on the measured loop ppO2 at ~77 %.
    seg(40, 50, 1.3, 1.4);
    seg(21, 3, 1.3, 1.4);
    seg(12, 6, 1.3, 1.4);
    seg(7, 30, 0.7, 1.4);
    seg(0, 1, 0.7, 0.8);
    final mixes = [DiveGasMix(oxygenPercent: 19, heliumPercent: 43, isDiluent: true)];

    final result = Zhl16cReplay().run(
      samples: SampleSetStream(_samples(depth: depth, setpoint: sp, ppo2: ppo2, intervalMs: intervalMs)),
      gasMixes: mixes,
      gfLow: 50,
      gfHigh: 95,
    );
    expect(result.surfaceGfFinal, lessThan(95));
  });
}
