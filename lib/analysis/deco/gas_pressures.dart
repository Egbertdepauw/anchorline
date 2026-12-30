/// Inert-gas partial-pressure helpers shared by the deco replay engines.
///
/// On open circuit, PN2/PHe are the gas-fraction shares of the inhaled
/// pressure. On a closed circuit with the loop controller holding O2 at
/// `setpointBar`, the inert pressures are the share of (ambient − setpoint
/// − water vapour) divided among the diluent's helium and nitrogen in
/// their natural ratio — the loop is the diluent's inerts on top of pure
/// O2 injected to maintain the setpoint.
library;

import 'dart:math';

import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;
import '../ambient_pressure.dart';

const double waterVapourPressureBar = 0.0627;

/// A setpoint at or below this (bar) means open circuit: no loop is run that
/// low, and an unset setpoint is stored as 0.
const double _openCircuitMaxSetpointBar = 0.1;

/// Whether a leg at [setpointBar] is breathed on the loop. Null is a leg
/// without a setpoint: open circuit.
bool isOnLoop(double? setpointBar) =>
    setpointBar != null && setpointBar > _openCircuitMaxSetpointBar;

/// N2 partial pressure in the lungs at surface equilibrium on air, at the
/// canonical 1.013-bar sea-level surface pressure. Kept as a default for
/// engines + tests that don't carry the dive's actual atmospheric pressure;
/// production replays should call [surfaceEquilibriumN2BarAt] with the
/// value the dive computer recorded.
const double surfaceEquilibriumN2Bar =
    (kStandardAtmosphereBar - waterVapourPressureBar) * 0.79;

/// Pre-dive tissue N2 saturation at an arbitrary surface pressure.
/// Use this when replaying a dive logged at altitude or on a day whose
/// barometric pressure deviates from 1.013 — the Petrel records this on
/// every dive and using it instead of the constant tightens the resulting
/// SurfGF / GF99 values against what Subsurface computes.
double surfaceEquilibriumN2BarAt(double surfacePressureBar) =>
    (surfacePressureBar - waterVapourPressureBar) * 0.79;

/// Returns (paN2, paHe) — the inert-gas partial pressures the diver is
/// actually inhaling at this sample.
///
/// When `setpointBar` ≤ 0.1, the diver is on open circuit; PN2/PHe scale
/// with the gas's own fractions. When `setpointBar` > 0.1, treat the dive
/// as CCR: the loop is `setpointBar` of O2 plus the diluent's inerts
/// scaled to fill the remaining headroom. If the setpoint exceeds what
/// the depth can support (e.g. shallow stops on 1.3 bar), the inerts go
/// to zero — the loop is effectively pure O2.
(double, double) inertPartialPressures({
  required double ambientBar,
  required DiveGasMix mix,
  required double setpointBar,
}) {
  final fO2 = mix.oxygenPercent / 100.0;
  final fHe = mix.heliumPercent / 100.0;
  final fN2 = 1.0 - fO2 - fHe;
  final inhaledPressure = ambientBar - waterVapourPressureBar;

  if (setpointBar <= _openCircuitMaxSetpointBar) {
    return (inhaledPressure * fN2, inhaledPressure * fHe);
  }

  final inertHeadroom = max(0.0, inhaledPressure - setpointBar);
  final fInertTotal = fN2 + fHe;
  if (fInertTotal <= 0.0) {
    return (0.0, 0.0);
  }
  return (
    inertHeadroom * (fN2 / fInertTotal),
    inertHeadroom * (fHe / fInertTotal),
  );
}

/// The ppO₂ (bar) the diver breathes at [ambientBar]: the setpoint on the
/// loop, the gas's own O₂ share on open circuit. A loop can't hold more O₂
/// than the ambient pressure, so a higher setpoint counts as ambient. Uses
/// the same open-circuit rule as [inertPartialPressures], so the tissues and
/// the O₂ exposure of a leg always agree on what is breathed (#297).
double effectivePpo2Bar({
  required double ambientBar,
  required DiveGasMix mix,
  required double setpointBar,
}) =>
    setpointBar <= _openCircuitMaxSetpointBar
        ? mix.oxygenPercent / 100.0 * ambientBar
        : min(setpointBar, ambientBar);

final _air = DiveGasMix(oxygenPercent: 21, heliumPercent: 0, isDiluent: false);

/// Inert pressures for one replayed sample. A merged dive's surface gap
/// (merged_sample_builder's `fillSurface`: depth 0 and a NaN setpoint, which
/// no logged sample has) is breathed on air: its gas index is only the
/// placeholder 0, so replaying it on that gas loaded helium at the surface
/// (#399). A real CCR surface sample has a finite setpoint and keeps its loop.
(double, double) replayInertPressures({
  required double ambientBar,
  required double depthMeters,
  required DiveGasMix mix,
  required double setpointBar,
}) {
  final isSurfaceGap = setpointBar.isNaN && depthMeters <= 0.0;
  return inertPartialPressures(
    ambientBar: ambientBar,
    mix: isSurfaceGap ? _air : mix,
    // Any other NaN setpoint still means open circuit, as before.
    setpointBar: setpointBar.isNaN ? 0.0 : setpointBar,
  );
}
