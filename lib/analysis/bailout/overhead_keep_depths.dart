/// Depths a logged overhead route must keep as vertices (#417, spec 2.3).
///
/// [routeFromSamples] smooths the logged profile; a stage dropped just past a
/// gas's switch depth would vanish if the smoothing could step over it. The
/// planner places a deco gas at `min(standardSwitchDepth, ppo2SwitchDepth)`,
/// so those are the depths to keep. Pure Dart.
library;

import 'dart:math' show min;

import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;

import '../deco/deco_planner.dart' show standardSwitchDepth;
import '../deco/ppo2_limits.dart' show ppo2SwitchDepth;
import 'standard_mixes.dart'
    show kO2, kTx2135, kTx3525, minimalDecoGasesForDepth;

/// The switch depths of the deco gases the bailout may use.
///
/// With [userBailoutTanks] the diver's own gases; without them every gas the
/// standard-gas planner can pick (its minimal ladder plus the escalation
/// gases), since which of them survive its pruning isn't known before the
/// route exists. A depth that turns out unused only keeps one extra vertex.
List<double> stageSwitchDepths({
  required List<DiveGasMix> userBailoutTanks,
  required double maxDepthMeters,
  required double decoPpo2Max,
  // The diver's limit for the bottom gas (#541): a gas the exit could start on
  // is placed by this one, so its depth is kept as well.
  double? bottomPpo2Max,
}) {
  final gases = userBailoutTanks.isNotEmpty
      ? userBailoutTanks
      : [
          ...minimalDecoGasesForDepth(maxDepthMeters),
          kTx2135,
          kTx3525,
          kO2,
        ];
  final depths = <double>{};
  for (final g in gases) {
    if (g.oxygenPercent <= 0) continue;
    final m = min(standardSwitchDepth(g), ppo2SwitchDepth(g, decoPpo2Max));
    if (m > 0) depths.add(m);
    if (bottomPpo2Max != null) {
      final limited = min(m, ppo2SwitchDepth(g, bottomPpo2Max));
      if (limited > 0) depths.add(limited);
    }
  }
  return depths.toList()..sort();
}
