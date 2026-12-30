import 'package:material_ui/material_ui.dart';
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;
import 'package:subsurface_core/data/models/sample_set.dart';

import '../../../analysis/bailout/bailout_inputs.dart';
import '../../../analysis/bailout/bailout_planner.dart';
import '../../../analysis/bailout/bailout_result.dart' show BailoutResult;
import '../../../analysis/bailout/overhead_exit.dart' show routeFromSamples;
import '../../../analysis/bailout/overhead_keep_depths.dart'
    show stageSwitchDepths;
import '../../../analysis/bailout/overhead_turn.dart';
import '../../../analysis/bailout/tank_recommender.dart';
import '../../../analysis/bailout/team_bailout.dart' show distributeForTeam;
import '../../../data/db/database.dart';
import '../../../data/db/equipment_dao.dart';
import '../../notifiers/dive_annotations_notifier.dart';
import '../../notifiers/settings_notifier.dart';
import '../../util/bailout_carry_inputs.dart';
import '../../widgets/bailout_section.dart';
import 'dive_detail_inputs.dart';

/// The bailout check of a logged rebreather dive: the open-circuit ascent
/// from the end of the bottom time, or from the turn of an overhead dive, on
/// the bailout gas the diver carried (standard gases when none is stored).
/// Hidden by the screen on an open-circuit dive.
class DiveBailoutPanel extends StatelessWidget {
  const DiveBailoutPanel({
    super.key,
    required this.dive,
    required this.carryDiveId,
    required this.samples,
    required this.mappedCylinders,
    required this.overhead,
    required this.turn,
    required this.equipmentDao,
    required this.annotationsNotifier,
    required this.settingsNotifier,
    required this.replayDeco,
  });

  /// Synthetic for a merged dive: its id has no `dives` row, so read stored
  /// rows with [carryDiveId] instead.
  final Dive dive;

  /// The real dive the carry rows are stored against. For a merged dive that
  /// is its earliest member.
  final String carryDiveId;
  final SampleSet samples;

  /// The cylinder mapped to each pressure channel; empty without mappings.
  final Map<int, Cylinder> mappedCylinders;

  /// The overhead switch in force, or null when the dive has none (not a CCR
  /// dive).
  final bool? overhead;

  /// Where an overhead dive turned. Null with the switch off, or when the dive
  /// is too short for a turn.
  final OverheadTurn? turn;
  final EquipmentDao equipmentDao;
  final DiveAnnotationsNotifier annotationsNotifier;
  final SettingsNotifier settingsNotifier;
  final ReplayDeco replayDeco;

  @override
  Widget build(BuildContext context) {
    // Subscribe to dive_bailout_carry and cylinders changes so adding/editing
    // a carry row or a cylinder role re-plans automatically. Combined with
    // settingsNotifier for SAC / ascent-rate / bailout-capable diluent changes.
    return StreamBuilder<void>(
      stream: equipmentDao.watchDiveBailoutCarry(),
      builder: (context, _) => FutureBuilder<DiveCarryRows>(
        // Written against annotationsDiveId (principle 5), so read it
        // there too, or a merged dive falls back to standard gases (#298).
        future: loadDiveCarryRows(equipmentDao, carryDiveId),
        builder: (context, snap) {
          return _body(snap.data ?? const DiveCarryRows());
        },
      ),
    );
  }

  Widget _body(DiveCarryRows carryRows) {
    return ListenableBuilder(
      listenable: settingsNotifier,
      builder: (context, _) {
        final gasMixes = decodeDiveGasMixes(dive);

        // Bailout trigger = the LATEST sample within 5 m of max depth.
        // This captures end-of-bottom-time on both square and multi-level
        // profiles: the diver can't pass through the "within 5 m of max"
        // band on ascent without actually having been there, so the band
        // always lies inside bottom time. A wider band (e.g. ≥ 50 % of
        // max) gets fooled by a deep ascent — the loop locks onto the
        // last sample mid-ascent, well above bottom, and the planner
        // then under-counts bottom-mix gas by 5×. The bailout planner
        // walks the OC ascent from this point; tissue state at the
        // trigger comes from the replay engine (triggerSampleIdx capture).
        //
        // With the overhead switch on (CCR dives only) the bailout point is
        // the turn of the dive instead, and the ascent follows the route
        // back out (#417). A dive too short for a turn falls back to the
        // open-water check.
        final overheadOn = overhead ?? false;
        final turn = this.turn;
        final triggerIdx =
            turn?.sampleIndex ?? bailoutTriggerIndex(samples.depthMeters);
        double maxDepth = 0;
        for (final d in samples.depthMeters) {
          if (d > maxDepth) maxDepth = d;
        }
        final triggerDepth = samples.depthMeters[triggerIdx].toDouble();
        final bottomTimeBeforeTrigger = Duration(
          milliseconds: triggerIdx * samples.sampleIntervalMs,
        );

        // Recorded diluent = the gas actually breathed on the CCR loop at
        // the trigger sample (deepest moment of the dive). Petrels log all
        // configured gases; a diver may have several diluents enabled from
        // past tech dives even though only one was active here. Picking the
        // first-flagged isDiluent gas — the previous approach — could grab
        // 21/35 from a stale configuration even when this dive ran on 21/0
        // air. The active-gas index at trigger always identifies the
        // diluent that was on the loop at depth.
        DiveGasMix? recordedDiluent;
        if (triggerIdx < samples.gasMixIndex.length) {
          final activeIdx = samples.gasMixIndex[triggerIdx];
          if (activeIdx >= 0 && activeIdx < gasMixes.length) {
            final active = gasMixes[activeIdx];
            if (active.isDiluent) recordedDiluent = active;
          }
        }
        // Fallback: if the active gas isn't flagged as diluent (mis-flagged
        // import, or an OC dive in CC-mode logging), fall back to the
        // first-flagged diluent in the list.
        if (recordedDiluent == null) {
          for (final m in gasMixes) {
            if (m.isDiluent) {
              recordedDiluent = m;
              break;
            }
          }
        }

        final replay =
            replayDeco(samples, gasMixes, triggerSampleIdx: triggerIdx);
        // Trigger-sample tissue state if the engine captured it; fall back
        // to peak-depth state for safety.
        final tissueN2Bar = replay.triggerN2Bar.isNotEmpty
            ? replay.triggerN2Bar
            : replay.peakDepthN2Bar;
        final tissueHeBar = replay.triggerHeBar.isNotEmpty
            ? replay.triggerHeBar
            : replay.peakDepthHeBar;

        // Tank catalogue — always-present aluminium stages plus the
        // user-toggleable European steel tanks.
        final tankCatalogue = [
          ...aluminiumTanks(
              maxFillBar: settingsNotifier.aluminiumMaxFillBar),
          if (settingsNotifier.tank68L300Available) kTank68L300,
          if (settingsNotifier.tank12L300Available) kTank12L300,
        ];

        // Build Scenario A inputs from the same resolved carry rows the
        // Equipment tab shows (linked mixes plus manual rows), with the live
        // unsaved links. Empty list → planBailout treats it as Scenario B
        // (standard gases).
        final carry = resolveDiveCarry(
          diveMode: dive.diveMode,
          gasMixes: gasMixes,
          cylinderByMix: annotationsNotifier.cylinderByMix,
          data: carryRows,
          tanks: decodeDiveTanks(dive),
          mappedCylinders: mappedCylinders,
        );
        final reserveBar = settingsNotifier.bailoutReserveBar;
        final userBailoutTanks = <DiveGasMix>[];
        final userTankVolumesL = <DiveGasMix, double>{};
        // Which of its two mixes is in the cylinder isn't known, so neither
        // counts as bailout gas (#434).
        final conflicts = [
          for (final row in carry.rows)
            if (row.mixConflict) row.cylinderLabel,
        ];
        for (final row in carry.rows) {
          if (row.mixConflict) continue;
          final mix = parseCarryGasMix(row.gasMix);
          final cylinder = carry.cylinderById[row.cylinderId];
          final fillBar = row.fillBar;
          if (mix == null || cylinder == null || fillBar == null) continue;
          userBailoutTanks.add(mix);
          userTankVolumesL[mix] = (userTankVolumesL[mix] ?? 0.0) +
              usableGasLitres(
                waterCapacityL: cylinder.volumeLiters,
                fillBar: fillBar,
                reserveBar: reserveBar,
              );
        }

        // The way back out, with the stage switch depths kept so smoothing
        // can't erase a stage drop. Null without a turn: open-water ascent.
        final decoPpo2Max = settingsNotifier.plannerDecoPpo2Max;
        final bottomPpo2Max = settingsNotifier.bailoutBottomPpo2Max;
        final route = turn == null
            ? null
            : routeFromSamples(
                samples.depthMeters,
                samples.setpointBar,
                samples.sampleIntervalMs,
                turn.sampleIndex,
                keepDepths: stageSwitchDepths(
                  userBailoutTanks: userBailoutTanks,
                  maxDepthMeters: maxDepth,
                  decoPpo2Max: decoPpo2Max,
                  bottomPpo2Max: bottomPpo2Max,
                ),
              );

        // One planner call, with the gases the caller allows. The team tab
        // plans each diver again on that diver's own gases.
        BailoutResult plan({
          List<DiveGasMix>? onlyGases,
          Map<DiveGasMix, double>? tankVolumesL,
        }) =>
            planBailout(
              // Bottom-mix selection + staging tier use TRUE max depth so the
              // mix is breathable at the deepest moment the diver actually
              // visited. The OC ascent itself starts from the (potentially
              // shallower) trigger depth — see triggerDepthMeters below.
              maxDepthMeters: maxDepth,
              triggerDepthMeters: triggerDepth,
              recordedDiluent: recordedDiluent,
              tissueN2Bar: tissueN2Bar,
              tissueHeBar: tissueHeBar,
              userBailoutTanks: onlyGases ?? userBailoutTanks,
              userTankVolumesL: tankVolumesL ?? userTankVolumesL,
              bailoutCapableDiluent: settingsNotifier.bailoutCapableDiluent,
              gfLow: dive.gfLow ?? 30,
              gfHigh: dive.gfHigh ?? 85,
              sacBottom: settingsNotifier.bailoutSacBottom,
              sacDeco: settingsNotifier.bailoutSacDeco,
              ascentRateFast: settingsNotifier.bailoutAscentRateFast,
              ascentRateSlow: settingsNotifier.bailoutAscentRateSlow,
              availableTanks: tankCatalogue,
              decoPpo2Max: decoPpo2Max,
              bottomPpo2Max: bottomPpo2Max,
              reserveBar: reserveBar,
              route: route,
            );
        final result = plan();

        // Team bailout = self + buddies. The Team tab is hidden when
        // teamSize == 1 (no buddies on the dive).
        final teamSize = 1 + annotationsNotifier.buddies.length;
        final teamCarry = distributeForTeam(
          solo: result,
          teamSize: teamSize,
          availableTanks: tankCatalogue,
          reserveBar: reserveBar,
          planOwnAscent: (gases) =>
              plan(onlyGases: gases, tankVolumesL: const {}),
        );

        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: BailoutSection(
            result: result,
            triggerDepthMeters: triggerDepth,
            sacBottom: settingsNotifier.bailoutSacBottom,
            sacDeco: settingsNotifier.bailoutSacDeco,
            bailoutCapableDiluent: settingsNotifier.bailoutCapableDiluent,
            bottomTimeBeforeTrigger: bottomTimeBeforeTrigger,
            teamCarry: teamCarry,
            decoPpo2Max: decoPpo2Max,
            overhead: overhead,
            onOverheadChanged: annotationsNotifier.setOverhead,
            mixConflictCylinders: conflicts,
            overheadNoTurn: overheadOn && turn == null,
            overheadTurnIsEstimate: turn?.isEstimate ?? false,
          ),
        );
      },
    );
  }
}
