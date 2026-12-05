/// Feeds a logged dive's [SampleSet] to the deco replay engines.
library;

import 'dart:typed_data';

import 'package:subsurface_core/data/models/sample_set.dart';

import 'zhl16c.dart' show SampleStream;

/// The O2 partial pressure the loop held at one sample, as the deco replay
/// should see it.
///
/// The setpoint decides whether the diver was on the loop (above 0.1 bar)
/// or on open circuit, so an open-circuit bailout never takes the loop
/// sensors' reading. On the loop, the measured ppO2 wins: the setpoint is
/// only what the controller aimed for, and a diver who flies the loop by
/// hand or keeps a high ppO2 on the stops breathes far less inert gas than
/// a low setpoint suggests. Without a valid measurement the setpoint
/// stands. This matches Subsurface, whose fill_o2_values() replaces the
/// setpoint with the sensor reading before it computes deco.
double loopPpo2Bar({
  required double setpointBar,
  required double measuredPpo2Bar,
}) {
  if (setpointBar.isNaN || setpointBar <= 0.1) return setpointBar;
  if (measuredPpo2Bar.isFinite && measuredPpo2Bar > 0.1) {
    return measuredPpo2Bar;
  }
  return setpointBar;
}

/// A [SampleStream] over a [SampleSet] whose [setpointBar] is the loop
/// ppO2 from [loopPpo2Bar], so ZHL-16C and VPM-B both replay the gas the
/// diver actually breathed.
class SampleSetStream implements SampleStream {
  SampleSetStream(SampleSet samples)
      : _s = samples,
        setpointBar = _loopSeries(samples);

  final SampleSet _s;

  @override
  final Float32List setpointBar;

  @override
  Float32List get depthMeters => _s.depthMeters;

  @override
  Uint8List get gasMixIndex => _s.gasMixIndex;

  @override
  int get sampleIntervalMs => _s.sampleIntervalMs;

  static Float32List _loopSeries(SampleSet s) {
    final n = s.setpointBar.length;
    final out = Float32List(n);
    for (var i = 0; i < n; i++) {
      out[i] = loopPpo2Bar(
        setpointBar: s.setpointBar[i],
        measuredPpo2Bar: i < s.ppo2Bar.length ? s.ppo2Bar[i] : double.nan,
      );
    }
    return out;
  }
}
