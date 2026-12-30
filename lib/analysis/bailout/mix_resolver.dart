/// Picks the appropriate bottom-mix gas for a bailout calculation.
///
/// - If the dive's diluent is known AND safe at the maximum depth (PPO2
///   within the bottom limit, END ≤ 39 m), use it verbatim — it's already
///   what the diver's been breathing.
/// - Otherwise take the standard mix nearest in O2 to the config's PPO2
///   target that meets both limits, or the leanest one when none does.
///
/// The depth-safety check on the recorded diluent matters: a CCR diluent
/// can be richer than what's breathable OC at depth (e.g. EAN 50 used as
/// a "diluent" on a shallow-CCR setup, or a misflagged import). Without
/// the gate, the planner inherits an unbreathable bottom mix and falls
/// back to "first gas in the list" — which silently yields a deco-gas
/// plan starting at depth.
library;

import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;
import '../ambient_pressure.dart';
import '../deco/ppo2_limits.dart' show ppo2AtDepth;
import '../end.dart' show endMeters;
import 'standard_mixes.dart';

/// Hard PPO2 cap for selecting / accepting a bottom mix at [maxDepthMeters].
/// Per the user's convention: ≤ 65 m → 1.6 bar, > 65 m → 1.5 bar (the
/// deeper window narrows the working PPO2 so the bottom mix stays
/// breathable on the very deepest moment of the dive).
double bottomPpo2Limit(double maxDepthMeters) =>
    maxDepthMeters > 65 ? 1.5 : 1.6;

/// The highest ppO₂ (bar) a bailout tank may have at maximum depth when the
/// diluent is bailout-capable and the diver set no limit of their own (#305,
/// #541).
const double kBailoutCapableTankPpo2Max = 1.4;

DiveGasMix resolveBottomMix({
  required DiveGasMix? recordedDiluent,
  required double maxDepthMeters,
  required bool bailoutCapableDiluent,
  // The diver's own maximum (#541); null keeps [bottomPpo2Limit].
  double? bottomPpo2Max,
}) {
  final ambientBar = ambientPressureBar(maxDepthMeters,
      surfacePressureBar: kPpo2TableSurfaceBar);
  final ppo2Limit = bottomPpo2Max ?? bottomPpo2Limit(maxDepthMeters);
  double endOf(DiveGasMix mix) => endMeters(
        depthMeters: maxDepthMeters,
        o2Fraction: mix.oxygenPercent / 100.0,
        heFraction: mix.heliumPercent / 100.0,
        countsOxygen: true,
      );

  if (recordedDiluent != null) {
    final ppo2 = ppo2AtDepth(recordedDiluent, maxDepthMeters);
    final end = endOf(recordedDiluent);
    // Use the diluent verbatim only when it's breathable AND narcotic
    // enough at the deepest point.
    if (ppo2 <= ppo2Limit && end <= kEndMaxMetres) return recordedDiluent;
    // Otherwise fall through to the snap.
  }

  final ppo2Target = bailoutCapableDiluent ? kPpo2MaxBailoutDiluent : kPpo2MaxBottomMix;
  final optO2 = ppo2Target / ambientBar;

  final candidates = bailoutCapableDiluent ? kBailoutDiluentBottomMixes : kBottomMixes;
  DiveGasMix? best;
  double bestDelta = double.infinity;
  for (final mix in candidates) {
    final fO2 = mix.oxygenPercent / 100.0;
    final ppo2 = ppo2AtDepth(mix, maxDepthMeters);
    final end = endOf(mix);
    if (ppo2 > ppo2Limit) continue;
    if (end > kEndMaxMetres) continue;
    final delta = (fO2 - optO2).abs();
    if (delta < bestDelta) {
      best = mix;
      bestDelta = delta;
    }
  }
  best ??= candidates.last;
  return best;
}
