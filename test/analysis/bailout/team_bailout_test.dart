import 'package:ccrlogger/analysis/bailout/ascent_simulator.dart'
    show AscentStop;
import 'package:ccrlogger/analysis/bailout/bailout_planner.dart'
    show planBailout;
import 'package:ccrlogger/analysis/bailout/bailout_result.dart';
import 'package:ccrlogger/analysis/bailout/icd.dart'
    show IcdSeverity, detectIcdRisks;
import 'package:ccrlogger/analysis/bailout/tank_recommender.dart'
    show kAl40, kAl80, kTank12L300;
import 'package:ccrlogger/analysis/bailout/team_bailout.dart';
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;
import 'package:flutter_test/flutter_test.dart';

const _tx968 =
    DiveGasMix(oxygenPercent: 9, heliumPercent: 68, isDiluent: true);
const _tx2135 =
    DiveGasMix(oxygenPercent: 21, heliumPercent: 35, isDiluent: false);
const _ean50 =
    DiveGasMix(oxygenPercent: 50, heliumPercent: 0, isDiluent: false);
const _o2 =
    DiveGasMix(oxygenPercent: 100, heliumPercent: 0, isDiluent: false);

const _tanks = [kAl40, kAl80, kTank12L300];

BailoutResult _result(Map<DiveGasMix, double> volumes, {double? unsolved}) =>
    BailoutResult(
      scenario: BailoutScenario.standardGases,
      totalTime: Duration.zero,
      stops: const [],
      perGas: {
        for (final e in volumes.entries) e.key: GasUsage(requiredL: e.value),
      },
      verdict: BailoutVerdict.sufficient,
      verdictDetails: const [],
      unsolvedStopDepthMeters: unsolved,
    );

/// Plans an ascent for a gas subset like the solo planner would, with a
/// canned answer: without O2 the shallow stops run on EAN 50, so it needs
/// more of it and slightly more bottom gas.
TeamAscentPlanner _planner({
  double bottomWithO2 = 1800,
  double bottomNoO2 = 1850,
  double eanWithO2 = 770,
  double eanNoO2 = 1100,
  double o2 = 600,
  List<List<DiveGasMix>>? calls,
  double? unsolvedWithoutO2,
}) =>
    (gases) {
      calls?.add(gases);
      final hasO2 = gases.contains(_o2);
      return _result({
        _tx968: hasO2 ? bottomWithO2 : bottomNoO2,
        if (gases.contains(_ean50)) _ean50: hasO2 ? eanWithO2 : eanNoO2,
        if (hasO2) _o2: o2,
      }, unsolved: hasO2 ? null : unsolvedWithoutO2);
    };

void main() {
  test('teamSize 1 → empty (solo plan IS the carry)', () {
    final out = distributeForTeam(
      solo: _result({_tx968: 1800, _ean50: 770, _o2: 600}),
      teamSize: 1,
      availableTanks: _tanks,
      planOwnAscent: _planner(),
    );
    expect(out, isEmpty);
  });

  test('team of 2 with 3-stage solo: both carry bottom + EAN 50, '
      'one additionally carries O₂', () {
    final out = distributeForTeam(
      solo: _result({_tx968: 1800, _ean50: 770, _o2: 600}),
      teamSize: 2,
      availableTanks: _tanks,
      planOwnAscent: _planner(),
    );
    expect(out.length, 2);

    // Every diver carries bottom AND EAN 50 (must-have shallow deco).
    expect(out.every((d) => d.stages.any((s) => s.gas == _tx968)), isTrue);
    expect(out.every((d) => d.stages.any((s) => s.gas == _ean50)), isTrue);

    // O₂ is carried by exactly one diver — only one stage in the team.
    final o2Carriers =
        out.where((d) => d.stages.any((s) => s.gas == _o2)).length;
    expect(o2Carriers, 1);

    final stageCounts = out.map((d) => d.stages.length).toList()..sort();
    expect(stageCounts, [2, 3]);
  });

  test('team of 3, worked example: bottom sized per diver and not divided, '
      'EAN 50 sized by the diver without O₂ and shared, O₂ by its carrier',
      () {
    final solo = _result({_tx968: 1800, _ean50: 770, _o2: 600});
    final out = distributeForTeam(
      solo: solo,
      teamSize: 3,
      availableTanks: _tanks,
      planOwnAscent: _planner(),
    );
    expect(out.length, 3);

    double vol(TeamCarry d, DiveGasMix g) =>
        d.stages.firstWhere((s) => s.gas == g).perStageVolumeL;

    // Diver 1 carries the O₂, so their own ascent is the solo one.
    expect(out[0].stages.any((s) => s.gas == _o2), isTrue);
    expect(vol(out[0], _tx968), closeTo(1800, 1e-9));
    // Divers 2 and 3 have no O₂: their own ascent needs 1850 L of bottom
    // gas, each a full stage.
    expect(vol(out[1], _tx968), closeTo(1850, 1e-9));
    expect(vol(out[2], _tx968), closeTo(1850, 1e-9));

    // EAN 50: the diver without O₂ needs 1100 L (the solo plan says 770),
    // and the three carriers share it: 1100 / 3 each.
    for (final d in out) {
      expect(vol(d, _ean50), closeTo(1100 / 3, 1e-9));
    }
    // O₂: one carrier, own volume.
    expect(vol(out[0], _o2), closeTo(600, 1e-9));
  });

  test('deco gas is divided over its carriers, the bottom stage is not',
      () {
    final out = distributeForTeam(
      solo: _result({_tx968: 1800, _ean50: 770, _o2: 600}),
      teamSize: 2,
      availableTanks: _tanks,
      planOwnAscent: _planner(
          bottomWithO2: 1000, bottomNoO2: 1000, eanWithO2: 800, eanNoO2: 800),
    );
    for (final d in out) {
      expect(d.stages.firstWhere((s) => s.gas == _tx968).perStageVolumeL,
          closeTo(1000, 1e-9));
      expect(d.stages.firstWhere((s) => s.gas == _ean50).perStageVolumeL,
          closeTo(400, 1e-9));
    }
  });

  test('the tank is picked for the per-stage volume', () {
    final out = distributeForTeam(
      solo: _result({_tx968: 1800, _ean50: 770, _o2: 600}),
      teamSize: 2,
      availableTanks: _tanks,
      planOwnAscent: _planner(
          bottomWithO2: 1000, bottomNoO2: 1000, eanWithO2: 800, eanNoO2: 800),
    );
    final ean = out.first.stages.firstWhere((s) => s.gas == _ean50);
    expect(ean.tank, isNotNull);
    expect(ean.tank!.tank.waterCapacityL * ean.tank!.minFillPressureBar,
        greaterThanOrEqualTo(400));
  });

  test('reserve 30: every tank keeps it, the minimum fill adds 30 bar', () {
    List<TeamCarry> run(int reserve) => distributeForTeam(
          solo: _result({_tx968: 1800, _ean50: 770, _o2: 600}),
          teamSize: 2,
          availableTanks: _tanks,
          planOwnAscent: _planner(
              bottomWithO2: 1000,
              bottomNoO2: 1000,
              eanWithO2: 800,
              eanNoO2: 800),
          reserveBar: reserve,
        );
    final none = run(0), kept = run(30);
    for (var i = 0; i < 2; i++) {
      for (final s in kept[i].stages) {
        final before = none[i].stages.firstWhere((x) => x.gas == s.gas);
        // The litres to breathe do not change, the fill does.
        expect(s.perStageVolumeL, closeTo(before.perStageVolumeL, 1e-9));
        expect(s.tank!.minFillPressureBar,
            lessThanOrEqualTo(s.tank!.tank.ratedPressureBar));
        if (s.tank!.tank == before.tank!.tank) {
          expect(s.tank!.minFillPressureBar,
              before.tank!.minFillPressureBar + 30);
        }
      }
    }
  });

  test('plans each diver with only their own gases, once per gas set', () {
    final calls = <List<DiveGasMix>>[];
    distributeForTeam(
      solo: _result({_tx968: 1800, _ean50: 770, _o2: 600}),
      teamSize: 3,
      availableTanks: _tanks,
      planOwnAscent: _planner(calls: calls),
    );
    expect(calls.length, 2);
    expect(calls.where((g) => g.contains(_o2)).length, 1);
    expect(calls.every((g) => g.contains(_tx968) && g.contains(_ean50)),
        isTrue);
  });

  test('an own ascent that does not clear is surfaced on that diver', () {
    final out = distributeForTeam(
      solo: _result({_tx968: 1800, _ean50: 770, _o2: 600}),
      teamSize: 2,
      availableTanks: _tanks,
      planOwnAscent: _planner(unsolvedWithoutO2: 6),
    );
    expect(out[0].unsolvedStopDepthMeters, isNull);
    expect(out[1].unsolvedStopDepthMeters, 6);
  });

  test('team of 3 with 5-stage solo (deep dive): every diver carries '
      'bottom + EAN 50; intermediates split symmetrically', () {
    final out = distributeForTeam(
      solo: _result({
        _tx968: 4000,
        _tx2135: 600,
        _ean50: 800,
        _o2: 600,
      }),
      teamSize: 3,
      availableTanks: _tanks,
      planOwnAscent: (gases) => _result({
        for (final g in gases) g: g == _tx968 ? 4000 : 600,
      }),
    );
    expect(out.length, 3);

    // Every diver has the must-haves.
    expect(out.every((d) => d.stages.any((s) => s.gas == _tx968)), isTrue);
    expect(out.every((d) => d.stages.any((s) => s.gas == _ean50)), isTrue);

    // Remaining gases (TX 21/35 + O₂) distributed across the 3 divers
    // so each carries 3 stages total.
    final stageCounts = out.map((d) => d.stages.length).toList()..sort();
    expect(stageCounts, [2, 3, 3]);
  });

  test('empty solo plan returns empty', () {
    final out = distributeForTeam(
      solo: _result(const {}),
      teamSize: 3,
      availableTanks: _tanks,
      planOwnAscent: _planner(),
    );
    expect(out, isEmpty);
  });

  // #427: a diver's own gases can force an ICD switch the solo plan lacks.
  test("a diver's own ascent reports its severe ICD switch", () {
    const bottom =
        DiveGasMix(oxygenPercent: 24, heliumPercent: 30, isDiluent: true);
    const mid =
        DiveGasMix(oxygenPercent: 28, heliumPercent: 15, isDiluent: false);
    const deco =
        DiveGasMix(oxygenPercent: 32, heliumPercent: 0, isDiluent: false);
    AscentStop stop(double from, DiveGasMix gas) => AscentStop(
          depthStartMeters: from,
          depthEndMeters: from - 3,
          duration: const Duration(minutes: 1),
          gas: gas,
          volumeLitresConsumed: 10,
        );
    BailoutResult plan(List<AscentStop> stops) => BailoutResult(
          scenario: BailoutScenario.standardGases,
          totalTime: Duration.zero,
          stops: stops,
          perGas: {
            for (final g in {for (final s in stops) s.gas})
              g: const GasUsage(requiredL: 500),
          },
          verdict: BailoutVerdict.sufficient,
          verdictDetails: const [],
        );
    final out = distributeForTeam(
      solo: plan([stop(45, bottom), stop(30, mid), stop(21, deco)]),
      teamSize: 2,
      availableTanks: _tanks,
      // The diver without the intermediate goes straight to the deco gas.
      planOwnAscent: (gases) => gases.contains(mid)
          ? plan([stop(45, bottom), stop(30, mid), stop(21, deco)])
          : plan([stop(45, bottom), stop(30, deco)]),
    );
    // Diver 1 carries the intermediate; diver 2 does not.
    expect(out[0].icdRisks.where((x) => x.severity == IcdSeverity.severe),
        isEmpty);
    expect(out[1].icdRisks.map((x) => x.severity), [IcdSeverity.severe]);
  });

  test('the real planner: leaving out a gas makes one severe switch (#427)',
      () {
    const tx2430 =
        DiveGasMix(oxygenPercent: 24, heliumPercent: 30, isDiluent: false);
    const tx2815 =
        DiveGasMix(oxygenPercent: 28, heliumPercent: 15, isDiluent: false);
    const ean32 =
        DiveGasMix(oxygenPercent: 32, heliumPercent: 0, isDiluent: false);
    const tanks = [kAl40, kAl80, kTank12L300];
    BailoutResult plan(List<DiveGasMix> gases) => planBailout(
          diveId: 't',
          maxDepthMeters: 50,
          triggerDepthMeters: 45,
          recordedDiluent: null,
          tissueN2Bar: List.filled(16, 0.75),
          tissueHeBar: List.filled(16, 0.0),
          userBailoutTanks: gases,
          userTankVolumesL: const {},
          bailoutCapableDiluent: false,
          gfLow: 30,
          gfHigh: 85,
          sacBottom: 30,
          sacDeco: 20,
          ascentRateFast: 18,
          ascentRateSlow: 9,
          availableTanks: tanks,
        );
    final solo = plan(const [tx2430, tx2815, ean32]);
    expect(detectIcdRisks(solo.stops).map((x) => x.severity),
        everyElement(IcdSeverity.marginal));
    final team = distributeForTeam(
      solo: solo,
      teamSize: 2,
      availableTanks: tanks,
      planOwnAscent: plan,
    );
    expect(team[1].icdRisks.map((x) => x.severity),
        contains(IcdSeverity.severe));
  });
}
