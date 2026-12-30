/// The last check before a plan is computed (#299). The editors reject bad
/// input as it is typed, but a draft written elsewhere, an old saved plan or a
/// settings value can still carry a NaN depth or a gas over 100 %, and the
/// planner would throw or loop on it.
library;

import '../../data/models/dive_plan.dart';

bool _bad(double v) => !v.isFinite || v < 0;

/// Why the inputs cannot be planned, or null when they can. The first problem
/// found is returned, worded for the diver.
String? validatePlanInputs({
  required List<DivePlanGas> gases,
  required List<DivePlanSegment> segments,
  required List<DivePlanBailoutBottle> bailout,
  required int ascentRateFastMpm,
  required int ascentRateSlowMpm,
  required int descentRateMpm,
  required double bottomSetpoint,
  required double transitSetpoint,
  required double decoSetpoint,
  required double lastStopDepthMeters,
  required double decoSwitchDepthMeters,
  required int ocSacLPerMin,
}) {
  for (final g in gases) {
    if (g.oxygenPercent < 1 || g.oxygenPercent > 100) {
      return 'A gas needs 1–100 % O₂.';
    }
    if (g.heliumPercent < 0) return "A gas can't have negative helium.";
    if (g.oxygenPercent + g.heliumPercent > 100) {
      return "A gas can't have O₂ + He over 100 %.";
    }
  }
  for (final s in segments) {
    if (_bad(s.depthMeters)) return 'A segment depth must be 0 m or more.';
    if (s.durationMinutes < 0) return 'A segment duration must be 0 min or more.';
    final sp = s.setpoint;
    if (sp != null && _bad(sp)) return 'A segment setpoint must be 0 or more.';
  }
  // A switch after the last level is a switch on the ascent, which starts
  // at that level: one deeper is never reached, and placing it anywhere
  // else would plan a switch the diver didn't set (#296).
  final lastTimed = segments.lastIndexWhere((s) => s.durationMinutes > 0);
  if (lastTimed >= 0) {
    final endDepth = segments[lastTimed].depthMeters;
    for (final s in segments.skip(lastTimed + 1)) {
      if (s.depthMeters > endDepth) {
        return 'A gas switch after the last level must be at or above '
            'its depth.';
      }
    }
  }
  for (final b in bailout) {
    if (!b.waterCapacityL.isFinite || b.waterCapacityL <= 0) {
      return 'A bailout bottle needs a size above 0 L.';
    }
    if (b.fillPressureBar <= 0) {
      return 'A bailout bottle needs a pressure above 0 bar.';
    }
  }
  if (ascentRateFastMpm <= 0 ||
      ascentRateSlowMpm <= 0 ||
      descentRateMpm <= 0) {
    return 'Ascent and descent rates must be above 0 m/min.';
  }
  if (_bad(bottomSetpoint) || _bad(transitSetpoint) || _bad(decoSetpoint)) {
    return 'Setpoints must be 0 or more.';
  }
  if (_bad(lastStopDepthMeters) || _bad(decoSwitchDepthMeters)) {
    return 'Stop depths must be 0 m or more.';
  }
  if (ocSacLPerMin < 0) return 'SAC must be 0 or more.';
  return null;
}
