/// Bailout planner orchestrator.
///
/// [planBailout] is the single entry point for the bailout planning feature.
/// It detects the planning scenario, builds the gas list, runs the ascent
/// simulator, and wraps the result in a [BailoutResult].
///
/// **Scenario A** — user has defined explicit bailout tanks.
///   - Gas list: user-supplied tanks, sorted bottom-mix first.
///   - Verdict: compares required vs available volume for every gas.
///
/// **Scenario B** — no user tanks supplied; planner picks standard mixes and
///   recommends a tank from the supplied catalogue.
///   - Gas list: resolved bottom mix + [minimalDecoGasesForDepth], and more
///     when a gas overflows the largest tank.
///   - Verdict: sufficient if a tank recommendation exists for every gas.
library;

import 'dart:math' as math;

import '../../analysis/gas_density.dart' show gasDensityAt;
import '../ambient_pressure.dart';
import '../deco/ppo2_limits.dart'
    show
        kDecoPpo2MaxDefault,
        kMinBreathablePpo2,
        legPpo2Warnings,
        overMax,
        ppo2AtDepth,
        ppo2Severity,
        ppo2SwitchDepth;
import '../deco/deco_planner.dart' show standardSwitchDepth;
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;
import 'ascent_simulator.dart' show AscentPlan, AscentStop, simulateAscent;
import 'bailout_result.dart';
import 'mix_resolver.dart'
    show bottomPpo2Limit, kBailoutCapableTankPpo2Max, resolveBottomMix;
import 'overhead_exit.dart'
    show OverheadExitPlan, OverheadRoute, simulateOverheadExit;
import 'standard_mixes.dart'
    show kO2, kTx2135, kTx3525, minimalDecoGasesForDepth;
import 'tank_recommender.dart'
    show TankSpec, aluminiumFillNote, recommend;
import '../gas_naming.dart';

// ---------------------------------------------------------------------------
// Public API
// ---------------------------------------------------------------------------

/// Plan an open-circuit bailout ascent.
///
/// Parameters
/// ----------
/// [maxDepthMeters]      Maximum depth reached on the dive (metres).
/// [recordedDiluent]     Diluent recorded by the dive computer, if known.
/// [tissueN2Bar]         16-element list: N2 tissue loads at trigger point.
/// [tissueHeBar]         16-element list: He tissue loads at trigger point.
/// [userBailoutTanks]    User-defined bailout gas mixes (Scenario A).
///                       Pass an empty list to trigger Scenario B.
/// [userTankVolumesL]    Available volume in litres per user tank (Scenario A).
/// [bailoutCapableDiluent] Whether the diluent is bailout-capable; picks the
///                       bottom-mix table and PPO2 limit for mix resolution.
/// [gfLow]               Low gradient factor (1–100).
/// [gfHigh]              High gradient factor (1–100).
/// [sacBottom]           Surface-equivalent air consumption at depth (L/min).
/// [sacDeco]             Surface-equivalent air consumption at deco (L/min).
/// [ascentRateFast]      Ascent rate up to the first stop (m/min).
/// [ascentRateSlow]      Ascent rate from the first stop up (m/min).
/// [availableTanks]      Tank catalogue for Scenario B recommendations, in any
///                       order.
/// [reserveBar]          Bailout reserve per cylinder (Settings → Planning),
///                       0 by default. Scenario B recommends fills that keep
///                       it. Scenario A takes litres already net of it (see
///                       `usableGasLitres`).
/// [decoPpo2Max]         Highest ppO₂ for an OC deco gas (Settings →
///                       Planning), which places the gas switches (#292).
/// [bottomPpo2Max]       The diver's highest ppO₂ for the bottom bailout gas
///                       (Settings → Planning, #541), used for every check of
///                       that gas and at every depth. Null: [bottomPpo2Limit],
///                       and [kBailoutCapableTankPpo2Max] for the user's tanks
///                       with [bailoutCapableDiluent].
/// [route]               Overhead exit route (#417). With one, the bailout
///                       starts at the route's start (the turn), follows it
///                       back out, and [triggerDepthMeters] is ignored. Null
///                       is the open-water ascent.
BailoutResult planBailout({
  required double maxDepthMeters,
  required DiveGasMix? recordedDiluent,
  required List<double> tissueN2Bar,
  required List<double> tissueHeBar,
  required List<DiveGasMix> userBailoutTanks,
  required Map<DiveGasMix, double> userTankVolumesL,
  required bool bailoutCapableDiluent,
  required int gfLow,
  required int gfHigh,
  required int sacBottom,
  required int sacDeco,
  required int ascentRateFast,
  required int ascentRateSlow,
  required List<TankSpec> availableTanks,
  double? triggerDepthMeters,
  double decoPpo2Max = kDecoPpo2MaxDefault,
  double? bottomPpo2Max,
  int reserveBar = 0,
  OverheadRoute? route,
}) {
  // The OC ascent starts from where the bailout was triggered (typically
  // the latest substantial-depth sample on a multi-level dive). Bottom
  // mix selection + deco-staging tier still go off true max depth so the
  // mix is breathable at the deepest point the diver actually visited.
  final triggerDepth = triggerDepthMeters ?? maxDepthMeters;
  final bottomLimit = bottomPpo2Max ?? bottomPpo2Limit(maxDepthMeters);
  // -------------------------------------------------------------------------
  // 1. Detect scenario
  // -------------------------------------------------------------------------
  final scenario = userBailoutTanks.isNotEmpty
      ? BailoutScenario.tanksDefined
      : BailoutScenario.standardGases;

  // -------------------------------------------------------------------------
  // 2. Build available-gas list
  // -------------------------------------------------------------------------
  List<DiveGasMix> gases;

  if (scenario == BailoutScenario.tanksDefined) {
    // Scenario A: sort user tanks so the bottom mix (lowest O2) comes first,
    // then deco gases in ascending MOD order (ascending O2 %). If the user
    // hasn't defined a tank that's safe at trigger depth, fall back to a
    // resolved standard bottom mix — the diver still needs something to
    // breathe at depth, and the planner shouldn't silently pick a deco gas.
    gases = _sortGasesForAscent(List<DiveGasMix>.from(userBailoutTanks));
    // This is the limit the ascent then holds the bottom mix to (#292),
    // except with a bailout-capable diluent and no limit set by the diver:
    // then it is stricter than the ascent and its warnings, so a tank refused
    // here can be within their limit.
    final tankLimit = bottomPpo2Max ??
        (bailoutCapableDiluent ? kBailoutCapableTankPpo2Max : bottomLimit);
    if (gases.isEmpty || !_isSafeAtDepth(gases.first, maxDepthMeters, tankLimit)) {
      final fallbackBottom = resolveBottomMix(
        recordedDiluent: recordedDiluent,
        maxDepthMeters: maxDepthMeters,
        bailoutCapableDiluent: bailoutCapableDiluent,
        bottomPpo2Max: bottomPpo2Max,
      );
      gases = [fallbackBottom, ...gases];
    }
  } else {
    // Scenario B: resolve an OC bottom mix and prepend it to a
    // depth-appropriate deco gas list. The bottom mix is mandatory — the
    // diver is on OC bailout, so even if the CCR diluent would have been
    // breathable at depth, OC bailout still needs a gas that can be
    // inhaled at trigger depth.
    final bottomMix = resolveBottomMix(
      recordedDiluent: recordedDiluent,
      maxDepthMeters: maxDepthMeters,
      bailoutCapableDiluent: bailoutCapableDiluent,
      bottomPpo2Max: bottomPpo2Max,
    );

    // Depth-based staging applies to Scenario B regardless of the user's
    // Settings → bailout-capable diluent toggle. The toggle controls bottom-mix
    // selection + PPO2 limits during [resolveBottomMix]; the deco-gas
    // ladder is a planning convention (1/2/3 stages by depth) that holds
    // for any technical OC bailout.
    final decoGases = minimalDecoGasesForDepth(maxDepthMeters);
    gases = [bottomMix, ...decoGases];
  }

  // -------------------------------------------------------------------------
  // 3. Run ascent simulator (with volume-driven escalation in Scenario B)
  // -------------------------------------------------------------------------
  // Scenario B starts from the minimum ladder (see [minimalDecoGasesForDepth])
  // and escalates only when an actual gas volume overflows the largest
  // tank in the catalogue:
  //
  //   - bottom-mix overflow → insert TX 21/35 (deeper switch first), then
  //     TX 35/25 if even that isn't enough. The diver carries the fewest
  //     intermediate stages that keep bottom-mix inside one tank.
  //   - deco-gas overflow with no O₂ yet → add O₂ to shorten the EAN 50
  //     leg (covers the 22–65 m window where the minimum ladder is just
  //     [bottom, EAN50]).
  //
  // Bounded to one of each escalation step, so the loop is guaranteed to
  // terminate.
  final startDepth = route?.startDepthMeters ?? triggerDepth;
  Set<DiveGasMix> bottomLimitedGases(List<DiveGasMix> gases) =>
      bottomPpo2Max == null
          ? const {}
          : _startGasesOver(gases, startDepth, bottomPpo2Max, decoPpo2Max);
  AscentPlan openWaterAscent(List<DiveGasMix> gases) => simulateAscent(
        triggerDepthMeters: triggerDepth,
        initialN2Bar: tissueN2Bar,
        initialHeBar: tissueHeBar,
        availableGases: gases,
        gfLow: gfLow,
        gfHigh: gfHigh,
        ascentRateFast: ascentRateFast,
        ascentRateSlow: ascentRateSlow,
        sacBottom: sacBottom,
        sacDeco: sacDeco,
        decoPpo2Max: decoPpo2Max,
        bottomPpo2Max: bottomLimit,
        bottomLimitedGases: bottomLimitedGases(gases),
      );
  // The stage pickups of each exit plan, for the result (#417).
  final pickupsOf = Expando<OverheadExitPlan>();
  AscentPlan simulate(List<DiveGasMix> gases) {
    final r = route;
    if (r != null) {
      final exit = simulateOverheadExit(
        route: r,
        initialN2Bar: tissueN2Bar,
        initialHeBar: tissueHeBar,
        availableGases: gases,
        gfLow: gfLow,
        gfHigh: gfHigh,
        ascentRateFast: ascentRateFast,
        ascentRateSlow: ascentRateSlow,
        sacBottom: sacBottom,
        sacDeco: sacDeco,
        decoPpo2Max: decoPpo2Max,
        bottomPpo2Max: bottomLimit,
        bottomLimitedGases: bottomLimitedGases(gases),
      );
      pickupsOf[exit.plan] = exit;
      return exit.plan;
    }
    return openWaterAscent(gases);
  }

  List<Ppo2Warning> warningsFor(List<DiveGasMix> gases, AscentPlan plan) =>
      ppo2Warnings(
        bottomMix: gases.first,
        maxDepthMeters: maxDepthMeters,
        stops: plan.stops,
        decoPpo2Max: decoPpo2Max,
        bottomPpo2Max: bottomPpo2Max,
      );

  AscentPlan plan;
  while (true) {
    plan = simulate(gases);
    if (scenario != BailoutScenario.standardGases) break;
    final largestTankCapacityL = availableTanks.isEmpty
        ? 0.0
        : availableTanks
            .map((t) =>
                t.waterCapacityL * (t.ratedPressureBar - reserveBar))
            .reduce((a, b) => a > b ? a : b);

    // Find the first gas (if any) whose required volume overflows one tank.
    DiveGasMix? overflowGas;
    for (final entry in plan.volumeByGas.entries) {
      if (entry.value > largestTankCapacityL) {
        overflowGas = entry.key;
        break;
      }
    }
    if (overflowGas == null) break;

    // Identify the bottom mix as the lowest-O2 gas currently in the list.
    final bottomMix = gases
        .reduce((a, b) => a.oxygenPercent <= b.oxygenPercent ? a : b);

    var escalated = false;
    if (overflowGas == bottomMix) {
      // Insert intermediate trimixes deepest-first. Only useful if the
      // dive is actually deeper than the intermediate's switch depth.
      if (maxDepthMeters > 57 && !gases.contains(kTx2135)) {
        gases = [...gases, kTx2135];
        escalated = true;
      } else if (maxDepthMeters > 36 && !gases.contains(kTx3525)) {
        gases = [...gases, kTx3525];
        escalated = true;
      }
    }
    if (!escalated && !gases.contains(kO2)) {
      // Deco-gas overflow (or unhandled bottom-mix overflow at shallow
      // depths) — add O₂ if it isn't already on the list.
      gases = [...gases, kO2];
      escalated = true;
    }
    if (!escalated) break; // exhausted escalations, accept the overflow
  }

  // -------------------------------------------------------------------------
  // 3b. Trivial-gas pruning (Scenario B only)
  // -------------------------------------------------------------------------
  // The simulator picks the "best gas" at every depth, so on an NDL
  // bailout from say 25 m it switches to EAN 50 at the 21 m switch
  // and uses 30 L of it on the way to surface. That isn't a real
  // "stage to carry" — no one carries an AL40 for 30 L of gas. Drop
  // deco gases whose consumption is below the meaningful-stage
  // threshold and re-simulate so the table + perGas reflect the
  // actually-needed ladder.
  if (scenario == BailoutScenario.standardGases) {
    const minUsefulStageL = 200.0;
    final bottomMix = gases
        .reduce((a, b) => a.oxygenPercent <= b.oxygenPercent ? a : b);
    final trivial = plan.volumeByGas.entries
        .where((e) => e.key != bottomMix && e.value < minUsefulStageL)
        .map((e) => e.key)
        .toSet();
    if (trivial.isNotEmpty) {
      // A gas that keeps the ascent breathable is not trivial, however
      // little of it is used: without EAN 50 a 15/55 bottom mix would be
      // breathed to the surface at 0.15 bar (#292). Pruning may not add a
      // ppO₂ warning or make one worse.
      final pruned = gases.where((g) => !trivial.contains(g)).toList();
      final prunedPlan = simulate(pruned);
      if (_noWorse(
          warningsFor(pruned, prunedPlan), warningsFor(gases, plan))) {
        gases = pruned;
        plan = prunedPlan;
      }
    }
  }

  // -------------------------------------------------------------------------
  // 4. Build per-gas usage
  // -------------------------------------------------------------------------
  final perGas = <DiveGasMix, GasUsage>{};

  if (scenario == BailoutScenario.tanksDefined) {
    // Scenario A: compare required vs available.
    for (final entry in plan.volumeByGas.entries) {
      final gas = entry.key;
      final required = entry.value;
      final available = userTankVolumesL[gas]; // null if not in map
      perGas[gas] = GasUsage(
        requiredL: required,
        availableL: available ?? 0.0,
      );
    }
    // Also include user tanks that weren't used (required = 0).
    for (final gas in userBailoutTanks) {
      if (!perGas.containsKey(gas)) {
        perGas[gas] = GasUsage(
          requiredL: 0.0,
          availableL: userTankVolumesL[gas] ?? 0.0,
        );
      }
    }
  } else {
    // Scenario B: recommend a tank for each gas that was used.
    for (final entry in plan.volumeByGas.entries) {
      final gas = entry.key;
      final required = entry.value;
      final rec = recommend(
        volumeLitres: required,
        availableTanks: availableTanks,
        reserveBar: reserveBar,
      );
      perGas[gas] = GasUsage(
        requiredL: required,
        recommendedTank: rec,
      );
    }
  }

  // -------------------------------------------------------------------------
  // 5. Compute verdict
  // -------------------------------------------------------------------------
  BailoutVerdict verdict;
  if (scenario == BailoutScenario.tanksDefined) {
    verdict = _verdictScenarioA(perGas);
  } else {
    verdict = _verdictScenarioB(perGas);
  }

  // -------------------------------------------------------------------------
  // 6. Build verdict details
  // -------------------------------------------------------------------------
  // Prepend a one-line summary of the bottom-mix's worst-case PPO2 and
  // gas density at TRUE max depth (not the trigger). The diver needs to
  // know the mix is breathable at the deepest moment they actually
  // visited, not just where the bailout would start.
  final bottomMix = gases.first;
  // The same ppO₂ the limits are checked with (#292).
  final bottomPpo2 = ppo2AtDepth(bottomMix, maxDepthMeters);
  final bottomDensity = gasDensityAt(
    depthMeters: maxDepthMeters,
    o2Fraction: bottomMix.oxygenPercent / 100.0,
    heFraction: bottomMix.heliumPercent / 100.0,
    surfacePressureBar: kStandardAtmosphereBar,
  );
  final bottomLabel = _gasLabel(bottomMix);
  final bottomLine = 'Bottom $bottomLabel @ ${maxDepthMeters.toStringAsFixed(0)} m'
      ' · PPO2 ${bottomPpo2.toStringAsFixed(2)}'
      ' · ρ ${bottomDensity.toStringAsFixed(1)} g/L';

  final unsolvedAt = plan.unsolvedStopDepthMeters;
  final details = [bottomLine, ..._buildVerdictDetails(perGas, scenario)];
  // Enough gas for an ascent that can't be completed is not enough.
  if (unsolvedAt != null) verdict = BailoutVerdict.insufficient;
  // Nor is enough of a gas that can't be breathed where it is used (#292).
  final warnings = warningsFor(gases, plan);
  if (warnings.isNotEmpty) verdict = BailoutVerdict.insufficient;

  return BailoutResult(
    scenario: scenario,
    totalTime: plan.totalTime,
    stops: plan.stops,
    perGas: perGas,
    verdict: verdict,
    verdictDetails: details,
    ppo2Warnings: warnings,
    unsolvedStopDepthMeters: unsolvedAt,
    stagePickups: [
      for (final p in pickupsOf[plan]?.pickups ?? const <StagePickup>[])
        if (p.gas != gases.first) p,
    ],
    routeDuration: route?.duration,
  );
}

/// Gases in a bailout plan that can't be breathed where they are used
/// (#305, #292). Only gases breathed on a leg of [stops] count:
/// - the bottom mix at [maxDepthMeters] above [bottomPpo2Max], or
///   [bottomPpo2Limit] when the diver set none (its
///   ascent legs are shallower, so this is its worst point);
/// - every other gas above [decoPpo2Max] at the deepest point of a leg;
/// - every gas below [kMinBreathablePpo2] at the shallowest point of a leg.
/// The fall-backs in the planner ([resolveBottomMix]'s last candidate, the
/// deco planner's least-bad gas) can return such a gas. One warning per
/// gas and direction: the worst.
///
/// Ambient pressure is 1 bar plus 1 bar per 10 m, as in [resolveBottomMix]
/// and the standard switch table.
List<Ppo2Warning> ppo2Warnings({
  required DiveGasMix bottomMix,
  required double maxDepthMeters,
  required List<AscentStop> stops,
  double decoPpo2Max = kDecoPpo2MaxDefault,
  double? bottomPpo2Max,
}) =>
    legPpo2Warnings(
      [
        if (stops.any((s) => s.gas == bottomMix))
          (
            gas: bottomMix,
            fromMeters: maxDepthMeters,
            toMeters: maxDepthMeters,
          ),
        for (final s in stops)
          (
            gas: s.gas,
            fromMeters: s.depthStartMeters,
            toMeters: s.depthEndMeters,
          ),
      ],
      maxPpo2For: (g) => g == bottomMix
          ? bottomPpo2Max ?? bottomPpo2Limit(maxDepthMeters)
          : decoPpo2Max,
    );

// ---------------------------------------------------------------------------
// Private helpers
// ---------------------------------------------------------------------------

/// The gases after the first (the bottom mix) that are over [bottomPpo2Max] at
/// [startDepthMeters] but that the ascent could still start on (#541). The deco
/// limit alone lets it: 21/35 has its table switch at 57 m, so from 55 m it
/// would be breathed at once although the diver's limit refused it as bottom
/// gas. A gas switched to further up isn't in the set and keeps its own limit.
Set<DiveGasMix> _startGasesOver(List<DiveGasMix> gases, double startDepthMeters,
    double bottomPpo2Max, double decoPpo2Max) {
  // With no bottom mix within the limit, the ascent looks for another gas.
  final bottomOver = overMax(gases.first, startDepthMeters, bottomPpo2Max);
  return {
    for (final g in gases.skip(1))
      if (overMax(g, startDepthMeters, bottomPpo2Max) &&
          (bottomOver ||
              math.min(standardSwitchDepth(g),
                      ppo2SwitchDepth(g, decoPpo2Max)) >=
                  startDepthMeters))
        g,
  };
}

/// True when [after] has no warning [before] lacks (same gas and
/// direction) and none further past its limit than in [before].
bool _noWorse(List<Ppo2Warning> after, List<Ppo2Warning> before) {
  for (final w in after) {
    final match =
        before.where((b) => b.gas == w.gas && b.tooLow == w.tooLow);
    if (match.isEmpty) return false;
    if (ppo2Severity([w]) > ppo2Severity([match.first]) + 1e-9) return false;
  }
  return true;
}

/// Sorts gases so the lowest-O2 mix comes first (bottom mix), then deco
/// gases are ordered by ascending O2 % (ascending MOD from deep to shallow).
List<DiveGasMix> _sortGasesForAscent(List<DiveGasMix> gases) {
  gases.sort((a, b) => a.oxygenPercent.compareTo(b.oxygenPercent));
  return gases;
}

/// True when [gas]'s PPO2 at [depthMeters] is ≤ [ppo2Limit] bar, on the
/// convention the warnings use (#292).
bool _isSafeAtDepth(DiveGasMix gas, double depthMeters, double ppo2Limit) =>
    !overMax(gas, depthMeters, ppo2Limit);

/// Verdict for Scenario A (user-defined tanks).
BailoutVerdict _verdictScenarioA(Map<DiveGasMix, GasUsage> perGas) {
  var anyShortfall = false;
  var anyZeroAvailable = false;
  var anyOk = false;

  for (final usage in perGas.values) {
    if (usage.requiredL <= 0.0) continue; // unused gas, skip
    final available = usage.availableL ?? 0.0;
    if (available <= 0.0) {
      anyZeroAvailable = true;
    } else if (available < usage.requiredL) {
      anyShortfall = true;
    } else {
      anyOk = true;
    }
  }

  if (anyZeroAvailable) return BailoutVerdict.insufficient;
  if (anyShortfall) {
    return anyOk
        ? BailoutVerdict.partialShortfall
        : BailoutVerdict.insufficient;
  }
  return BailoutVerdict.sufficient;
}

/// Verdict for Scenario B (standard gases / catalogue recommendation).
BailoutVerdict _verdictScenarioB(Map<DiveGasMix, GasUsage> perGas) {
  for (final usage in perGas.values) {
    if (usage.requiredL <= 0.0) continue;
    if (usage.recommendedTank == null) return BailoutVerdict.insufficient;
  }
  return BailoutVerdict.sufficient;
}

/// Builds one human-readable line per gas.
List<String> _buildVerdictDetails(
  Map<DiveGasMix, GasUsage> perGas,
  BailoutScenario scenario,
) {
  final lines = <String>[];

  for (final entry in perGas.entries) {
    final gas = entry.key;
    final usage = entry.value;
    final label = _gasLabel(gas);
    // Rounded up: never show less gas than the ascent needs.
    final reqL = usage.requiredL.ceil();

    if (scenario == BailoutScenario.tanksDefined) {
      // The sign comes from the exact litres, as in the verdict, so
      // rounding never shows a shortfall as a tick (#298).
      final avail = usage.availableL ?? 0.0;
      if (avail >= usage.requiredL) {
        final surplus = (avail - usage.requiredL).floor();
        lines.add('$label ${reqL}L ✓ (+${surplus}L available)');
      } else {
        final need = (usage.requiredL - avail).ceil();
        lines.add('$label ${reqL}L short = need +${need}L');
      }
    } else {
      final rec = usage.recommendedTank;
      if (rec != null) {
        final qty = rec.count > 1 ? '${rec.count}× ' : '';
        lines.add(
          '$label ${reqL}L → $qty${rec.tank.name} @ ${rec.minFillPressureBar} bar',
        );
        final note = aluminiumFillNote(rec);
        if (note != null) lines.add('  $note');
      } else {
        lines.add('$label ${reqL}L → no suitable tank in catalogue');
      }
    }
  }

  return lines;
}

/// Short human-readable label for a gas mix.
String _gasLabel(DiveGasMix gas) =>
    gasMixName(gas.oxygenPercent, gas.heliumPercent);
