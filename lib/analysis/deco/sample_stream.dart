/// The per-sample input of the deco replay engines.
library;

import 'dart:typed_data';

/// Minimal interface for what the engine needs from a sample stream.
abstract class SampleStream {
  Float32List get depthMeters;
  Uint8List get gasMixIndex;

  /// The loop ppO2 (bar) the replay breathes at each sample; 0.1 or less is
  /// open circuit. Despite the name it is not the setpoint on a logged CCR
  /// dive: `SampleSetStream` puts the measured loop ppO2 here, and the
  /// setpoint only where there is no valid measurement (#386). NaN at 0 m is
  /// a merged dive's surface gap, replayed on air.
  Float32List get setpointBar;

  int get sampleIntervalMs;
}

class SampleStub implements SampleStream {
  @override
  final Float32List depthMeters;
  @override
  final Uint8List gasMixIndex;
  @override
  final Float32List setpointBar;
  @override
  final int sampleIntervalMs;
  SampleStub({
    required this.depthMeters,
    required this.gasMixIndex,
    required this.sampleIntervalMs,
    Float32List? setpointBar,
  }) : setpointBar = setpointBar ?? Float32List(depthMeters.length);
}
