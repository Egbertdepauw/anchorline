/// Team bailout distribution — splits the SET of bailout stages across
/// a buddy team so the per-diver carry count shrinks.
///
/// Volume model: the bottom stage is the diver's own, deco gas is shared.
/// A diver who loses their rebreather leaves the bottom alone, so each diver
/// carries a full bottom stage, sized from that diver's own ascent. On the
/// way up the team stays together and hands gas over, so a deco gas is
/// carried by some divers and its volume is split over them.
///
/// Distribution rules:
///   1. Every diver carries one stage of the bottom mix.
///   2. Every diver ALSO carries the "must-have" shallow deco gas (the
///      richest non-O₂ deco gas in the plan — typically EAN 50), so every
///      diver has a bottom + deco chain to the shallow stops.
///   3. Remaining deco-gas stages (intermediates, O₂) are carried by
///      one diver each, assigned round-robin to whichever diver has the
///      fewest stages so far.
///
/// Sizing: each diver's bailout ascent is planned again with ONLY the gases
/// that diver carries ([TeamAscentPlanner], the solo planner on a reduced
/// gas list). The solo schedule is no use here: a diver without O₂ stays on
/// EAN 50 through the shallow stops, which the solo plan with all gases
/// doesn't show.
///   - Bottom gas: the diver's own litres, not divided.
///   - Deco gas G: the largest litres of G over the divers who carry G,
///     divided evenly over those carriers.
///   - Tank picks come from the same [recommend] used for solo plans.
///
/// A diver whose own ascent can't be completed (an unsolved stop, a gas
/// outside its ppO₂ limits) carries that on their [TeamCarry], as the solo
/// result does.
library;

import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;
import 'icd.dart' show IcdRisk, detectIcdRisks;
import 'bailout_result.dart' show BailoutResult, Ppo2Warning;
import 'tank_recommender.dart' show TankRecommendation, TankSpec, recommend;

/// Plans a bailout ascent that may breathe only [gases] and returns it as
/// the solo planner would (litres per gas in [BailoutResult.perGas], and
/// the unsolved stop and ppO₂ warnings). Only those three parts of the
/// result are used.
typedef TeamAscentPlanner = BailoutResult Function(List<DiveGasMix> gases);

/// One diver's contribution to the team carry.
class TeamCarry {
  /// 1-based diver index.
  final int diverIndex;

  /// Stages this diver carries. Each stage = one tank of one gas.
  final List<TeamGasStage> stages;

  /// Depth of a stop this diver's own gases can't clear; null when their
  /// own ascent is solved.
  final double? unsolvedStopDepthMeters;

  /// Gases this diver would breathe outside their ppO₂ limits on their own
  /// ascent.
  final List<Ppo2Warning> ppo2Warnings;

  /// Gas switches in this diver's own ascent that break the rule of fifths.
  /// Their gases can differ from the solo plan's, so the solo ICD result
  /// doesn't cover them (#427).
  final List<IcdRisk> icdRisks;

  const TeamCarry({
    required this.diverIndex,
    required this.stages,
    this.unsolvedStopDepthMeters,
    this.ppo2Warnings = const [],
    this.icdRisks = const [],
  });
}

/// A single stage carried by one team member.
class TeamGasStage {
  final DiveGasMix gas;

  /// Litres of gas in this individual stage (one diver, one tank).
  final double perStageVolumeL;

  /// Tank recommendation for [perStageVolumeL]. Null only when the tank
  /// catalogue is empty.
  final TankRecommendation? tank;

  const TeamGasStage({
    required this.gas,
    required this.perStageVolumeL,
    required this.tank,
  });
}

/// Distribute the [solo] plan across a team of [teamSize] divers and
/// return one [TeamCarry] per diver. [solo] decides which gases are
/// carried; [planOwnAscent] sizes them (see the library doc). [reserveBar]
/// is the bailout reserve every recommended fill keeps.
///
/// Returns an empty list when [teamSize] ≤ 1 (no distribution needed
/// — the solo plan IS the carry).
List<TeamCarry> distributeForTeam({
  required BailoutResult solo,
  required int teamSize,
  required List<TankSpec> availableTanks,
  required TeamAscentPlanner planOwnAscent,
  int reserveBar = 0,
}) {
  if (teamSize <= 1) return const [];

  // Used gases sorted largest-volume first so the biggest stages go to
  // empty divers earliest (keeps the carry count balanced).
  final usedGases = solo.perGas.entries
      .where((e) => e.value.requiredL > 0)
      .toList()
    ..sort((a, b) => b.value.requiredL.compareTo(a.value.requiredL));
  if (usedGases.isEmpty) return const [];

  // Bottom mix = the lowest-O₂ gas the plan actually used.
  final bottomMix = usedGases
      .map((e) => e.key)
      .reduce((a, b) => a.oxygenPercent <= b.oxygenPercent ? a : b);

  // Must-have shallow deco gas = richest non-O₂ deco gas in the plan,
  // typically EAN 50. The "minimum self-bailout chain" is bottom +
  // this gas, getting any diver from depth to a 6 m hold solo. Null
  // when the plan has no deco gas at all (shallow dive) or only O₂.
  DiveGasMix? mustHaveDeco;
  for (final entry in usedGases) {
    final gas = entry.key;
    if (gas == bottomMix) continue;
    if (gas.oxygenPercent >= 100) continue; // skip pure O₂
    if (mustHaveDeco == null ||
        gas.oxygenPercent > mustHaveDeco.oxygenPercent) {
      mustHaveDeco = gas;
    }
  }

  // Track per-diver gas assignments.
  final assigned = List.generate(teamSize, (_) => <DiveGasMix>[]);

  // Step 1: every diver carries one bottom-mix stage.
  for (final list in assigned) {
    list.add(bottomMix);
  }

  // Step 2: every diver also carries the must-have shallow deco gas.
  if (mustHaveDeco != null) {
    for (final list in assigned) {
      list.add(mustHaveDeco);
    }
  }

  // Step 3: remaining deco gases distribute round-robin to the diver
  // with the fewest stages so far.
  for (final entry in usedGases) {
    final gas = entry.key;
    if (gas == bottomMix) continue;
    if (gas == mustHaveDeco) continue;
    var minIdx = 0;
    for (var i = 1; i < teamSize; i++) {
      if (assigned[i].length < assigned[minIdx].length) minIdx = i;
    }
    assigned[minIdx].add(gas);
  }

  // Step 4: plan every diver's own ascent on their own gases. Divers with
  // the same gases share one planner run.
  final cache = <String, BailoutResult>{};
  BailoutResult ownAscent(List<DiveGasMix> gases) {
    final sorted = [...gases]..sort((a, b) {
        final o = a.oxygenPercent.compareTo(b.oxygenPercent);
        return o != 0 ? o : a.heliumPercent.compareTo(b.heliumPercent);
      });
    final key =
        sorted.map((g) => '${g.oxygenPercent}/${g.heliumPercent}').join(',');
    return cache.putIfAbsent(key, () => planOwnAscent(sorted));
  }

  final own = [for (final gases in assigned) ownAscent(gases)];
  double litres(int diver, DiveGasMix gas) =>
      own[diver].perGas[gas]?.requiredL ?? 0.0;

  // Deco gas: the largest need among its carriers, shared by them all.
  final decoPerStage = <DiveGasMix, double>{};
  for (final gas in {for (final list in assigned) ...list}) {
    if (gas == bottomMix) continue;
    var carriers = 0;
    var required = 0.0;
    for (var i = 0; i < teamSize; i++) {
      if (!assigned[i].contains(gas)) continue;
      carriers++;
      if (litres(i, gas) > required) required = litres(i, gas);
    }
    decoPerStage[gas] = required / carriers;
  }

  final out = <TeamCarry>[];
  for (var i = 0; i < teamSize; i++) {
    final stages = <TeamGasStage>[];
    for (final gas in assigned[i]) {
      final perStage = gas == bottomMix ? litres(i, gas) : decoPerStage[gas]!;
      // A deco gas that no carrier breathes on their own ascent needs no
      // stage.
      if (perStage <= 0) continue;
      stages.add(TeamGasStage(
        gas: gas,
        perStageVolumeL: perStage,
        tank: recommend(
          volumeLitres: perStage,
          availableTanks: availableTanks,
          reserveBar: reserveBar,
        ),
      ));
    }
    out.add(TeamCarry(
      diverIndex: i + 1,
      stages: stages,
      unsolvedStopDepthMeters: own[i].unsolvedStopDepthMeters,
      ppo2Warnings: own[i].ppo2Warnings,
      icdRisks: detectIcdRisks(own[i].stops),
    ));
  }
  return out;
}
