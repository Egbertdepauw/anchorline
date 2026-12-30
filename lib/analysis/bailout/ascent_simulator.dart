/// Bailout ascent simulator. Thin shim over [planDeco]: calls the deco
/// planner to produce the ladder of stops + ascent legs, then decorates
/// each leg with gas-volume math using bottom/deco SAC.
///
/// Public API ([AscentPlan], [AscentStop], [simulateAscent]) is unchanged
/// so the bailout planner doesn't need to know about [DecoStep].
library;

import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;
import '../ambient_pressure.dart';
import '../deco/deco_planner.dart' show planDeco;
import '../deco/ppo2_limits.dart' show kDecoPpo2MaxDefault;

// ---------------------------------------------------------------------------
// Public data types
// ---------------------------------------------------------------------------

/// A single leg of the ascent plan: either a flat deco stop
/// (depthStart == depthEnd) or a moving ascent segment.
class AscentStop {
  final double depthStartMeters;
  final double depthEndMeters;
  final Duration duration;
  final DiveGasMix gas;
  final double volumeLitresConsumed;

  /// CCR loop setpoint (bar) the diver is holding on this leg. Null or
  /// ≤ 0.1 means open circuit — the renderer falls back to fO2 × ambient
  /// for displayed PPO2 and to the gas's own inert fractions for density.
  /// Setting this lets the dive-plan output show CCR setpoints without
  /// the OC bailout code paths needing to care.
  final double? setpointBar;

  /// The leg is part of an overhead exit route (a cave, mine or wreck),
  /// before the final open-water ascent (#417). Its stops are holds the
  /// diver takes in the overhead, at route depths and not on the 3 m grid.
  final bool inOverhead;

  /// The leg is a surface gap on the exit route (a dry room): breathed on
  /// air at the surface, no cylinder gas (#417).
  final bool isSurfaceGap;

  const AscentStop({
    required this.depthStartMeters,
    required this.depthEndMeters,
    required this.duration,
    required this.gas,
    required this.volumeLitresConsumed,
    this.setpointBar,
    this.inOverhead = false,
    this.isSurfaceGap = false,
  });

  /// True when this leg is a flat deco hold.
  bool get isStop => depthStartMeters == depthEndMeters;
}

/// The full ascent plan returned by [simulateAscent].
class AscentPlan {
  final List<AscentStop> stops;
  final Duration totalTime;

  /// Gas consumption keyed by mix. Sum of values equals sum of
  /// [AscentStop.volumeLitresConsumed] across all [stops].
  final Map<DiveGasMix, double> volumeByGas;

  /// Depth of the first stop that could not be cleared with these gases
  /// (#293); null when the ascent stays within the GFs.
  final double? unsolvedStopDepthMeters;

  const AscentPlan({
    required this.stops,
    required this.totalTime,
    required this.volumeByGas,
    this.unsolvedStopDepthMeters,
  });
}

// ---------------------------------------------------------------------------
// Public API
// ---------------------------------------------------------------------------

/// Simulate an open-circuit bailout ascent from [triggerDepthMeters].
///
/// Delegates the deco math to [planDeco] (ZHL-16C + Erik-Baker GF, 3m
/// stops, GF-Low-determined first stop, linearly-interpolated GF between
/// stops). This function adds gas-volume math: bottomSAC × ambient ×
/// duration on the ascent from trigger to the first stop, decoSAC ×
/// ambient × duration everywhere thereafter.
///
/// Gas switches stay at or under [decoPpo2Max] and above the hypoxic floor
/// where a gas allows it (#292). The bailout-capable-diluent option is
/// applied by the bailout planner, when it picks the bottom mix that comes
/// first in [availableGases].
AscentPlan simulateAscent({
  required double triggerDepthMeters,
  required List<double> initialN2Bar,
  required List<double> initialHeBar,
  required List<DiveGasMix> availableGases,
  required int gfLow,
  required int gfHigh,
  required int ascentRateFast,
  required int ascentRateSlow,
  required int sacBottom,
  required int sacDeco,
  double decoPpo2Max = kDecoPpo2MaxDefault,
  // The limit the bottom mix (the first gas) is held to.
  double bottomPpo2Max = kDecoPpo2MaxDefault,
  // Other gases held to that limit too (#541).
  Set<DiveGasMix> bottomLimitedGases = const {},
}) {
  assert(initialN2Bar.length == 16, 'initialN2Bar must have 16 elements');
  assert(initialHeBar.length == 16, 'initialHeBar must have 16 elements');
  assert(availableGases.isNotEmpty, 'availableGases must not be empty');

  final steps = planDeco(
    initialN2Bar: initialN2Bar,
    initialHeBar: initialHeBar,
    triggerDepthMeters: triggerDepthMeters,
    gases: availableGases,
    gfLow: gfLow,
    gfHigh: gfHigh,
    ascentRateFastMPerMin: ascentRateFast,
    ascentRateSlowMPerMin: ascentRateSlow,
    decoPpo2MaxBar: decoPpo2Max,
    bottomPpo2MaxBar: bottomPpo2Max,
    bottomLimitedGases: bottomLimitedGases,
  );

  // Decorate each DecoStep with gas volume. Bottom SAC applies until we
  // first hit a flat stop; deco SAC applies from that point on.
  var inDecoZone = false;
  final stops = <AscentStop>[];
  final volumeByGas = <DiveGasMix, double>{};
  var totalTime = Duration.zero;
  for (final step in steps) {
    if (step.isStop) inDecoZone = true;
    final sac = inDecoZone ? sacDeco : sacBottom;
    final avgAmbient = ambientPressureBar(
        (step.depthStartMeters + step.depthEndMeters) / 2.0,
        surfacePressureBar: kStandardAtmosphereBar);
    final minutes = step.duration.inMilliseconds / 60000.0;
    final volumeL = sac * avgAmbient * minutes;
    stops.add(AscentStop(
      depthStartMeters: step.depthStartMeters,
      depthEndMeters: step.depthEndMeters,
      duration: step.duration,
      gas: step.gas,
      volumeLitresConsumed: volumeL,
    ));
    volumeByGas[step.gas] = (volumeByGas[step.gas] ?? 0.0) + volumeL;
    totalTime += step.duration;
  }
  final unsolved = steps.where((s) => s.notCleared);
  return AscentPlan(
    stops: stops,
    totalTime: totalTime,
    volumeByGas: volumeByGas,
    unsolvedStopDepthMeters:
        unsolved.isEmpty ? null : unsolved.first.depthStartMeters,
  );
}
