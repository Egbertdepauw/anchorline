/// Orchestrates the full plan computation:
///   simulator → trigger tissues → planDeco → planBailout → PlanResult.
library;

import '../ambient_pressure.dart';
import '../bailout/ascent_simulator.dart' show AscentStop;
import '../bailout/bailout_planner.dart' show planBailout;
import '../bailout/overhead_exit.dart' show routeFromPlan;
import '../bailout/tank_recommender.dart' show TankSpec, usableGasLitres;
import '../deco/deco_planner.dart' show GasSwitch, planDeco;
import '../deco/deco_step.dart' show decoRequired;
import '../deco/gas_pressures.dart' show effectivePpo2Bar;
import '../deco/ppo2_limits.dart'
    show Ppo2Warning, kDecoPpo2MaxDefault, legPpo2Warnings;
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;
import '../../data/models/dive_plan.dart';
import '../oxygen_toxicity.dart' show OxygenExposure;
import 'plan_result.dart';
import 'plan_simulator.dart';
import 'plan_validation.dart';

/// Returns null, without planning, when an input is invalid (see
/// [validatePlanInputs]); the notifier shows that as "no plan".
///
/// The loop runs on [transitSetpoint] on the descent and between levels, never
/// on the final ascent: that runs on [bottomSetpoint] up to
/// [decoSwitchDepthMeters] and on [decoSetpoint] from there up.
PlanResult? runPlan({
  required List<DivePlanGas> gases,
  required List<DivePlanSegment> segments,
  required List<DivePlanBailoutBottle> bailout,
  required DivePlanMode mode,
  required int gfLow,
  required int gfHigh,
  required bool useVpmb,
  required int vpmbConservatism,
  // MultiDeco / Petrel convention: bottom→first-stop walks at the
  // "Opgang" (transit / ascent) rate, between-stop and final-ascent
  // legs at the "Deco" rate. Defaults preserve the pre-split call-
  // site by tying both to ascentRateMpm.
  required int ascentRateMpm,
  int? ascentRateFastMpm,
  int? ascentRateSlowMpm,
  required int descentRateMpm,
  required double bottomSetpoint,
  required double transitSetpoint,
  required double decoSetpoint,
  required double lastStopDepthMeters,
  required List<TankSpec> availableTanks,
  // Depth at/above which the loop switches from the bottom SP to the
  // deco SP. 0.0 (default) = always use deco SP on the ascent (legacy).
  double decoSwitchDepthMeters = 0.0,
  // Per-minute breathing rate for OC consumption math. CC plans burn
  // a small metabolic O2 share; OC plans burn ambient × sac × time.
  int ocSacLPerMin = 20,
  // Settings -> Planning, as the dive-detail bailout uses them (#288).
  int bailoutSacBottom = 30,
  int bailoutSacDeco = 20,
  bool bailoutCapableDiluent = false,
  // Highest ppO₂ for an OC deco gas, Settings -> Planning (#292).
  double decoPpo2Max = kDecoPpo2MaxDefault,
  // Highest ppO₂ for the bottom bailout gas, Settings -> Planning; null when
  // the diver set none (#541).
  double? bailoutBottomPpo2Max,
  // Bailout reserve per cylinder (bar), Settings -> Planning (#298).
  int bailoutReserveBar = 0,
  // Overhead bailout (#417): the exit is the way in, reversed, with each
  // step taking [exitTimeFactor] times as long. Off keeps the open-water
  // ascent from the deepest point.
  bool overhead = false,
  double exitTimeFactor = 1.0,
}) {
  final fastMpm = ascentRateFastMpm ?? ascentRateMpm;
  final slowMpm = ascentRateSlowMpm ?? ascentRateMpm;
  if (validatePlanInputs(
        gases: gases,
        segments: segments,
        bailout: bailout,
        ascentRateFastMpm: fastMpm,
        ascentRateSlowMpm: slowMpm,
        descentRateMpm: descentRateMpm,
        bottomSetpoint: bottomSetpoint,
        transitSetpoint: transitSetpoint,
        decoSetpoint: decoSetpoint,
        lastStopDepthMeters: lastStopDepthMeters,
        decoSwitchDepthMeters: decoSwitchDepthMeters,
        ocSacLPerMin: ocSacLPerMin,
      ) !=
      null) {
    return null;
  }
  // VPM-B forward-simulation is deferred (spec §9). The toggle is
  // accepted to keep the call-site stable; we always compute with
  // ZHL-16C until the existing vpmb.dart is verified to work outside
  // the replay engine.

  // Defence-in-depth against stale gas indices. The notifier now remaps
  // segment/bailout indices when a gas is deleted, but a draft saved
  // BEFORE that fix may still carry an out-of-range gasMixIndex. Clamp
  // every reference into the current gas list so a corrupt index
  // degrades to "wrong gas" instead of throwing RangeError and crashing
  // the whole plan screen. `gases` is guaranteed non-empty here (the
  // caller skips recompute when it's empty).
  final maxGasIdx = gases.length - 1;
  final segmentsSafe = segments
      .map((s) => s.gasMixIndex <= maxGasIdx && s.gasMixIndex >= 0
          ? s
          : DivePlanSegment(
              depthMeters: s.depthMeters,
              durationMinutes: s.durationMinutes,
              gasMixIndex: s.gasMixIndex.clamp(0, maxGasIdx),
              setpoint: s.setpoint))
      .toList();
  final bailoutSafe = bailout
      .map((b) => b.gasMixIndex <= maxGasIdx && b.gasMixIndex >= 0
          ? b
          : DivePlanBailoutBottle(
              gasMixIndex: b.gasMixIndex.clamp(0, maxGasIdx),
              waterCapacityL: b.waterCapacityL,
              fillPressureBar: b.fillPressureBar))
      .toList();

  // Walk the segments, get the end and trigger states +
  // summary stats. Inter-segment ascents (multi-level: deeper →
  // shallower) use the FAST / "Opgang" rate — the diver is transiting,
  // not decompressing — and hold the stops the ceiling requires (#290).
  final sim = simulatePlan(
    gases: gases,
    segments: segmentsSafe,
    mode: mode,
    descentRateMpm: descentRateMpm,
    ascentRateMpm: fastMpm,
    bottomSetpoint: bottomSetpoint,
    transitSetpoint: transitSetpoint,
    gfLow: gfLow,
    gfHigh: gfHigh,
    ascentRateSlowMpm: slowMpm,
    lastStopDepthMeters: lastStopDepthMeters,
  );

  // Deco schedule from end-of-bottom tissues. For CCR the deco
  // is computed at the diver's deco-setpoint loop PPO2 (not the OC PPO2
  // of the diluent) — `planDeco`'s `setpointBar` plumbs that into the
  // inert-pp helper. lastStopDepthMeters extends the final hold so the
  // diver can surface from 6 m / 9 m instead of 3 m if they prefer.
  //
  // CCR gas handling: planDeco's default behaviour is MultiDeco-style
  // "pick the richest safe gas at each stop", which auto-switches the
  // diluent at every standard switch depth. That's wrong on a CCR —
  // the diver doesn't swap diluent at 21 m just because EAN 50 is in
  // the gas list; they breathe the loop. Deco runs on the diluent of
  // the last level. A diver who wants a mid-deco diluent switch adds a
  // 0-time segment after the last level, and the switch happens at that
  // segment's depth (#299).
  //
  // OC retains the original auto-select behaviour — that IS how OC
  // deco gas planning is supposed to work.
  //
  // Both start on the gas of the last level, so a switch at the start of
  // the ascent gets its hold (#299).
  final diveGasMixes = gases.map(toDiveGasMix).toList();
  final lastTimed = segmentsSafe.lastIndexWhere((s) => s.durationMinutes > 0);
  final DiveGasMix? startGas = segmentsSafe.isEmpty
      ? null
      : diveGasMixes[segmentsSafe[lastTimed < 0 ? 0 : lastTimed].gasMixIndex];
  final List<DiveGasMix> decoGases;
  final gasSwitches = <GasSwitch>[];
  if (mode == DivePlanMode.cc && startGas != null) {
    for (final s in segmentsSafe.skip(lastTimed + 1)) {
      gasSwitches.add(
          (depthMeters: s.depthMeters, gas: diveGasMixes[s.gasMixIndex]));
    }
    decoGases = [startGas, ...gasSwitches.map((s) => s.gas)];
  } else {
    decoGases = diveGasMixes;
  }
  // On CCR, the diver runs the bottom SP from leaving the bottom up to
  // the deco-switch depth, then switches to the higher deco SP for the
  // hyperoxic deco stops. A deep dive with bottom SP 1.3 and deco SP
  // 1.5 should keep 1.3 on the deep ascent leg (e.g. 74 m → 36 m) and
  // only show 1.5 at and below the switch depth. The transit
  // SP ("Ascent SP" in the plan settings) is the lower one used during
  // descent / inter-segment moves, not the bottom→first-stop ascent.
  // The ascent starts where the plan ends, with the tissues from there;
  // the bailout below starts from the trigger at max depth (#290).
  final diveAscent = planDeco(
    initialN2Bar: sim.endN2Bar,
    initialHeBar: sim.endHeBar,
    triggerDepthMeters: sim.endDepthMeters,
    gases: decoGases,
    gfLow: gfLow,
    gfHigh: gfHigh,
    ascentRateFastMPerMin: fastMpm,
    ascentRateSlowMPerMin: slowMpm,
    setpointBar: mode == DivePlanMode.cc ? decoSetpoint : 0.0,
    ascentSetpointBar:
        mode == DivePlanMode.cc && decoSwitchDepthMeters > 0
            ? bottomSetpoint
            : null,
    decoSwitchDepthMeters: decoSwitchDepthMeters,
    lastStopDepthMeters: lastStopDepthMeters,
    startGas: startGas,
    gasSwitches: gasSwitches,
    decoPpo2MaxBar: decoPpo2Max,
  );

  // Convert DecoStep → AscentStop and stamp the setpoint used so the
  // output table can display it as the row's PPO2 (CC) without each
  // consumer reaching back into the planner config. The per-row
  // setpoint follows the same depth-switch rule the planner used —
  // a leg above the deco-switch depth runs on the bottom SP, a stop at
  // or below the switch depth runs on the deco SP.
  double rowSp(double avgDepthM) {
    if (mode != DivePlanMode.cc) return 0;
    final useBottom =
        decoSwitchDepthMeters > 0 && avgDepthM > decoSwitchDepthMeters;
    return useBottom ? bottomSetpoint : decoSetpoint;
  }

  double legVolume(double avgDepthM, Duration d) => legVolumeLitres(
        mode: mode,
        avgDepthMeters: avgDepthM,
        duration: d,
        ocSacLPerMin: ocSacLPerMin,
      );

  final diveAscentStops = diveAscent.map((s) {
    final avg = (s.depthStartMeters + s.depthEndMeters) / 2.0;
    return AscentStop(
      depthStartMeters: s.depthStartMeters,
      depthEndMeters: s.depthEndMeters,
      duration: s.duration,
      gas: s.gas,
      volumeLitresConsumed: legVolume(avg, s.duration),
      setpointBar: mode == DivePlanMode.cc ? rowSp(avg) : null,
    );
  }).toList();

  // Stamp volumes on the simulator's bottom-phase profile too. The
  // simulator returns legs without consumption — fill them in here so
  // the VOL column reads non-zero across the whole dive.
  final simProfile = sim.profile.map((s) {
    final avg = (s.depthStartMeters + s.depthEndMeters) / 2.0;
    return AscentStop(
      depthStartMeters: s.depthStartMeters,
      depthEndMeters: s.depthEndMeters,
      duration: s.duration,
      gas: s.gas,
      volumeLitresConsumed: legVolume(avg, s.duration),
      setpointBar: s.setpointBar,
    );
  }).toList();

  // Bailout plan (Scenario A — user-supplied tanks), from the
  // trigger snapshot: the end of the deepest level, with the tissues and
  // the gas the diver had there (#290).
  final userBailoutTanks = <DiveGasMix>[];
  final userTankVolumesL = <DiveGasMix, double>{};
  for (final bottle in bailoutSafe) {
    final mix = toDiveGasMix(gases[bottle.gasMixIndex]);
    userBailoutTanks.add(mix);
    userTankVolumesL[mix] = (userTankVolumesL[mix] ?? 0) +
        usableGasLitres(
          waterCapacityL: bottle.waterCapacityL,
          fillBar: bottle.fillPressureBar,
          reserveBar: bailoutReserveBar,
        );
  }
  // Overhead: the turn is the end of the last bottom segment, so the
  // bailout starts from the tissues there, not from the deepest point.
  final overheadRoute =
      overhead ? routeFromPlan(sim.profile, exitTimeFactor) : null;
  final bailoutResult = planBailout(
    maxDepthMeters: sim.triggerDepthMeters,
    triggerDepthMeters: sim.triggerDepthMeters,
    recordedDiluent: segmentsSafe.isEmpty
        ? null
        : toDiveGasMix(gases[sim.triggerGasIndex]),
    tissueN2Bar: overheadRoute == null ? sim.triggerN2Bar : sim.endN2Bar,
    tissueHeBar: overheadRoute == null ? sim.triggerHeBar : sim.endHeBar,
    route: overheadRoute,
    userBailoutTanks: userBailoutTanks,
    userTankVolumesL: userTankVolumesL,
    bailoutCapableDiluent: bailoutCapableDiluent,
    gfLow: gfLow,
    gfHigh: gfHigh,
    sacBottom: bailoutSacBottom,
    sacDeco: bailoutSacDeco,
    ascentRateFast: fastMpm,
    ascentRateSlow: slowMpm,
    availableTanks: availableTanks,
    decoPpo2Max: decoPpo2Max,
    bottomPpo2Max: bailoutBottomPpo2Max,
    reserveBar: bailoutReserveBar,
  );

  // Assemble — accumulate the ascent + deco phase into the
  // bottom-phase totals so the summary chips actually reflect the whole
  // dive (TTS = descent + bottom + deco-ascent, CNS / OTU likewise).
  Duration ascentDuration = Duration.zero;
  final ascentExposure = OxygenExposure();
  for (final s in diveAscentStops) {
    ascentDuration += s.duration;
    final avgDepth = (s.depthStartMeters + s.depthEndMeters) / 2.0;
    ascentExposure.addLeg(
      // The leg's own setpoint, the one its row shows: deeper than the
      // deco-switch depth that is the bottom SP, not the deco SP (#297).
      ppo2Bar: effectivePpo2Bar(
        ambientBar: ambientPressureBar(avgDepth,
            surfacePressureBar: kStandardAtmosphereBar),
        mix: s.gas,
        setpointBar: s.setpointBar ?? 0.0,
      ),
      seconds: s.duration.inSeconds,
    );
  }
  final totalRuntime = sim.totalRuntime + ascentDuration;
  final oxygenConsumedLitres = _estimateOxygenConsumed(
    mode: mode,
    profile: simProfile,
    diveAscent: diveAscentStops,
    totalRuntime: totalRuntime,
    ocSacLPerMin: ocSacLPerMin,
  );
  // Total OC gas litres = sum of per-leg volumeLitresConsumed across
  // profile + diveAscent. On CC mode each leg's stamped volume is the
  // tiny metabolic O2 burn (≈ runtime × 1 L/min), so this stays near
  // oxygenConsumedLitres — the OC chip checks mode and hides itself
  // when CC, so the small number isn't misleading. OC mode: this is
  // the headline number for cylinder-capacity sanity.
  //
  // Per-gas breakdown: sum each gas's contribution separately so the
  // OC chip strip can render "Tx18/45 3400 L · EAN50 980 L" instead of
  // one lumped number.
  double gasConsumedLitres = 0;
  final perGasLitres = <DiveGasMix, double>{};
  void tallyLeg(AscentStop s) {
    gasConsumedLitres += s.volumeLitresConsumed;
    if (s.volumeLitresConsumed <= 0) return;
    perGasLitres.update(
      s.gas,
      (existing) => existing + s.volumeLitresConsumed,
      ifAbsent: () => s.volumeLitresConsumed,
    );
  }

  for (final s in simProfile) {
    tallyLeg(s);
  }
  for (final s in diveAscentStops) {
    tallyLeg(s);
  }
  final gasConsumedByMix = perGasLitres.entries
      .map((e) => (gas: e.key, litres: e.value))
      .toList()
    ..sort((a, b) => b.litres.compareTo(a.litres));

  return PlanResult(
    profile: simProfile,
    diveAscent: diveAscentStops,
    // Stops on a transit between levels count as much as stops on the
    // final ascent (#290).
    decoRequired: sim.transitDecoRequired || decoRequired(diveAscent),
    unsolvedStopDepthMeters: sim.transitUnsolvedStopDepthMeters ??
        diveAscent
            .where((s) => s.notCleared)
            .map((s) => s.depthStartMeters)
            .firstOrNull,
    bailout: bailoutResult,
    bailoutTriggerDepthMeters:
        overhead ? sim.endDepthMeters : sim.triggerDepthMeters,
    bailoutProfile: overhead
        ? simProfile
        : simProfile.take(sim.triggerProfileLegCount).toList(),
    ppo2Warnings: mode == DivePlanMode.oc
        ? _ocPpo2Warnings(
            legs: [...simProfile, ...diveAscentStops],
            ascentStart: sim.profile.length,
            startGas: startGas,
            decoPpo2Max: decoPpo2Max,
          )
        : const [],
    cnsPercent: sim.cnsPercent + ascentExposure.cnsPercent,
    otuTotal: sim.otuTotal + ascentExposure.otu,
    maxDensityGramsPerLitre: sim.maxDensityGramsPerLitre,
    totalRuntime: totalRuntime,
    oxygenConsumedLitres: oxygenConsumedLitres,
    gasConsumedLitres: gasConsumedLitres,
    gasConsumedByMix: gasConsumedByMix,
  );
}

/// The OC gases breathed outside the ppO₂ range (#292). The legs the diver
/// planned (before [ascentStart]) and the ascent on [startGas], the gas the
/// last level ends on, are held to the hard 1.6 bar ceiling; a gas switched
/// to on the ascent is held to [decoPpo2Max]. Every leg is held to the
/// hypoxic floor. The CCR loop is not checked: its ppO₂ is the setpoint.
List<Ppo2Warning> _ocPpo2Warnings({
  required List<AscentStop> legs,
  required int ascentStart,
  required DiveGasMix? startGas,
  required double decoPpo2Max,
}) {
  final planned = legs.take(ascentStart);
  final ascent = legs.skip(ascentStart);
  ({DiveGasMix gas, double fromMeters, double toMeters}) leg(AscentStop s) =>
      (gas: s.gas, fromMeters: s.depthStartMeters, toMeters: s.depthEndMeters);
  final warnings = legPpo2Warnings(
    planned.map(leg),
    maxPpo2For: (_) => kDecoPpo2MaxDefault,
  );
  for (final w in legPpo2Warnings(
    ascent.map(leg),
    maxPpo2For: (g) => g == startGas ? kDecoPpo2MaxDefault : decoPpo2Max,
  )) {
    final i = warnings
        .indexWhere((p) => p.gas == w.gas && p.tooLow == w.tooLow);
    if (i < 0) {
      warnings.add(w);
    } else if ((w.ppo2 - w.limit).abs() >
        (warnings[i].ppo2 - warnings[i].limit).abs()) {
      warnings[i] = w;
    }
  }
  return warnings;
}

/// Standard metabolic O2 burn for an adult diver under load. Used as
/// the CCR estimate — the loop is closed, so the only O2 leaving the
/// system is what the diver metabolises (plus any vented gas, which a
/// well-tuned CCR keeps near zero).
const double _ccrMetabolicO2LPerMin = 1.0;

/// Litres of gas one leg uses, from its average depth.
///
/// CCR: the metabolic O2 burn, whatever the depth. OC: SAC × ambient pressure
/// × [gasFraction] × minutes; pass a gas's O2 fraction for its O2 share.
double legVolumeLitres({
  required DivePlanMode mode,
  required double avgDepthMeters,
  required Duration duration,
  required int ocSacLPerMin,
  double gasFraction = 1.0,
}) {
  final minutes = duration.inSeconds / 60.0;
  if (mode == DivePlanMode.cc) return _ccrMetabolicO2LPerMin * minutes;
  final ambient = ambientPressureBar(avgDepthMeters,
      surfacePressureBar: kStandardAtmosphereBar);
  // The fraction goes before the minutes: another order can change the last
  // bit of the O2 total.
  return ocSacLPerMin * ambient * gasFraction * minutes;
}

/// Estimates litres of O2 consumed over the planned dive.
///
/// CCR: metabolic rate × runtime — depth-independent.
///
/// OC: each leg uses fO2 × ambient × SAC × duration, where SAC comes
/// from the caller (defaults to 20 L/min if omitted).
double _estimateOxygenConsumed({
  required DivePlanMode mode,
  required List<AscentStop> profile,
  required List<AscentStop> diveAscent,
  required Duration totalRuntime,
  int ocSacLPerMin = 20,
}) {
  if (mode == DivePlanMode.cc) {
    return _ccrMetabolicO2LPerMin * (totalRuntime.inSeconds / 60.0);
  }
  // OC — sum the per-leg consumption.
  double total = 0;
  void accumulate(List<AscentStop> legs) {
    for (final s in legs) {
      final avgDepth = (s.depthStartMeters + s.depthEndMeters) / 2.0;
      total += legVolumeLitres(
        mode: mode,
        avgDepthMeters: avgDepth,
        duration: s.duration,
        ocSacLPerMin: ocSacLPerMin,
        gasFraction: s.gas.oxygenPercent / 100.0,
      );
    }
  }

  accumulate(profile);
  accumulate(diveAscent);
  return total;
}
