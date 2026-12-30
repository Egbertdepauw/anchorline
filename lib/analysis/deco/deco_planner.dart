/// Bühlmann ZH-L16C + Erik-Baker-GF deco planner. Pure function over an
/// initial tissue state + ambient model. Output: every leg of the ascent
/// from the trigger depth to the surface, including all 3m holds. No
/// gas-volume math here — that lives in the bailout layer.
library;

import 'dart:math';

import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;
import '../ambient_pressure.dart';
import '../mod.dart';
import 'deco_step.dart';
import 'gas_pressures.dart';
import 'ppo2_limits.dart';
import 'schreiner.dart';
import 'tissue_model.dart';

/// A plan has no recorded surface pressure, so it uses the standard one.
double _ambientBar(double depthMeters) => ambientPressureBar(depthMeters,
    surfacePressureBar: kStandardAtmosphereBar);

/// A gas switch holds one minute on the new gas.
const int _switchHoldSec = 60;

/// A gas change the diver sets for the ascent: [gas] from [depthMeters]
/// up. A CCR diluent change set as a 0-minute plan segment is one.
typedef GasSwitch = ({double depthMeters, DiveGasMix gas});

/// Part of a rise with its own pace, see `travelPieces` of [planDeco].
typedef TravelPiece = ({double fromMeters, double toMeters, double seconds});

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
/// On open circuit a gas is breathable at a depth when its ppO₂ there is
/// between [kMinBreathablePpo2] and [decoPpo2MaxBar] (#292). The
/// [standardSwitchDepth] table is a preference inside that range: a gas
/// switches at the shallower of its table depth and its [ppo2SwitchDepth].
/// The bottom gas ([startGas], else the first gas) is held to
/// [bottomPpo2MaxBar] instead: it is the gas the diver is already on. A gas
/// must stay above the floor to the shallow end of every leg breathed on
/// it, so the ascent is also cut where a gas turns hypoxic, below the last
/// stop too. When no gas is breathable on a leg the least bad one is used
/// (never a hypoxic one while another is not), and [decoStepPpo2Warnings]
/// reports it. On the loop (CCR) the diluent is not breathed at its own
/// ppO₂, so the table alone applies.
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
  // The gas the diver is breathing at the trigger. When it differs from
  // the gas the ascent uses there, the ascent opens with a switch hold
  // (#299). Null: the diver is already on that gas, as on a bailout,
  // where going onto it is the bailout itself.
  DiveGasMix? startGas,
  // Gas changes the diver set, used instead of the [standardSwitchDepth]
  // table when not empty: below every switch the diver stays on
  // [startGas] (or the first gas).
  List<GasSwitch> gasSwitches = const [],
  // Highest ppO₂ an OC gas may be switched to on the ascent (#292).
  double decoPpo2MaxBar = kDecoPpo2MaxDefault,
  // Highest ppO₂ for the bottom gas on open circuit.
  double bottomPpo2MaxBar = kDecoPpo2MaxDefault,
  // Gases other than the bottom gas that are held to [bottomPpo2MaxBar] too,
  // where it is the stricter limit (#541).
  Set<DiveGasMix> bottomLimitedGases = const {},
  // A gas the diver doesn't have yet: usable only at or above the depth
  // given here (an overhead exit, where a stage is picked up on the way
  // out, #417). A gas not in the map is usable at every depth. Empty: all
  // gases everywhere, the open-water behaviour.
  Map<DiveGasMix, double> gasMaxDepthMeters = const {},
  // How the diver gets from one depth up to another when that isn't up to
  // the ascent rate: the last part of an overhead exit can be a long passage
  // that slopes up gently (#426). The pieces run from the first depth to the
  // second, each at its own depth, so a flat stretch isn't counted at the
  // average depth of the whole leg (#433). Null: open water.
  List<TravelPiece> Function(double fromMeters, double toMeters)? travelPieces,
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

  // Open circuit throughout: the gases are breathed as they are, so the
  // ppO₂ limits apply to them.
  final openCircuit = setpointBar <= 0.1 &&
      (ascentSetpointBar == null || ascentSetpointBar <= 0.1);
  // The OC ppO₂ limits apply only to the gases the planner picks.
  final ocLimits = openCircuit && gasSwitches.isEmpty;
  final bottomGas = startGas ?? gases.first;
  double maxFor(DiveGasMix g) =>
      ocGasMaxPpo2(g,
          bottomGas: bottomGas,
          bottomPpo2Max: bottomPpo2MaxBar,
          decoPpo2Max: decoPpo2MaxBar,
          bottomLimitedGases: bottomLimitedGases);
  double switchDepthOf(DiveGasMix g) => openCircuit
      ? min(standardSwitchDepth(g), ppo2SwitchDepth(g, maxFor(g)))
      : standardSwitchDepth(g);

  // The gas for the leg from [depth] up to [to] (a hold when they are
  // equal).
  DiveGasMix gasAt(double depth, [double? to]) {
    final usable = gasMaxDepthMeters.isEmpty
        ? gases
        : gases
            .where((g) => (gasMaxDepthMeters[g] ?? double.infinity) >= depth - 1e-9)
            .toList();
    if (gasSwitches.isEmpty) {
      return openCircuit
          ? _bestOcGasAt(
              gases: usable,
              fromMeters: depth,
              toMeters: to ?? depth,
              switchDepthOf: switchDepthOf,
              maxFor: maxFor)
          : _bestGasAtSwitchDepth(gases: usable, depthMeters: depth);
    }
    GasSwitch? best;
    for (final s in gasSwitches) {
      if (s.depthMeters >= depth &&
          (best == null || s.depthMeters <= best.depthMeters)) {
        best = s;
      }
    }
    return best?.gas ?? startGas ?? gases.first;
  }

  // Every depth where the gas can change. The ascent is cut at each, so
  // the switch and its hold happen at that depth, not at the next metre
  // or stop below it (#296).
  final switchDepths = <double>{
    if (gasSwitches.isEmpty)
      for (final g in gases) switchDepthOf(g)
    else
      for (final s in gasSwitches) s.depthMeters,
    // Where a gas turns hypoxic: the diver must be off it by then (#292).
    if (ocLimits)
      for (final g in gases) hypoxicDepth(g),
  }.where((d) => d > 0).toList();

  // Opens a hold on the new gas when the gas for the leg from [depth] to
  // [to] differs. Returns whether it did.
  bool switchAt(_Ascent a, double depth, double to, List<DecoStep>? out) {
    final gas = gasAt(depth, to);
    if (gas == a.gas) return false;
    a.gas = gas;
    a.advance(gas, _ambientBar(depth), _switchHoldSec, spAt(depth));
    out?.add(DecoStep(
      depthStartMeters: depth,
      depthEndMeters: depth,
      duration: const Duration(seconds: _switchHoldSec),
      gas: gas,
      gasSwitchOnly: true,
    ));
    return true;
  }

  // One ascent leg on the current gas. Its time is the rounded travel
  // time so far minus what was already emitted, so a whole ascent runs at
  // the set rate instead of rounding each leg (18 m/min would otherwise
  // become 20).
  void leg(_Ascent a, double from, double to, int rate, List<DecoStep>? out) {
    if (travelPieces == null) {
      final secs = a.travel((from - to) / rate * 60);
      a.advance(a.gas, _ambientBar((from + to) / 2.0), secs, spAt(from));
      out?.add(DecoStep(
        depthStartMeters: from,
        depthEndMeters: to,
        duration: Duration(seconds: secs),
        gas: a.gas,
      ));
      return;
    }
    for (final p in travelPieces(from, to)) {
      final span = p.fromMeters - p.toMeters;
      final secs = a.travel(max(span / rate * 60, p.seconds));
      // Tissues load a minute at a time along a long piece.
      for (var done = 0; done < secs; done += 60) {
        final part = min(60, secs - done);
        final mid = p.fromMeters - span * (done + part / 2) / secs;
        a.advance(a.gas, _ambientBar(mid), part, spAt(from));
      }
      out?.add(DecoStep(
        depthStartMeters: p.fromMeters,
        depthEndMeters: p.toMeters,
        duration: Duration(seconds: secs),
        gas: a.gas,
      ));
    }
  }

  // The fast ascent moves a metre at a time on whole metres, and stops at
  // every switch depth on the way, never below [floor].
  double nextFastDepth(double depth, double floor) {
    var next = max(0.0, ((depth - 1e-9).ceil() - 1).toDouble());
    for (final s in switchDepths) {
      if (s < depth && s > next) next = s;
    }
    return max(next, floor);
  }

  final firstGas = startGas ??
      gasAt(triggerDepthMeters, nextFastDepth(triggerDepthMeters, 0));

  // ── Find the first stop depth ─────────────────────────────────────────
  // Walk a scratch copy of the tissues up at the FAST ascent rate, over the
  // same legs and switch holds the plan emits, so the no-stop test credits
  // no more off-gassing than the diver gets. After each leg, check whether
  // the ceiling at [gfFraction] breaches its end. Returns the depth the
  // breaching leg starts from, or 0 when the walk reaches the surface.
  double breachDepth(double gfFraction) {
    final a = _Ascent(initialN2Bar, initialHeBar, firstGas);
    var depth = triggerDepthMeters;
    while (depth > 0) {
      final nextDepth = nextFastDepth(depth, 0);
      switchAt(a, depth, nextDepth, null);
      leg(a, depth, nextDepth, ascentRateFastMPerMin, null);
      if (a.ceiling(gfFraction) > nextDepth) return depth;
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
  // absorbed at the deeper hold). A no-stop dive keeps 0: the fast ascent
  // then goes to the surface and the stop ladder has nothing left to do.
  var firstStopDepth =
      depth <= 0 ? 0.0 : (((depth - 1e-9) / 3).ceil() * 3).toDouble();
  if (firstStopDepth > 0 && firstStopDepth < lastStopDepthMeters) {
    firstStopDepth = lastStopDepthMeters;
  }
  // A stop rounded up past a start off the 3 m grid would be deeper than
  // the diver: the diver holds where they are, and the ladder below
  // continues on the 3 m grid (#296).
  if (firstStopDepth > triggerDepthMeters) {
    firstStopDepth = triggerDepthMeters;
  }

  // The stop after [depth]: the next 3 m multiple, except that the last
  // stop is never skipped and nothing shallower than it is held (#296).
  double nextStopAfter(double depth) {
    final next = ((depth - 1e-9) / 3).floor() * 3.0;
    if (next >= lastStopDepthMeters) return max(0.0, next);
    return depth > lastStopDepthMeters + 1e-9 ? lastStopDepthMeters : 0.0;
  }

  // ── Walk from the trigger depth with clean tissues ────────────────────
  // The first-stop search walked its own copy; this one records the steps the
  // diver actually breathes from the trigger forward.
  final steps = <DecoStep>[];
  final ascent = _Ascent(initialN2Bar, initialHeBar, firstGas);

  // Trigger → first stop, fast rate. Every gas change emits a
  // flat 1-minute hold at its switch depth on the new gas before the
  // ascent continues, matching standard tech-diving practice.
  double currentDepth = triggerDepthMeters;
  while (currentDepth > firstStopDepth) {
    final nextDepth = nextFastDepth(currentDepth, firstStopDepth);
    switchAt(ascent, currentDepth, nextDepth, steps);
    leg(ascent, currentDepth, nextDepth, ascentRateFastMPerMin, steps);
    currentDepth = nextDepth;
  }

  // Travel between stops at the slow rate. A switch depth between the two
  // stops cuts the leg and holds there. A table switch shallower than the
  // last stop is not used, as the diver surfaces from that stop, unless
  // the gas would turn hypoxic on the way up (#292); one the diver set is
  // kept where they set it.
  void travelTo(_Ascent a, double from, double to, List<DecoStep>? out) {
    var at = from;
    final cuts = switchDepths.where((s) => s < from && s > to).toList()
      ..sort((x, y) => y.compareTo(x));
    for (var i = 0; i < cuts.length; i++) {
      final s = cuts[i];
      final next = i + 1 < cuts.length ? cuts[i + 1] : to;
      if (gasSwitches.isEmpty &&
          s < lastStopDepthMeters &&
          !(ocLimits && belowFloor(a.gas, next))) {
        continue;
      }
      if (gasAt(s, next) == a.gas) continue;
      leg(a, at, s, ascentRateSlowMPerMin, out);
      switchAt(a, s, next, out);
      at = s;
    }
    leg(a, at, to, ascentRateSlowMPerMin, out);
  }

  // The stop ladder. At each stop, hold until the ceiling clears
  // the next stop depth under the linearly-interpolated GF, then ascend
  // to it at the slow rate.
  const stopStepSec = 60;
  const stopSafetyCap = 600; // 10h per stop — runaway protection.

  while (currentDepth > 0) {
    final nextStop = nextStopAfter(currentDepth);
    // A stop is left once the tissues tolerate the next stop under the
    // GF that applies there (Baker; Subsurface does the same), #295.
    final gfFractionNext = gradientFactorAt(
      depthMeters: nextStop,
      firstStopDepthMeters: firstStopDepth,
      gfLow: gfLow,
      gfHigh: gfHigh,
    );
    // The stop's gas must also last the first leg up from it: a gas at
    // exactly its floor here turns hypoxic on the way to the next cut
    // (#292).
    final firstCut = switchDepths
        .where((s) => s < currentDepth && s > nextStop)
        .fold(nextStop, max);
    final stopGas = gasAt(currentDepth, firstCut);
    // A gas change at this stop gets a minimum 1-minute hold for the reg
    // swap, even when the ceiling already clears the next stop.
    final isGasSwitchStop = stopGas != ascent.gas;

    // The next stop must be tolerated now AND on arrival: tissues can
    // still load on the way up (Subsurface checks the trial ascent too).
    bool nextStopClears() {
      if (ascent.ceiling(gfFractionNext) > nextStop + 1e-6) return false;
      final trial = ascent.copy()..gas = stopGas;
      travelTo(trial, currentDepth, nextStop, null);
      return trial.ceiling(gfFractionNext) <= nextStop + 1e-6;
    }

    void holdOneMinute() => ascent.advance(
          stopGas,
          _ambientBar(currentDepth),
          stopStepSec,
          spAt(currentDepth),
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
    ascent.gas = stopGas;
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

    travelTo(ascent, currentDepth, nextStop, steps);
    currentDepth = nextStop;
  }

  return steps;
}

/// The tissues and gas of one walk up, and its travel clock.
class _Ascent {
  final List<double> pN2;
  final List<double> pHe;
  DiveGasMix gas;
  double _exactSec = 0;
  int _emittedSec = 0;

  _Ascent(List<double> n2, List<double> he, this.gas)
      : pN2 = List<double>.from(n2),
        pHe = List<double>.from(he);

  _Ascent copy() => _Ascent(pN2, pHe, gas)
    .._exactSec = _exactSec
    .._emittedSec = _emittedSec;

  /// Whole seconds for a leg of [exactSec], rounded on the running total.
  int travel(double exactSec) {
    _exactSec += exactSec;
    final secs = _exactSec.round() - _emittedSec;
    _emittedSec += secs;
    return secs;
  }

  void advance(DiveGasMix mix, double ambientBar, int seconds, double sp) =>
      _advanceOneStep(
        pN2: pN2,
        pHe: pHe,
        gas: mix,
        ambientBar: ambientBar,
        intervalSeconds: seconds,
        setpointBar: sp,
      );

  double ceiling(double gfFraction) =>
      _ceilingMetersFor(pN2: pN2, pHe: pHe, gfFraction: gfFraction);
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
    final (:a, :b) =
        zhl16cTissues[c].blendedAb(n2Bar: pN2[c], heBar: pHe[c]);
    // Erik Baker: P_amb_tol = (P_t − a·GF) × b / (b + GF·(1 − b))
    // Equivalent to b(1−GF) + GF. The "1 − GF + GF·b" form some sources
    // print is the *swap* — it gives GF=30 and GF=70 reversed ceilings.
    final denom = b + gfFraction * (1.0 - b);
    final pAmbTol = (totalLoad - a * gfFraction) * b / denom;
    final ceilingMeters = depthMetersAtPressure(pAmbTol,
        surfacePressureBar: kStandardAtmosphereBar);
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
/// Unknown / custom mixes fall back to MOD-based depth (PPO2 limit from
/// [modPpo2Limit]), rounded DOWN to the nearest 3 m stop. Acceptable for
/// unusual mixes but not the canonical table value.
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

  // Fallback for non-standard mixes.
  final mod = modMeters(
      gas.oxygenPercent / 100.0, modPpo2Limit(gas.heliumPercent));
  // Tolerant floor: a MOD exactly on a stop can divide out a hair below it,
  // and a bare floor() would then lose a whole stop (#450).
  final stop = floorDepthTolerant(mod) ~/
      kStopIntervalMeters *
      kStopIntervalMeters;
  return stop.clamp(3, 90).toDouble();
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

/// [_bestGasAtSwitchDepth] for open circuit (#292), for the leg from
/// [fromMeters] up to [toMeters]: the richest gas whose [switchDepthOf] is
/// at or below [fromMeters] and that stays above the hypoxic floor to
/// [toMeters]. When none is, the leanest gas under its [maxFor] at
/// [fromMeters] and above the floor at [toMeters] (a bottom gas deeper than
/// its table depth). When no gas is breathable on the leg, the one closest
/// to its range, never a hypoxic one while another is not, so the ascent
/// can still be planned and its ppO₂ warnings show what is wrong.
DiveGasMix _bestOcGasAt({
  required List<DiveGasMix> gases,
  required double fromMeters,
  required double toMeters,
  required double Function(DiveGasMix) switchDepthOf,
  required double Function(DiveGasMix) maxFor,
}) {
  DiveGasMix? best;
  for (final m in gases) {
    if (m.oxygenPercent <= 0 || switchDepthOf(m) < fromMeters) continue;
    if (belowFloor(m, toMeters)) continue;
    if (best == null || m.oxygenPercent > best.oxygenPercent) best = m;
  }
  if (best != null) return best;
  for (final m in gases) {
    if (overMax(m, fromMeters, maxFor(m)) || belowFloor(m, toMeters)) continue;
    if (best == null || m.oxygenPercent < best.oxygenPercent) best = m;
  }
  if (best != null) return best;
  double excess(DiveGasMix m) =>
      max(0.0, ppo2AtDepth(m, fromMeters) - maxFor(m)) +
      max(0.0, kMinBreathablePpo2 - ppo2AtDepth(m, toMeters));
  return gases.reduce((a, b) {
    final ha = belowFloor(a, toMeters);
    final hb = belowFloor(b, toMeters);
    if (ha != hb) return hb ? a : b;
    final ea = excess(a);
    final eb = excess(b);
    if (ea != eb) return ea < eb ? a : b;
    return a.oxygenPercent <= b.oxygenPercent ? a : b;
  });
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
  advanceTissues(
    pN2: pN2,
    pHe: pHe,
    inertN2Bar: paN2,
    inertHeBar: paHe,
    intervalSeconds: intervalSeconds,
  );
}

/// Worst-compartment ceiling in metres of [pN2]/[pHe] at [gfFraction].
/// The plan simulator checks a transit between levels with it (#290).
double ceilingMeters({
  required List<double> pN2,
  required List<double> pHe,
  required double gfFraction,
}) =>
    _ceilingMetersFor(pN2: pN2, pHe: pHe, gfFraction: gfFraction);
