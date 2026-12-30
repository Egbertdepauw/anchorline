/// Schreiner equation — exponential approach to equilibrium for a
/// single tissue compartment over a single time interval.
///
/// Returns the new compartment load (bar) given:
/// - [currentLoadBar] — the existing dissolved inert-gas partial pressure
/// - [inertGasPartialPressureBar] — what's currently being breathed (PaN2 or PaHe)
/// - [halfTimeMin] — the compartment's half-time for this gas
/// - [intervalSeconds] — elapsed time in this state; fractional for
///   sub-second sample intervals (a Petrel can log every 500 ms)
///
/// For a constant-depth segment: P(t) = Pi + (P0 − Pi) × exp(−k·t)
/// where k = ln(2) / halfTime.
library;

import 'dart:math';

import 'tissue_model.dart';

double loadCompartment({
  required double currentLoadBar,
  required double inertGasPartialPressureBar,
  required double halfTimeMin,
  required num intervalSeconds,
}) {
  if (intervalSeconds <= 0) return currentLoadBar;
  final k = ln2 / (halfTimeMin * 60.0);
  final t = intervalSeconds.toDouble();
  return inertGasPartialPressureBar +
      (currentLoadBar - inertGasPartialPressureBar) * exp(-k * t);
}

/// Loads all 16 compartments in [pN2] and [pHe] (bar) for [intervalSeconds]
/// of breathing [inertN2Bar] and [inertHeBar]. Changes both lists in place:
/// callers step through a whole dive, and pass a copy when they need to keep
/// the old state.
///
/// Takes the inert pressures ready-made because callers derive them
/// differently: a logged CCR dive from the measured loop ppO2, a plan from
/// its setpoint (see gas_pressures.dart).
void advanceTissues({
  required List<double> pN2,
  required List<double> pHe,
  required double inertN2Bar,
  required double inertHeBar,
  required num intervalSeconds,
}) {
  for (var c = 0; c < zhl16cTissues.length; c++) {
    pN2[c] = loadCompartment(
      currentLoadBar: pN2[c],
      inertGasPartialPressureBar: inertN2Bar,
      halfTimeMin: zhl16cTissues[c].halfTimeN2Min,
      intervalSeconds: intervalSeconds,
    );
    pHe[c] = loadCompartment(
      currentLoadBar: pHe[c],
      inertGasPartialPressureBar: inertHeBar,
      halfTimeMin: zhl16cTissues[c].halfTimeHeMin,
      intervalSeconds: intervalSeconds,
    );
  }
}
