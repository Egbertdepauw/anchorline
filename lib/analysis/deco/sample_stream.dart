/// The per-sample input of the deco replay engines.
library;

import 'dart:typed_data';

/// Minimal interface for what the engine needs from a sample stream.
abstract class SampleStream {
  Float32List get depthMeters;
  Uint8List get gasMixIndex;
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
