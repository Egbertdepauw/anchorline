/// Bühlmann ZH-L16C + Erik-Baker-GF deco planner. Pure function over an
/// initial tissue state + ambient model. Output: every leg of the ascent
/// from the trigger depth to the surface, including all 3m holds. No
/// gas-volume math here — that lives in the bailout layer.
library;

import 'dart:math';

import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;
import 'deco_step.dart';
import 'gas_pressures.dart';
import 'schreiner.dart';
import 'tissue_model.dart';

const double _surfaceAtmBar = 1.013;

/// A gas switch holds one minute on the new gas.
const int _switchHoldSec = 60;

/// Returns the list of [DecoStep]s the diver must execute to surface safely,
/// from the trigger depth to 0 m. A no-stop dive gets a direct ascent at the
/// fast rate with its gas-switch holds (#291); [decoRequired] tells the two
/// apart. Empty only when the trigger depth is 0.
///
/// [initialN2Bar], [initialHeBar]: 16-element lists, tissue pressures at the
///   trigger point (bar).
/// [triggerDepthMeters]: depth (m) the diver was at when bailout was triggered.
/// [gases]: bottom-mix-first, deco gases follow in ascending O2 %.
/// [gfLow], [gfHigh]: gradient factors (1..100).
/// [ascentRateFastMPerMin]: m/min from trigger depth to first stop.
/// [ascentRateSlowMPerMin]: m/min between stops.
///
/// Gas choice follows [standardSwitchDepth], a conventional table, not a
/// PPO₂ limit: there is no limit to pass (#305). The bailout planner reports
/// a gas used above its limit ([ppo2Warnings] in bailout_planner.dart).
List<DecoStep> planDeco({
  required List<double> initialN2Bar,
  required List<double> initialHeBar,
  required double triggerDepthMeters,
  required List<DiveGasMix> gases,
  required int gfLow,
  required int gfHigh,
  required int ascentRateFastMPerMin,
  required int ascentRateSlowMPerMin,
  // CCR: when > 0.1, the diver is on the loop. Inert pp values fall to
  // (ambient - waterVapour - setpoint) × dilInerts/Σ-inerts instead of
  // gas-fraction-times-inhaled — same lever the replay engine uses.
  // 0 (default) = open circuit, original bailout behaviour.
  double setpointBar = 0.0,
  // Optional second loop SP applied when depth > [decoSwitchDepthMeters].
  // When null, [setpointBar] is used at every depth (legacy behaviour).
  // Use case: a deep dive with bottom SP 1.3 may want the high "deco"
  // SP (e.g. 1.5) only on the shallow part of the ascent — typically
  // 36 m or shallower. Passing ascentSetpointBar=0.7, decoSwitchDepth=36
  // means depths > 36 m use 0.7, ≤ 36 m use [setpointBar].
  double? ascentSetpointBar,
  double decoSwitchDepthMeters = 0.0,
  // Where deco "ends" — the diver surfaces directly from this stop
  // rather than continuing to 3 m. Time at this stop extends to compensate.
  // Default 3.0 = original behaviour.
  double lastStopDepthMeters = 3.0,
}) {
  double spAt(double depth) {
    if (ascentSetpointBar != null && depth > decoSwitchDepthMeters) {
      return ascentSetpointBar;
    }
    return setpointBar;
  }
  assert(initialN2Bar.length == 16);
  assert(initialHeBar.length == 16);
  assert(gases.isNotEmpty);

  // ── Phase 1: find first stop depth ────────────────────────────────────
  // Walk a scratch copy of the tissues up at the FAST ascent rate in 1m
  // steps. At each metre, after advancing the tissues, check whether the
  // ceiling at [gfFraction] breaches the next metre. Returns the depth
  // where it does, or 0 when the walk reaches the surface.
  final pN2 = List<double>.from(initialN2Bar);
  final pHe = List<double>.from(initialHeBar);
  final depth0 = triggerDepthMeters;

  double breachDepth(double gfFraction) {
    for (var c = 0; c < 16; c++) {
      pN2[c] = initialN2Bar[c];
      pHe[c] = initialHeBar[c];
    }
    // Same timing and gas-switch holds as the ascent Phase 2a emits, so
    // the no-stop test credits no more off-gassing than the plan does.
    var prev = _bestGasAtSwitchDepth(gases: gases, depthMeters: depth0);
    double exactSec = 0;
    int emittedSec = 0;
    double depth = triggerDepthMeters;
    while (depth > 0) {
      final nextDepth = max(0.0, depth - 1.0);
      final gas = _bestGasAtSwitchDepth(gases: gases, depthMeters: depth);
      if (gas != prev) {
        _advanceOneStep(
          pN2: pN2,
          pHe: pHe,
          gas: gas,
          ambientBar: _surfaceAtmBar + depth / 10.0,
          intervalSeconds: _switchHoldSec,
          setpointBar: spAt(depth),
        );
        prev = gas;
      }
      final avgAmbient = _surfaceAtmBar + (depth + nextDepth) / 20.0;
      exactSec += (depth - nextDepth) / ascentRateFastMPerMin * 60;
      final secs = exactSec.round() - emittedSec;
      emittedSec += secs;
      _advanceOneStep(
        pN2: pN2,
        pHe: pHe,
        gas: gas,
        ambientBar: avgAmbient,
        intervalSeconds: secs,
        setpointBar: spAt(depth),
      );
      final ceiling = _ceilingMetersFor(
        pN2: pN2,
        pHe: pHe,
        gfFraction: gfFraction,
      );
      if (ceiling > nextDepth) return depth;
      depth = nextDepth;
    }
    return 0.0;
  }

  // No-stop test at GF High: a direct ascent that never breaches the GF
  // High ceiling needs no stop, as on a Shearwater NDL (#295). Only when
  // it does is the first stop placed by GF Low.
  final highBreach = breachDepth(gfHigh / 100.0);
  // max() keeps a stop when an inverted pair (GF Low > GF High) would
  // otherwise find none at GF Low. A no-stop dive keeps depth 0: the
  // ascent below then runs straight to the surface.
  final depth =
      highBreach <= 0 ? 0.0 : max(breachDepth(gfLow / 100.0), highBreach);

  // Round up to a 3 m stop. Then clamp: if the user wants their last
  // stop at e.g. 6 m, a borderline dive whose deepest stop would have
  // been 3 m must surface from 6 m instead (the extra time gets
  // absorbed at the deeper hold). A no-stop dive keeps 0: Phase 2a then
  // ascends to the surface and Phase 2b has nothing left to do.
  var firstStopDepth =
      depth <= 0 ? 0.0 : ((depth / 3).ceil() * 3).toDouble();
  if (firstStopDepth > 0 && firstStopDepth < lastStopDepthMeters) {
    firstStopDepth = lastStopDepthMeters;
  }

  // ── Phase 2: walk from the trigger depth with clean tissues ───────────
  // Phase 1 mutated pN2/pHe just to find the breach; re-initialise so the
  // recorded steps reflect actual breathing from the trigger forward.
  for (var c = 0; c < 16; c++) {
    pN2[c] = initialN2Bar[c];
    pHe[c] = initialHeBar[c];
  }

  final steps = <DecoStep>[];

  // The most recently breathed gas. Used to detect gas-change events as
  // the diver ascends through successive switch depths — every such
  // change emits a flat 1-minute hold at the switch depth before the
  // ascent continues, matching standard tech-diving practice.
  // Initialised to whatever gas the diver was on at trigger (the same
  // gas the planner would pick at trigger depth), so the first iteration
  // never fires a spurious hold.
  DiveGasMix prevGas = _bestGasAtSwitchDepth(
    gases: gases,
    depthMeters: triggerDepthMeters,
  );
  const switchHoldSec = _switchHoldSec;

  // Phase 2a: trigger → first stop, fast rate, 1m / step. Each leg gets
  // the rounded travel time so far minus what was already emitted, so
  // the whole leg runs at the set rate instead of rounding each metre
  // (18 m/min would otherwise become 20).
  double currentDepth = triggerDepthMeters;
  double travelExactSec = 0;
  int travelEmittedSec = 0;
  while (currentDepth > firstStopDepth) {
    final nextDepth = max(firstStopDepth, currentDepth - 1.0);
    final gas =
        _bestGasAtSwitchDepth(gases: gases, depthMeters: currentDepth);
    // Gas switch detected — emit a 1-min flat hold at this depth on
    // the new gas BEFORE continuing the ascent. Advance the tissue
    // model the same minute.
    if (gas != prevGas) {
      final ambient = _surfaceAtmBar + currentDepth / 10.0;
      _advanceOneStep(
        pN2: pN2,
        pHe: pHe,
        gas: gas,
        ambientBar: ambient,
        intervalSeconds: switchHoldSec,
        setpointBar: spAt(currentDepth),
      );
      steps.add(DecoStep(
        depthStartMeters: currentDepth,
        depthEndMeters: currentDepth,
        duration: const Duration(seconds: switchHoldSec),
        gas: gas,
        gasSwitchOnly: true,
      ));
    }
    final avgAmbient = _surfaceAtmBar + (currentDepth + nextDepth) / 20.0;
    travelExactSec += (currentDepth - nextDepth) / ascentRateFastMPerMin * 60;
    final secs = travelExactSec.round() - travelEmittedSec;
    travelEmittedSec += secs;
    _advanceOneStep(
      pN2: pN2,
      pHe: pHe,
      gas: gas,
      ambientBar: avgAmbient,
      intervalSeconds: secs,
      setpointBar: spAt(currentDepth),
    );
    steps.add(DecoStep(
      depthStartMeters: currentDepth,
      depthEndMeters: nextDepth,
      duration: Duration(seconds: secs),
      gas: gas,
    ));
    prevGas = gas;
    currentDepth = nextDepth;
  }

  // Phase 2b: 3m stop ladder. At each stop, hold until the ceiling clears
  // the next stop depth under the linearly-interpolated GF, then ascend
  // one 3m increment at the slow rate.
  const stopStepSec = 60;
  const stopSafetyCap = 600; // 10h per stop — runaway protection.

  while (currentDepth > 0) {
    final candidateNext = currentDepth - 3.0;
    // Skip stops that fall *between* the user's chosen last-stop depth
    // and the surface — go straight up from the last allowed stop. The
    // hold at the previous stop naturally extends because the ceiling
    // has to clear 0 m instead of the next 3 m increment.
    final nextStop =
        candidateNext < lastStopDepthMeters && candidateNext > 0
            ? 0.0
            : max(0.0, candidateNext);
    // A stop is left once the tissues tolerate the next stop under the
    // GF that applies there (Baker; Subsurface does the same), #295.
    final gfFractionNext = gradientFactorAt(
      depthMeters: nextStop,
      firstStopDepthMeters: firstStopDepth,
      gfLow: gfLow,
      gfHigh: gfHigh,
    );
    final stopGas =
        _bestGasAtSwitchDepth(gases: gases, depthMeters: currentDepth);
    // A gas change is happening at this stop boundary when stopGas
    // differs from whatever the diver was last breathing. Even on
    // a stop the deco planner wouldn't otherwise hold at (ceiling
    // already clears next stop), we force a minimum 1-minute hold
    // here for the reg swap.
    final isGasSwitchStop = stopGas != prevGas;

    // Gate gas selection by the deepest point of the leg, not midpoint —
    // ensures the breathed gas is safe at every depth on the way up.
    final ascentGas =
        _bestGasAtSwitchDepth(gases: gases, depthMeters: currentDepth);
    final legSecs =
        ((currentDepth - nextStop) / ascentRateSlowMPerMin * 60).round();
    final legAmbient = _surfaceAtmBar + (currentDepth + nextStop) / 20.0;
    void travelLeg(List<double> n2, List<double> he) => _advanceOneStep(
          pN2: n2,
          pHe: he,
          gas: ascentGas,
          ambientBar: legAmbient,
          intervalSeconds: legSecs,
          setpointBar: spAt(currentDepth),
        );
    // The next stop must be tolerated now AND on arrival: tissues can
    // still load on the way up (Subsurface checks the trial ascent too).
    bool nextStopClears() {
      if (_ceilingMetersFor(pN2: pN2, pHe: pHe, gfFraction: gfFractionNext) >
          nextStop + 1e-6) {
        return false;
      }
      final n2 = List<double>.from(pN2);
      final he = List<double>.from(pHe);
      travelLeg(n2, he);
      return _ceilingMetersFor(pN2: n2, pHe: he, gfFraction: gfFractionNext) <=
          nextStop + 1e-6;
    }

    void holdOneMinute() => _advanceOneStep(
          pN2: pN2,
          pHe: pHe,
          gas: stopGas,
          ambientBar: _surfaceAtmBar + currentDepth / 10.0,
          intervalSeconds: stopStepSec,
          setpointBar: spAt(currentDepth),
        );

    var minutesHeld = 0;
    // A switch hold that deco itself didn't need doesn't make this a
    // deco dive (#291).
    final decoNeedsStop = !nextStopClears();
    // The reg swap comes first, so the clearance check below sees the
    // tissues after a minute on the new gas (which may load helium).
    if (isGasSwitchStop) {
      holdOneMinute();
      minutesHeld = 1;
    }
    while (minutesHeld < stopSafetyCap && !nextStopClears()) {
      holdOneMinute();
      minutesHeld++;
    }
    if (minutesHeld > 0) {
      steps.add(DecoStep(
        depthStartMeters: currentDepth,
        depthEndMeters: currentDepth,
        duration: Duration(minutes: minutesHeld),
        gas: stopGas,
        gasSwitchOnly: !decoNeedsStop && minutesHeld == 1,
        notCleared: minutesHeld >= stopSafetyCap && !nextStopClears(),
      ));
    }

    if (nextStop < currentDepth) {
      travelLeg(pN2, pHe);
      steps.add(DecoStep(
        depthStartMeters: currentDepth,
        depthEndMeters: nextStop,
        duration: Duration(seconds: legSecs),
        gas: ascentGas,
      ));
    }
    prevGas = stopGas;
    currentDepth = nextStop;
  }

  return steps;
}

/// Worst-compartment ceiling in metres at the given tissue state and GF.
/// Erik-Baker GF reduction of the Bühlmann M-line.
double _ceilingMetersFor({
  required List<double> pN2,
  required List<double> pHe,
  required double gfFraction,
}) {
  double worst = 0.0;
  for (var c = 0; c < 16; c++) {
    final totalLoad = pN2[c] + pHe[c];
    final tn2 = pN2[c] / max(totalLoad, 1e-9);
    final tHe = 1.0 - tn2;
    final a = zhl16cTissues[c].aN2 * tn2 + zhl16cTissues[c].aHe * tHe;
    final b = zhl16cTissues[c].bN2 * tn2 + zhl16cTissues[c].bHe * tHe;
    // Erik Baker: P_amb_tol = (P_t − a·GF) × b / (b + GF·(1 − b))
    // Equivalent to b(1−GF) + GF. The "1 − GF + GF·b" form some sources
    // print is the *swap* — it gives GF=30 and GF=70 reversed ceilings.
    final denom = b + gfFraction * (1.0 - b);
    final pAmbTol = (totalLoad - a * gfFraction) * b / denom;
    final ceilingMeters = (pAmbTol - _surfaceAtmBar) * 10.0;
    if (ceilingMeters > worst) worst = ceilingMeters;
  }
  return worst;
}

/// Standard "switch to this gas at this depth" table — tech-diving
/// convention, rounded conservatively to 3 m stop boundaries.
///
/// These are NOT raw MOD@1.6 values. They are ascent-side switch points
/// that the diver memorises and applies, often a metre or two shallower
/// than the gas's theoretical MOD so the switch lands on a stop the
/// deco planner would emit anyway.
///
/// The bailout planner uses these to (a) decide which gas to breathe at
/// each ascent depth and (b) emit a flat 1-minute hold every time the
/// gas actually changes — even on an otherwise no-deco ascent.
///
/// Unknown / custom mixes fall back to MOD-based depth (PPO2 limit
/// 1.6 for O₂-rich gases, 1.4 for He-bearing gases), rounded DOWN to
/// the nearest 3 m stop. Acceptable for unusual mixes but not the
/// canonical table value.
double standardSwitchDepth(DiveGasMix gas) {
  // A gas without oxygen (He-only diluent) has no switch depth: dividing by
  // its fraction below is infinity, which cannot be floored. 0 means it is
  // never chosen on an ascent.
  if (gas.oxygenPercent <= 0) return 0;
  const table = <(int, int), double>{
    (100, 0): 6,
    (50, 0): 21,
    (32, 0): 33,
    (35, 25): 36,
    (21, 35): 57,
    (18, 45): 66,
    (15, 55): 75,
    (12, 65): 90,
  };
  final hit = table[(gas.oxygenPercent, gas.heliumPercent)];
  if (hit != null) return hit;

  // Fallback for non-standard mixes. He-bearing gases use the tighter
  // PPO2=1.4 limit (typical "deep" working limit); non-He deco gases
  // use 1.6.
  final ppo2Cap = gas.heliumPercent > 0 ? 1.4 : 1.6;
  final mod = (ppo2Cap / (gas.oxygenPercent / 100.0) - 1.0) * 10.0;
  final stop = (mod / 3.0).floor() * 3.0;
  return stop.clamp(3.0, 90.0);
}

/// Pick the richest gas in [gases] safe to breathe at [depthMeters]
/// under the standard-switch-depth table. A gas is "safe" when its
/// switch depth ≥ the current depth (i.e. the diver has reached the
/// depth at which this gas becomes the right choice).
///
/// Fallback when nothing qualifies (the diver is deeper than ALL their
/// gases' switch depths — rare bailout-from-bottom scenario): the
/// lowest-O₂ gas in the list, as the most-depth-tolerant option. The
/// caller knows the diver breathes what they have in this degenerate
/// case; the planner doesn't try to second-guess.
DiveGasMix _bestGasAtSwitchDepth({
  required List<DiveGasMix> gases,
  required double depthMeters,
}) {
  DiveGasMix? best;
  for (final m in gases) {
    if (m.oxygenPercent <= 0 || standardSwitchDepth(m) < depthMeters) continue;
    if (best == null || m.oxygenPercent > best.oxygenPercent) best = m;
  }
  if (best != null) return best;
  return gases.reduce((a, b) => a.oxygenPercent < b.oxygenPercent ? a : b);
}

/// The gradient factor at [depthMeters] (as a fraction): GF Low at the
/// first stop and deeper, rising linearly to GF High at the surface.
///
/// This is Erik Baker's anchoring, used by Shearwater ("GF High: the
/// fraction of the M-value not to exceed at surfacing") and Subsurface.
/// Until #295 the planner reached GF High at the last stop instead, which
/// allowed higher gradients at the stops above it than those planners.
double gradientFactorAt({
  required double depthMeters,
  required double firstStopDepthMeters,
  required int gfLow,
  required int gfHigh,
}) {
  if (firstStopDepthMeters <= 0) return gfHigh / 100.0;
  final frac = ((firstStopDepthMeters - depthMeters) / firstStopDepthMeters)
      .clamp(0.0, 1.0);
  return (gfLow + (gfHigh - gfLow) * frac) / 100.0;
}

/// Advance all 16 N2/He compartments [intervalSeconds] at [ambientBar] on [gas].
void _advanceOneStep({
  required List<double> pN2,
  required List<double> pHe,
  required DiveGasMix gas,
  required double ambientBar,
  required int intervalSeconds,
  double setpointBar = 0.0,
}) {
  final (paN2, paHe) = inertPartialPressures(
    ambientBar: ambientBar,
    mix: gas,
    setpointBar: setpointBar,
  );
  for (var c = 0; c < 16; c++) {
    pN2[c] = loadCompartment(
      currentLoadBar: pN2[c],
      inertGasPartialPressureBar: paN2,
      halfTimeMin: zhl16cTissues[c].halfTimeN2Min,
      intervalSeconds: intervalSeconds,
    );
    pHe[c] = loadCompartment(
      currentLoadBar: pHe[c],
      inertGasPartialPressureBar: paHe,
      halfTimeMin: zhl16cTissues[c].halfTimeHeMin,
      intervalSeconds: intervalSeconds,
    );
  }
}
