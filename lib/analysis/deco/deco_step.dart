/// One leg of a deco plan: a flat stop (depthStart == depthEnd) or a moving
/// ascent segment. Gas is what the diver breathes during this leg.
library;

import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;

class DecoStep {
  final double depthStartMeters;
  final double depthEndMeters;
  final Duration duration;
  final DiveGasMix gas;

  /// A 1-minute hold for a gas switch that decompression itself didn't
  /// need, so it doesn't make a dive a deco dive (#291).
  final bool gasSwitchOnly;

  /// This stop reached the planner's hold limit without the next stop
  /// clearing: the gases can't complete the deco from here (#293). The
  /// ascent after it is still emitted, but no longer within the GFs.
  final bool notCleared;

  const DecoStep({
    required this.depthStartMeters,
    required this.depthEndMeters,
    required this.duration,
    required this.gas,
    this.gasSwitchOnly = false,
    this.notCleared = false,
  });

  bool get isStop => depthStartMeters == depthEndMeters;
}

/// Whether [steps] hold a stop that decompression requires, as opposed to
/// a plain ascent with at most gas-switch holds.
bool decoRequired(List<DecoStep> steps) =>
    steps.any((s) => s.isStop && !s.gasSwitchOnly);

/// Whether a stop in [steps] could not be cleared (#293).
bool decoUnsolved(List<DecoStep> steps) => steps.any((s) => s.notCleared);
