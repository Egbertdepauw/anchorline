/// Result types for the bailout planner.
///
/// [BailoutResult] is the single value returned by [planBailout].  It carries
/// the full ascent plan plus per-gas usage and a human-readable verdict.
library;

import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;
import '../deco/ppo2_limits.dart' show Ppo2Warning;
import 'ascent_simulator.dart' show AscentStop;
import 'tank_recommender.dart' show TankRecommendation;

export '../deco/ppo2_limits.dart' show Ppo2Warning;

/// Which planning mode was used.
enum BailoutScenario {
  /// User supplied explicit bailout tanks (Scenario A).
  tanksDefined,

  /// No user tanks supplied; planner selects tanks from the catalogue
  /// using standard mixes (Scenario B).
  standardGases,
}

/// Overall verdict for the bailout plan.
enum BailoutVerdict {
  /// All required gas volumes can be satisfied.
  sufficient,

  /// At least one gas has a shortfall, but at least one gas is fine.
  partialShortfall,

  /// A critical gas (or all gases in Scenario B) cannot be covered.
  insufficient,
}

/// Per-gas volume accounting.
class GasUsage {
  /// Total gas required for the ascent (L, at surface pressure).
  final double requiredL;

  /// Total gas available (L).  Null in Scenario B where tanks are
  /// being recommended rather than evaluated.
  final double? availableL;

  /// Tank recommendation produced for Scenario B.  Null in Scenario A.
  final TankRecommendation? recommendedTank;

  const GasUsage({
    required this.requiredL,
    this.availableL,
    this.recommendedTank,
  });
}

/// Where on an overhead exit route the diver picks up a stage (#417).
class StagePickup {
  final DiveGasMix gas;

  /// Depth of the pickup (m): the gas's switch depth on the way out.
  final double depthMeters;

  /// Minutes into the exit when the diver reaches the stage.
  final double minutesIntoExit;

  const StagePickup({
    required this.gas,
    required this.depthMeters,
    required this.minutesIntoExit,
  });
}

/// The complete output of [planBailout].
class BailoutResult {
  /// Which scenario was detected.
  final BailoutScenario scenario;

  /// Total ascent time (all stops + travel legs).
  final Duration totalTime;

  /// Ordered list of ascent legs / deco stops from the simulator.
  final List<AscentStop> stops;

  /// Gas volume accounting keyed by mix.
  final Map<DiveGasMix, GasUsage> perGas;

  /// Overall verdict.
  final BailoutVerdict verdict;

  /// One human-readable line per gas summarising the verdict.
  final List<String> verdictDetails;

  /// Gases breathed above their PPO₂ limit or below the hypoxic floor, one
  /// per gas and direction; empty when every gas is breathable where it is
  /// used. Any warning makes the verdict [BailoutVerdict.insufficient]
  /// (#292).
  final List<Ppo2Warning> ppo2Warnings;

  /// Depth of a stop the bailout gases can't clear (#293); the verdict is
  /// then [BailoutVerdict.insufficient]. Null when the ascent is solved.
  final double? unsolvedStopDepthMeters;

  /// Stages picked up on an overhead exit route, in route order; only gases
  /// the exit breathes. Empty on open water (#417).
  final List<StagePickup> stagePickups;

  /// Time of the route itself, as dived or planned, before any slowing or
  /// holds ([totalTime] is the exit). Null on open water (#417).
  final Duration? routeDuration;

  const BailoutResult({
    required this.scenario,
    required this.totalTime,
    required this.stops,
    required this.perGas,
    required this.verdict,
    required this.verdictDetails,
    this.ppo2Warnings = const [],
    this.unsolvedStopDepthMeters,
    this.stagePickups = const [],
    this.routeDuration,
  });
}
