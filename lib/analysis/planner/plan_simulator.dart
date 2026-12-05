/// Forward-simulation of a dive plan: walks segments, advances the
/// existing tissue model minute-by-minute, returns the end state, the
/// bailout trigger state and summary stats. Feeds planDeco / planBailout
/// downstream.
library;

import 'dart:math' as math;

import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;
import '../../data/models/dive_plan.dart';
import '../bailout/ascent_simulator.dart' show AscentStop;
import '../deco/deco_planner.dart' show planDeco;
import '../deco/deco_step.dart' show DecoStep, decoRequired;
import '../deco/schreiner.dart' show loadCompartment;
import '../deco/tissue_model.dart' show zhl16cTissues;
import '../loop_gas.dart' show loopGasAt;
import 'plan_result.dart';

const double _kSurfaceN2Bar =
    0.7902 * (1.013 - 0.0627); // alveolar water-vapour-corrected
const double _kSurfaceAtmBar = 1.013;

PlanSimulatorOutput simulatePlan({
  required List<DivePlanGas> gases,
  required List<DivePlanSegment> segments,
  required DivePlanMode mode,
  required int descentRateMpm,
  required int ascentRateMpm,
  required double bottomSetpoint,
  required double ascentSetpoint,
  required double decoSetpoint,
  // The ascent settings, for the stops an upward transit between levels
  // needs (#290). [ascentRateMpm] is the rate to the first stop.
  required int gfLow,
  required int gfHigh,
  int? ascentRateSlowMpm,
  double lastStopDepthMeters = 3.0,
}) {
  final pN2 = List<double>.filled(16, _kSurfaceN2Bar);
  final pHe = List<double>.filled(16, 0.0);
  if (segments.isEmpty) {
    return PlanSimulatorOutput(
      triggerN2Bar: pN2,
      triggerHeBar: pHe,
      triggerDepthMeters: 0,
      triggerGasIndex: 0,
      triggerSetpointBar: bottomSetpoint,
      triggerRuntime: Duration.zero,
      triggerProfileLegCount: 0,
      endN2Bar: pN2,
      endHeBar: pHe,
      endDepthMeters: 0,
      transitDecoRequired: false,
      totalRuntime: Duration.zero,
      cnsPercent: 0,
      otuTotal: 0,
      maxDensityGramsPerLitre: 0,
      profile: const [],
    );
  }

  // The deepest depth the dive visits: every level, and every 0-minute
  // waypoint up to the last level. A 0-minute segment after the last
  // level is an ascent switch the dive does not travel to.
  final lastTimed = segments.lastIndexWhere((s) => s.durationMinutes > 0);
  double triggerDepth = 0;
  for (var i = 0; i <= lastTimed; i++) {
    if (segments[i].depthMeters > triggerDepth) {
      triggerDepth = segments[i].depthMeters;
    }
  }

  // Accumulators.
  Duration totalTime = Duration.zero;
  double cnsAccum = 0;
  double otuAccum = 0;
  double maxDensity = 0;
  final profile = <AscentStop>[];
  // What the transits between levels needed (#290).
  final transitSteps = <DecoStep>[];

  // Active state — updated by time-0 segments.
  int activeGasIdx = segments.first.gasMixIndex;
  double activeSetpoint = segments.first.setpoint ?? bottomSetpoint;

  // The bailout trigger: the state when the diver leaves the deepest
  // point, the end of the last level (or waypoint) at [triggerDepth]. The
  // bailout starts there, not from the end of the plan (#290).
  var triggerN2 = List<double>.from(pN2);
  var triggerHe = List<double>.from(pHe);
  var triggerGasIdx = activeGasIdx;
  var triggerSp = activeSetpoint;
  var triggerRuntime = Duration.zero;
  var triggerLegCount = 0;
  void snapshotIfTrigger(double depth) {
    if (depth < triggerDepth) return;
    triggerN2 = List<double>.from(pN2);
    triggerHe = List<double>.from(pHe);
    triggerGasIdx = activeGasIdx;
    triggerSp = activeSetpoint;
    triggerRuntime = totalTime;
    triggerLegCount = profile.length;
  }

  // ── Descent transit (surface → first segment depth) ──
  // Descent uses the ascent / transit setpoint (low, typically 0.7).
  // Petrel + MultiDeco convention: the high "bottom" setpoint only
  // applies once the diver is at the working depth — a high SP during
  // a fast descent burns O2 and isn't physically possible at shallow
  // depths anyway.
  final firstSeg = segments.first;
  // Transit SP applies regardless of any segment override — the override
  // is the level-phase SP at the destination, not the SP en route.
  final descentSp = ascentSetpoint;
  final descentSeconds =
      (firstSeg.depthMeters / descentRateMpm * 60).round();
  _advanceAndAccumulate(
    pN2: pN2,
    pHe: pHe,
    seconds: descentSeconds,
    avgDepthMeters: firstSeg.depthMeters / 2.0,
    mode: mode,
    gas: gases[activeGasIdx],
    setpoint: descentSp,
    cnsOut: (delta) => cnsAccum += delta,
    otuOut: (delta) => otuAccum += delta,
    maxDensityOut: (d) => maxDensity = d > maxDensity ? d : maxDensity,
  );
  profile.add(AscentStop(
    depthStartMeters: 0,
    depthEndMeters: firstSeg.depthMeters,
    duration: Duration(seconds: descentSeconds),
    gas: _toDiveGasMix(gases[activeGasIdx]),
    volumeLitresConsumed: 0,
    setpointBar: mode == DivePlanMode.cc ? descentSp : null,
  ));
  totalTime += Duration(seconds: descentSeconds);

  double prevDepth = firstSeg.depthMeters;
  for (var i = 0; i < segments.length; i++) {
    final seg = segments[i];
    // Time-0 segments switch gas or setpoint without a level phase. One
    // between levels is reached first, so the switch happens at its depth,
    // not on the way there (#299). One after the last level is a switch
    // for the ascent, which the deco planner places.
    final switchOnly = seg.durationMinutes == 0;
    if (switchOnly && i > lastTimed) {
      activeGasIdx = seg.gasMixIndex;
      activeSetpoint = seg.setpoint ?? activeSetpoint;
      continue;
    }
    // Transit between depths (if needed) — uses descending or ascending
    // rate depending on direction, and the low transit setpoint (same
    // reasoning as the initial descent above). An ascent the ceiling
    // doesn't allow in one go holds stops on the way (#290).
    if (seg.depthMeters != prevDepth) {
      final delta = seg.depthMeters - prevDepth;
      final transitSp = ascentSetpoint;
      final legs = delta < 0
          ? _ascentLegs(
              pN2: pN2,
              pHe: pHe,
              fromMeters: prevDepth,
              toMeters: seg.depthMeters,
              gas: gases[activeGasIdx],
              setpoint: mode == DivePlanMode.cc ? transitSp : 0.0,
              gfLow: gfLow,
              gfHigh: gfHigh,
              fastMpm: ascentRateMpm,
              slowMpm: ascentRateSlowMpm ?? ascentRateMpm,
              lastStopDepthMeters: lastStopDepthMeters,
            )
          : [
              (
                step: DecoStep(
                  depthStartMeters: prevDepth,
                  depthEndMeters: seg.depthMeters,
                  duration:
                      Duration(seconds: (delta / descentRateMpm * 60).round()),
                  gas: _toDiveGasMix(gases[activeGasIdx]),
                ),
                rateMpm: descentRateMpm,
              ),
            ];
      transitSteps.addAll(legs.map((l) => l.step));
      // Each leg loads the tissues on its own; in the profile, the moving
      // legs at one rate between two stops show as one.
      AscentStop? moving;
      int? movingRate;
      for (final (:step, :rateMpm) in legs) {
        _advanceAndAccumulate(
          pN2: pN2,
          pHe: pHe,
          seconds: step.duration.inSeconds,
          avgDepthMeters: (step.depthStartMeters + step.depthEndMeters) / 2.0,
          mode: mode,
          gas: gases[activeGasIdx],
          setpoint: transitSp,
          cnsOut: (d) => cnsAccum += d,
          otuOut: (d) => otuAccum += d,
          maxDensityOut: (d) => maxDensity = d > maxDensity ? d : maxDensity,
        );
        totalTime += step.duration;
        final m = moving;
        if (m != null && rateMpm != null && rateMpm == movingRate) {
          moving = AscentStop(
            depthStartMeters: m.depthStartMeters,
            depthEndMeters: step.depthEndMeters,
            duration: m.duration + step.duration,
            gas: m.gas,
            volumeLitresConsumed: 0,
            setpointBar: m.setpointBar,
          );
          continue;
        }
        if (m != null) profile.add(m);
        moving = null;
        final out = AscentStop(
          depthStartMeters: step.depthStartMeters,
          depthEndMeters: step.depthEndMeters,
          duration: step.duration,
          gas: _toDiveGasMix(gases[activeGasIdx]),
          volumeLitresConsumed: 0,
          setpointBar: mode == DivePlanMode.cc ? transitSp : null,
        );
        if (rateMpm == null) {
          profile.add(out);
        } else {
          moving = out;
          movingRate = rateMpm;
        }
      }
      final last = moving;
      if (last != null) profile.add(last);
    }
    if (switchOnly) {
      activeGasIdx = seg.gasMixIndex;
      activeSetpoint = seg.setpoint ?? activeSetpoint;
      prevDepth = seg.depthMeters;
      snapshotIfTrigger(seg.depthMeters);
      continue;
    }
    // Apply gas / setpoint of the new segment from this point on.
    activeGasIdx = seg.gasMixIndex;
    activeSetpoint = seg.setpoint ?? bottomSetpoint;
    // Level phase.
    _advanceAndAccumulate(
      pN2: pN2,
      pHe: pHe,
      seconds: seg.durationMinutes * 60,
      avgDepthMeters: seg.depthMeters,
      mode: mode,
      gas: gases[activeGasIdx],
      setpoint: activeSetpoint,
      cnsOut: (d) => cnsAccum += d,
      otuOut: (d) => otuAccum += d,
      maxDensityOut: (d) => maxDensity = d > maxDensity ? d : maxDensity,
    );
    profile.add(AscentStop(
      depthStartMeters: seg.depthMeters,
      depthEndMeters: seg.depthMeters,
      duration: Duration(minutes: seg.durationMinutes),
      gas: _toDiveGasMix(gases[activeGasIdx]),
      volumeLitresConsumed: 0,
      setpointBar: mode == DivePlanMode.cc ? activeSetpoint : null,
    ));
    totalTime += Duration(minutes: seg.durationMinutes);
    prevDepth = seg.depthMeters;
    snapshotIfTrigger(seg.depthMeters);
  }

  return PlanSimulatorOutput(
    triggerN2Bar: triggerN2,
    triggerHeBar: triggerHe,
    triggerDepthMeters: triggerDepth,
    triggerGasIndex: triggerGasIdx,
    triggerSetpointBar: triggerSp,
    triggerRuntime: triggerRuntime,
    triggerProfileLegCount: triggerLegCount,
    endN2Bar: pN2,
    endHeBar: pHe,
    endDepthMeters: prevDepth,
    transitDecoRequired: decoRequired(transitSteps),
    transitUnsolvedStopDepthMeters: transitSteps
        .where((s) => s.notCleared)
        .map((s) => s.depthStartMeters)
        .firstOrNull,
    totalRuntime: totalTime,
    cnsPercent: cnsAccum,
    otuTotal: otuAccum,
    maxDensityGramsPerLitre: maxDensity,
    profile: profile,
  );
}

/// The legs of an upward transit from [fromMeters] to [toMeters], each
/// with its ascent rate (null for a stop), #290.
///
/// They are the deco planner's: the ascent it plans to the surface from
/// here, on the gas and setpoint the diver is on, so stops sit on the 3 m
/// grid, honour [lastStopDepthMeters], and the slow rate starts at the
/// first stop. That ascent is cut off at [toMeters]; each stop it keeps
/// clears a stop at or above [toMeters]. An ascent the ceiling allows is
/// the plain transit at [fastMpm].
List<({DecoStep step, int? rateMpm})> _ascentLegs({
  required List<double> pN2,
  required List<double> pHe,
  required double fromMeters,
  required double toMeters,
  required DivePlanGas gas,
  required double setpoint,
  required int gfLow,
  required int gfHigh,
  required int fastMpm,
  required int slowMpm,
  required double lastStopDepthMeters,
}) {
  final ascent = planDeco(
    initialN2Bar: pN2,
    initialHeBar: pHe,
    triggerDepthMeters: fromMeters,
    gases: [_toDiveGasMix(gas)],
    gfLow: gfLow,
    gfHigh: gfHigh,
    ascentRateFastMPerMin: fastMpm,
    ascentRateSlowMPerMin: slowMpm,
    setpointBar: setpoint,
    lastStopDepthMeters: lastStopDepthMeters,
  );
  // planDeco rounds travel time on its running total. The rate of each
  // leg is the one its rounded time fits, so the cut leg can be timed on
  // the same running total.
  int rateOf(DecoStep s) {
    final metres = s.depthStartMeters - s.depthEndMeters;
    final secs = s.duration.inSeconds;
    return (secs - metres / fastMpm * 60).abs() <=
            (secs - metres / slowMpm * 60).abs()
        ? fastMpm
        : slowMpm;
  }

  final legs = <({DecoStep step, int? rateMpm})>[];
  var exactSec = 0.0;
  var emittedSec = 0;
  for (final s in ascent) {
    if (s.depthStartMeters <= toMeters) break;
    if (s.isStop) {
      legs.add((step: s, rateMpm: null));
      continue;
    }
    final rate = rateOf(s);
    if (s.depthEndMeters >= toMeters) {
      exactSec += (s.depthStartMeters - s.depthEndMeters) / rate * 60;
      emittedSec += s.duration.inSeconds;
      legs.add((step: s, rateMpm: rate));
      continue;
    }
    // The leg that passes the next level ends there.
    exactSec += (s.depthStartMeters - toMeters) / rate * 60;
    legs.add((
      step: DecoStep(
        depthStartMeters: s.depthStartMeters,
        depthEndMeters: toMeters,
        duration: Duration(seconds: exactSec.round() - emittedSec),
        gas: s.gas,
      ),
      rateMpm: rate,
    ));
    break;
  }
  return legs;
}

void _advanceAndAccumulate({
  required List<double> pN2,
  required List<double> pHe,
  required int seconds,
  required double avgDepthMeters,
  required DivePlanMode mode,
  required DivePlanGas gas,
  required double setpoint,
  required void Function(double) cnsOut,
  required void Function(double) otuOut,
  required void Function(double) maxDensityOut,
}) {
  if (seconds <= 0) return;
  final ambient = _kSurfaceAtmBar + avgDepthMeters / 10.0;

  // Compute inhaled inert pp values + ppO2 + density.
  late final double inhaledN2;
  late final double inhaledHe;
  late final double ppO2;
  late final double densityGl;
  if (mode == DivePlanMode.cc) {
    final loop = loopGasAt(
      depthMeters: avgDepthMeters,
      ppo2Bar: setpoint,
      diluent: _toDiveGasMix(gas),
    );
    inhaledN2 = loop.n2Fraction * ambient;
    inhaledHe = loop.heFraction * ambient;
    ppO2 = setpoint;
    densityGl = _density(loop.o2Fraction, loop.heFraction, ambient);
  } else {
    final fO2 = gas.oxygenPercent / 100.0;
    final fHe = gas.heliumPercent / 100.0;
    final fN2 = 1.0 - fO2 - fHe;
    inhaledN2 = fN2 * ambient;
    inhaledHe = fHe * ambient;
    ppO2 = fO2 * ambient;
    densityGl = _density(fO2, fHe, ambient);
  }
  if (densityGl > 0) maxDensityOut(densityGl);

  // Advance tissues.
  for (var c = 0; c < 16; c++) {
    pN2[c] = loadCompartment(
      currentLoadBar: pN2[c],
      inertGasPartialPressureBar: inhaledN2,
      halfTimeMin: zhl16cTissues[c].halfTimeN2Min,
      intervalSeconds: seconds,
    );
    pHe[c] = loadCompartment(
      currentLoadBar: pHe[c],
      inertGasPartialPressureBar: inhaledHe,
      halfTimeMin: zhl16cTissues[c].halfTimeHeMin,
      intervalSeconds: seconds,
    );
  }

  // NOAA CNS table (linear interpolation). Returns CNS-clock seconds per
  // breathing minute at ppO2. We approximate with a piecewise table.
  final cnsLimitMin = _noaaCnsLimitMinutes(ppO2);
  if (cnsLimitMin > 0) {
    final minutes = seconds / 60.0;
    cnsOut((minutes / cnsLimitMin) * 100.0);
  }

  // Hamilton OTU formula: OTU/min = ((ppO2 - 0.5) / 0.5)^(5/6) for ppO2 > 0.5.
  if (ppO2 > 0.5) {
    final minutes = seconds / 60.0;
    final otuRate = _hamiltonOtuPerMinute(ppO2);
    otuOut(otuRate * minutes);
  }
}

/// Gas density at ambient. ISA 15 °C: kO2=1.314, kN2=1.2013, kHe=0.166.
double _density(double fO2, double fHe, double ambientBar) {
  final fN2 = 1.0 - fO2 - fHe;
  final atOneAtm = fO2 * 1.314 + fN2 * 1.2013 + fHe * 0.166;
  return atOneAtm * ambientBar;
}

/// NOAA single-exposure CNS limit (minutes) at the given ppO2 (bar).
/// Linear interpolation between the published anchor points. Returns 0
/// when ppO2 < 0.5 (essentially no CNS clock).
double _noaaCnsLimitMinutes(double ppO2) {
  if (ppO2 < 0.5) return 0;
  // NOAA single-exposure 24-h limits.
  const points = <(double, double)>[
    (0.5, 720), (0.6, 720), (0.7, 570), (0.8, 450), (0.9, 360),
    (1.0, 300), (1.1, 240), (1.2, 210), (1.3, 180), (1.4, 150),
    (1.5, 120), (1.6, 45),
  ];
  if (ppO2 >= points.last.$1) return points.last.$2;
  for (var i = 0; i < points.length - 1; i++) {
    final a = points[i];
    final b = points[i + 1];
    if (ppO2 >= a.$1 && ppO2 < b.$1) {
      final f = (ppO2 - a.$1) / (b.$1 - a.$1);
      return a.$2 + (b.$2 - a.$2) * f;
    }
  }
  return points.first.$2;
}

double _hamiltonOtuPerMinute(double ppO2) {
  // OTU/min = ((ppO2 - 0.5) / 0.5)^(5/6) for ppO2 > 0.5.
  final base = (ppO2 - 0.5) / 0.5;
  if (base <= 0) return 0;
  return math.pow(base, 5.0 / 6.0).toDouble();
}

/// Bridges DivePlanGas → DiveGasMix for the existing loopGasAt helper.
DiveGasMix _toDiveGasMix(DivePlanGas g) => DiveGasMix(
      oxygenPercent: g.oxygenPercent,
      heliumPercent: g.heliumPercent,
      isDiluent: g.isDiluent,
    );
