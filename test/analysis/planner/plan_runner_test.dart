import 'package:ccrlogger/analysis/bailout/tank_recommender.dart'
    show kAl40, kAl80;
import 'package:ccrlogger/analysis/planner/plan_result.dart';
import 'package:ccrlogger/analysis/planner/plan_runner.dart';
import 'package:ccrlogger/analysis/bailout/ascent_simulator.dart'
    show AscentStop;
import 'package:ccrlogger/analysis/deco/gas_pressures.dart'
    show surfaceEquilibriumN2Bar, waterVapourPressureBar;
import 'package:ccrlogger/analysis/deco/schreiner.dart' show loadCompartment;
import 'package:ccrlogger/analysis/deco/tissue_model.dart' show zhl16cTissues;
import 'package:ccrlogger/data/models/dive_plan.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('40 m / 20 min CC dive on 21/35 produces a non-empty deco schedule '
      'and a non-trivial bailout plan', () {
    final result = runPlan(
      gases: const [
        DivePlanGas(oxygenPercent: 21, heliumPercent: 35, isDiluent: true),
        DivePlanGas(oxygenPercent: 50, heliumPercent: 0, isDiluent: false),
      ],
      segments: const [
        DivePlanSegment(
            depthMeters: 40,
            durationMinutes: 20,
            gasMixIndex: 0,
            setpoint: 1.3),
      ],
      bailout: const [
        DivePlanBailoutBottle(
            gasMixIndex: 0, waterCapacityL: 5.7, fillPressureBar: 200),
        DivePlanBailoutBottle(
            gasMixIndex: 1, waterCapacityL: 5.7, fillPressureBar: 232),
      ],
      mode: DivePlanMode.cc,
      gfLow: 30,
      gfHigh: 85,
      useVpmb: false,
      vpmbConservatism: 2,
      ascentRateMpm: 9,
      descentRateMpm: 18,
      bottomSetpoint: 1.3,
      transitSetpoint: 0.7,
      decoSetpoint: 1.4,
      lastStopDepthMeters: 6,
      availableTanks: const [kAl40, kAl80],
    )!;
    expect(result.diveAscent, isNotEmpty);
    expect(result.bailout.perGas, isNotEmpty);
    expect(result.cnsPercent, greaterThan(0));
    expect(result.totalRuntime.inMinutes, greaterThanOrEqualTo(20));
  });

  test('NDL dive (no deco required) ascends to the surface without stops '
      'and still computes a bailout plan (#291)', () {
    final result = runPlan(
      gases: const [
        DivePlanGas(oxygenPercent: 21, heliumPercent: 0, isDiluent: true),
      ],
      segments: const [
        DivePlanSegment(
            depthMeters: 15,
            durationMinutes: 10,
            gasMixIndex: 0,
            setpoint: 1.0),
      ],
      bailout: const [
        DivePlanBailoutBottle(
            gasMixIndex: 0, waterCapacityL: 5.7, fillPressureBar: 200),
      ],
      mode: DivePlanMode.cc,
      gfLow: 30, gfHigh: 85, useVpmb: false, vpmbConservatism: 2,
      ascentRateMpm: 9, descentRateMpm: 18,
      bottomSetpoint: 1.0, transitSetpoint: 0.7, decoSetpoint: 1.4,
      lastStopDepthMeters: 6, availableTanks: const [kAl40, kAl80],
    )!;
    expect(result.decoRequired, isFalse);
    expect(result.diveAscent, isNotEmpty);
    expect(result.diveAscent.first.depthStartMeters, 15);
    expect(result.diveAscent.last.depthEndMeters, 0);
    expect(result.diveAscent.where((s) => s.isStop), isEmpty);
    // Descent 50 s + 10 min + 15 m at 9 m/min (100 s).
    expect(result.totalRuntime.inSeconds, 50 + 600 + 100);
    expect(result.bailout.perGas, isNotEmpty);
  });

  test('CCR plan stamps the deco setpoint on every diveAscent leg', () {
    final result = runPlan(
      gases: const [
        DivePlanGas(oxygenPercent: 21, heliumPercent: 35, isDiluent: true),
        DivePlanGas(oxygenPercent: 50, heliumPercent: 0, isDiluent: false),
      ],
      segments: const [
        DivePlanSegment(
            depthMeters: 40,
            durationMinutes: 25,
            gasMixIndex: 0,
            setpoint: 1.3),
      ],
      bailout: const [],
      mode: DivePlanMode.cc,
      gfLow: 30,
      gfHigh: 85,
      useVpmb: false,
      vpmbConservatism: 2,
      ascentRateMpm: 9,
      descentRateMpm: 18,
      bottomSetpoint: 1.3,
      transitSetpoint: 0.7,
      decoSetpoint: 1.5,
      lastStopDepthMeters: 6,
      availableTanks: const [kAl40, kAl80],
    )!;
    expect(result.diveAscent, isNotEmpty);
    expect(result.diveAscent.every((s) => s.setpointBar == 1.5), isTrue,
        reason: 'CCR deco legs must carry decoSetpoint=1.5');
    // Last stop at 6 m → no stop should be emitted at 3 m.
    final stopDepths = result.diveAscent
        .where((s) => s.isStop)
        .map((s) => s.depthStartMeters)
        .toSet();
    expect(stopDepths.contains(3.0), isFalse,
        reason: 'lastStopDepthMeters=6 must skip the 3 m stop');
  });

  test('borderline dive with lastStop=6 never emits a 3 m stop', () {
    // A 30 m / 20 min CCR Air dive at GF 50/95 sits on the borderline
    // between NDL and a few minutes of deco. With lastStop=6 the
    // shallowest emitted stop must be 6 m — even if Phase 1 would have
    // picked 3 m.
    final result = runPlan(
      gases: const [
        DivePlanGas(oxygenPercent: 21, heliumPercent: 0, isDiluent: true),
      ],
      segments: const [
        DivePlanSegment(
            depthMeters: 30,
            durationMinutes: 20,
            gasMixIndex: 0,
            setpoint: 1.3),
      ],
      bailout: const [],
      mode: DivePlanMode.cc,
      gfLow: 50,
      gfHigh: 95,
      useVpmb: false,
      vpmbConservatism: 2,
      ascentRateMpm: 9,
      descentRateMpm: 18,
      bottomSetpoint: 1.3,
      transitSetpoint: 0.7,
      decoSetpoint: 1.5,
      lastStopDepthMeters: 6,
      availableTanks: const [kAl40, kAl80],
    )!;
    final stopDepths = result.diveAscent
        .where((s) => s.isStop)
        .map((s) => s.depthStartMeters)
        .toSet();
    expect(stopDepths.contains(3.0), isFalse,
        reason: 'lastStop=6 must prevent any 3 m stop');
  });

  test('CCR descent uses ascent setpoint, not bottom setpoint', () {
    // Petrel / MultiDeco convention: the high "bottom" SP only applies
    // once the diver reaches the working depth. Descent (and inter-
    // segment transits) use the low transit / ascent SP.
    final result = runPlan(
      gases: const [
        DivePlanGas(oxygenPercent: 21, heliumPercent: 0, isDiluent: true),
      ],
      segments: const [
        DivePlanSegment(
            depthMeters: 30,
            durationMinutes: 20,
            gasMixIndex: 0,
            setpoint: 1.3),
      ],
      bailout: const [],
      mode: DivePlanMode.cc,
      gfLow: 50,
      gfHigh: 95,
      useVpmb: false,
      vpmbConservatism: 2,
      ascentRateMpm: 9,
      descentRateMpm: 18,
      bottomSetpoint: 1.3,
      transitSetpoint: 0.7,
      decoSetpoint: 1.5,
      lastStopDepthMeters: 6,
      availableTanks: const [kAl40, kAl80],
    )!;
    // First profile leg is the descent — must carry transitSetpoint.
    expect(result.profile.first.depthStartMeters, 0);
    expect(result.profile.first.setpointBar, 0.7,
        reason: 'descent must use transitSetpoint');
    // Second profile leg is the level segment — must carry bottomSetpoint
    // (which the segment supplied as its own setpoint, 1.3).
    expect(result.profile[1].setpointBar, 1.3,
        reason: 'level segment uses its declared setpoint');
  });

  test('CCR deco hold is short — earlier regression bug saw 53 min at 6 m '
      'because Phase 2 _advanceOneStep calls forgot to pass setpointBar', () {
    // 30 m / 30 min Air-CC at SP 1.3 bottom / SP 1.5 deco, GF 50/95.
    // With the OC fallback bug, the 6 m stop ran ~53 min. With CCR
    // math (loop is ≈ pure O₂ at 6 m on SP 1.5), the hold should be
    // under 15 min.
    final result = runPlan(
      gases: const [
        DivePlanGas(oxygenPercent: 21, heliumPercent: 0, isDiluent: true),
      ],
      segments: const [
        DivePlanSegment(
            depthMeters: 30,
            durationMinutes: 30,
            gasMixIndex: 0,
            setpoint: 1.3),
      ],
      bailout: const [],
      mode: DivePlanMode.cc,
      gfLow: 50,
      gfHigh: 95,
      useVpmb: false,
      vpmbConservatism: 2,
      ascentRateMpm: 9,
      descentRateMpm: 18,
      bottomSetpoint: 1.3,
      transitSetpoint: 0.7,
      decoSetpoint: 1.5,
      lastStopDepthMeters: 6,
      availableTanks: const [kAl40, kAl80],
    )!;
    final holdAt6 = result.diveAscent
        .where((s) => s.isStop && s.depthStartMeters == 6.0)
        .map((s) => s.duration.inMinutes)
        .fold<int>(0, (a, b) => a + b);
    expect(holdAt6, lessThan(15),
        reason: '6 m hold on CCR loop must not stretch to 50 min');
  });

  test('borderline single-stop dive uses gfHigh at the hold (MultiDeco '
      'convention)', () {
    // 30 m / 30 min CCR Air at GF 50/95 with lastStop=6 m: Phase 1 lands
    // a single 6 m stop. Standard Erik-Baker would apply gfLow here and
    // hold ~10 min; MultiDeco/Petrel apply gfHigh and emit ~40 s. We
    // match the latter so the planner doesn't disagree with the
    // user's MultiDeco numbers on this very common case.
    final result = runPlan(
      gases: const [
        DivePlanGas(oxygenPercent: 21, heliumPercent: 0, isDiluent: true),
      ],
      segments: const [
        DivePlanSegment(
            depthMeters: 30,
            durationMinutes: 30,
            gasMixIndex: 0,
            setpoint: 1.3),
      ],
      bailout: const [],
      mode: DivePlanMode.cc,
      gfLow: 50,
      gfHigh: 95,
      useVpmb: false,
      vpmbConservatism: 2,
      ascentRateMpm: 9,
      descentRateMpm: 18,
      bottomSetpoint: 1.3,
      transitSetpoint: 0.7,
      decoSetpoint: 1.3,
      lastStopDepthMeters: 6,
      availableTanks: const [kAl40, kAl80],
    )!;
    final holdAt6Sec = result.diveAscent
        .where((s) => s.isStop && s.depthStartMeters == 6.0)
        .map((s) => s.duration.inSeconds)
        .fold<int>(0, (a, b) => a + b);
    expect(holdAt6Sec, lessThanOrEqualTo(120),
        reason: '6 m hold must be ≤ 2 min on a borderline NDL dive '
            '(MultiDeco gives 40 s for an equivalent plan)');
  });

  test('totalRuntime + CNS + OTU include the deco phase, not just bottom',
      () {
    // Regression for the "TTS 61 min but surface at 84 min" UI bug:
    // PlanResult.totalRuntime was just sim.totalRuntime (descent +
    // bottom). CNS / OTU were also bottom-only. After the fix, all
    // three accumulate the diveAscent phase too.
    final r = runPlan(
      gases: const [
        DivePlanGas(oxygenPercent: 21, heliumPercent: 0, isDiluent: true),
      ],
      segments: const [
        DivePlanSegment(
            depthMeters: 30,
            durationMinutes: 60,
            gasMixIndex: 0,
            setpoint: 1.3),
      ],
      bailout: const [],
      mode: DivePlanMode.cc,
      gfLow: 50, gfHigh: 95, useVpmb: false, vpmbConservatism: 2,
      ascentRateMpm: 9, descentRateMpm: 18,
      bottomSetpoint: 1.3, transitSetpoint: 0.7, decoSetpoint: 1.3,
      lastStopDepthMeters: 6,
      availableTanks: const [kAl40, kAl80],
    )!;
    // The dive itself is 60 min bottom + ~1.7 min descent. With a few
    // minutes of deco, TTS should exceed 65 min — not show 61 min as
    // it did before the runtime sum was fixed.
    expect(r.totalRuntime.inMinutes, greaterThan(65));
    // Sanity check: deco contributes meaningful CNS — should be well
    // above the bottom-only value of ~32 %.
    expect(r.cnsPercent, greaterThan(35));
  });

  test('CCR deco does NOT auto-switch to a richer non-active gas', () {
    // Diver dives EAN32 (active diluent) with EAN50 sitting in the gas
    // list but not selected on any segment. The deco ascent should
    // stay on EAN32 throughout — not auto-pick EAN50 at the 21 m
    // standard switch depth like MultiDeco would. The diver opts in
    // to a switch by adding a 0-time segment.
    final result = runPlan(
      gases: const [
        DivePlanGas(oxygenPercent: 32, heliumPercent: 0, isDiluent: true),
        DivePlanGas(oxygenPercent: 50, heliumPercent: 0, isDiluent: false),
      ],
      segments: const [
        DivePlanSegment(
            depthMeters: 30,
            durationMinutes: 60,
            gasMixIndex: 0,
            setpoint: 1.3),
      ],
      bailout: const [],
      mode: DivePlanMode.cc,
      gfLow: 50,
      gfHigh: 95,
      useVpmb: false,
      vpmbConservatism: 2,
      ascentRateMpm: 9,
      descentRateMpm: 18,
      bottomSetpoint: 1.3,
      transitSetpoint: 0.7,
      decoSetpoint: 1.3,
      lastStopDepthMeters: 6,
      availableTanks: const [kAl40, kAl80],
    )!;
    final usedOxygens = result.diveAscent.map((s) => s.gas.oxygenPercent).toSet();
    expect(usedOxygens, equals({32}),
        reason: 'CCR deco must stay on the active diluent, not auto-switch');
  });

  test('CCR deco follows an explicit 0-time switch segment to a new gas', () {
    // Same setup as above but with an explicit 0-time switch at 21 m
    // to EAN 50. The ascent stays on EAN 32 down there and switches at
    // 21 m, with a hold, not at the 30 m end of the bottom (#299).
    final result = runPlan(
      gases: const [
        DivePlanGas(oxygenPercent: 32, heliumPercent: 0, isDiluent: true),
        DivePlanGas(oxygenPercent: 50, heliumPercent: 0, isDiluent: false),
      ],
      segments: const [
        DivePlanSegment(
            depthMeters: 30,
            durationMinutes: 60,
            gasMixIndex: 0,
            setpoint: 1.3),
        DivePlanSegment(
            depthMeters: 21,
            durationMinutes: 0,
            gasMixIndex: 1,
            setpoint: 1.3),
      ],
      bailout: const [],
      mode: DivePlanMode.cc,
      gfLow: 50,
      gfHigh: 95,
      useVpmb: false,
      vpmbConservatism: 2,
      ascentRateMpm: 9,
      descentRateMpm: 18,
      bottomSetpoint: 1.3,
      transitSetpoint: 0.7,
      decoSetpoint: 1.3,
      lastStopDepthMeters: 6,
      availableTanks: const [kAl40, kAl80],
    )!;
    final usedOxygens = result.diveAscent.map((s) => s.gas.oxygenPercent).toSet();
    expect(usedOxygens, equals({32, 50}),
        reason: 'explicit 0-time switch should park deco on EAN 50');
    expect(
        result.diveAscent
            .where((s) => s.depthStartMeters > 21)
            .map((s) => s.gas.oxygenPercent),
        everyElement(32));
    final first50 =
        result.diveAscent.firstWhere((s) => s.gas.oxygenPercent == 50);
    expect(first50.isStop, isTrue);
    expect(first50.depthStartMeters, 21);
  });

  test('OC ascent from a level above a switch depth opens with its hold '
      '(#299)', () {
    final result = runPlan(
      gases: const [
        DivePlanGas(oxygenPercent: 21, heliumPercent: 0, isDiluent: false),
        DivePlanGas(oxygenPercent: 50, heliumPercent: 0, isDiluent: false),
      ],
      segments: const [
        DivePlanSegment(depthMeters: 18, durationMinutes: 40, gasMixIndex: 0),
      ],
      bailout: const [],
      mode: DivePlanMode.oc,
      gfLow: 30,
      gfHigh: 85,
      useVpmb: false,
      vpmbConservatism: 2,
      ascentRateMpm: 9,
      descentRateMpm: 18,
      bottomSetpoint: 1.3,
      transitSetpoint: 0.7,
      decoSetpoint: 1.3,
      lastStopDepthMeters: 3,
      availableTanks: const [kAl40, kAl80],
    )!;
    final first = result.diveAscent.first;
    expect(first.isStop, isTrue);
    expect(first.depthStartMeters, 18);
    expect(first.gas.oxygenPercent, 50);
    expect(first.duration, const Duration(minutes: 1));
  });

  test('OC plan leaves setpointBar null on diveAscent legs', () {
    final result = runPlan(
      gases: const [
        DivePlanGas(oxygenPercent: 21, heliumPercent: 35, isDiluent: false),
      ],
      segments: const [
        DivePlanSegment(
            depthMeters: 40, durationMinutes: 25, gasMixIndex: 0),
      ],
      bailout: const [],
      mode: DivePlanMode.oc,
      gfLow: 30,
      gfHigh: 85,
      useVpmb: false,
      vpmbConservatism: 2,
      ascentRateMpm: 9,
      descentRateMpm: 18,
      bottomSetpoint: 1.3,
      transitSetpoint: 0.7,
      decoSetpoint: 1.5,
      lastStopDepthMeters: 3,
      availableTanks: const [kAl40, kAl80],
    )!;
    expect(result.diveAscent.every((s) => s.setpointBar == null), isTrue);
  });

  // #274: an OC plan on Air alone listed "Air 1605 L · Air 329 L ·
  // Air 84 L", one entry per DiveGasMix instance instead of per mix.
  test('OC plan on Air alone tallies one gasConsumedByMix entry', () {
    final result = runPlan(
      gases: const [
        DivePlanGas(oxygenPercent: 21, heliumPercent: 0, isDiluent: false),
      ],
      segments: const [
        DivePlanSegment(
            depthMeters: 30, durationMinutes: 25, gasMixIndex: 0),
      ],
      bailout: const [],
      mode: DivePlanMode.oc,
      gfLow: 30,
      gfHigh: 85,
      useVpmb: false,
      vpmbConservatism: 2,
      ascentRateMpm: 9,
      descentRateMpm: 18,
      bottomSetpoint: 1.3,
      transitSetpoint: 0.7,
      decoSetpoint: 1.5,
      lastStopDepthMeters: 3,
      availableTanks: const [kAl40, kAl80],
    )!;
    expect(result.gasConsumedByMix, hasLength(1));
    expect(result.gasConsumedByMix.single.gas.oxygenPercent, 21);
    expect(result.gasConsumedByMix.single.litres,
        closeTo(result.gasConsumedLitres, 1e-6));
  });

  test('two bailout bottles of one gas pool their volume', () {
    final result = runPlan(
      gases: const [
        DivePlanGas(oxygenPercent: 21, heliumPercent: 35, isDiluent: true),
        DivePlanGas(oxygenPercent: 50, heliumPercent: 0, isDiluent: false),
      ],
      segments: const [
        DivePlanSegment(
            depthMeters: 40,
            durationMinutes: 20,
            gasMixIndex: 0,
            setpoint: 1.3),
      ],
      bailout: const [
        DivePlanBailoutBottle(
            gasMixIndex: 0, waterCapacityL: 11.1, fillPressureBar: 200),
        DivePlanBailoutBottle(
            gasMixIndex: 0, waterCapacityL: 11.1, fillPressureBar: 200),
        DivePlanBailoutBottle(
            gasMixIndex: 1, waterCapacityL: 5.7, fillPressureBar: 200),
      ],
      mode: DivePlanMode.cc,
      gfLow: 30,
      gfHigh: 85,
      useVpmb: false,
      vpmbConservatism: 2,
      ascentRateMpm: 9,
      descentRateMpm: 18,
      bottomSetpoint: 1.3,
      transitSetpoint: 0.7,
      decoSetpoint: 1.4,
      lastStopDepthMeters: 6,
      availableTanks: const [kAl40, kAl80],
    )!;
    final bottom = result.bailout.perGas.entries
        .where((e) => e.key.oxygenPercent == 21 && e.key.heliumPercent == 35)
        .toList();
    expect(bottom, hasLength(1));
    expect(bottom.single.value.availableL, closeTo(2 * 11.1 * 200, 1e-6));
  });

  test('a bailout reserve takes that pressure off every bottle (#298)', () {
    PlanResult? run(int reserve) => runPlan(
          gases: const [
            DivePlanGas(oxygenPercent: 21, heliumPercent: 35, isDiluent: true),
          ],
          segments: const [
            DivePlanSegment(
                depthMeters: 40,
                durationMinutes: 20,
                gasMixIndex: 0,
                setpoint: 1.3),
          ],
          bailout: const [
            DivePlanBailoutBottle(
                gasMixIndex: 0, waterCapacityL: 11.1, fillPressureBar: 200),
            DivePlanBailoutBottle(
                gasMixIndex: 0, waterCapacityL: 11.1, fillPressureBar: 200),
          ],
          mode: DivePlanMode.cc,
          gfLow: 30,
          gfHigh: 85,
          useVpmb: false,
          vpmbConservatism: 2,
          ascentRateMpm: 9,
          descentRateMpm: 18,
          bottomSetpoint: 1.3,
          transitSetpoint: 0.7,
          decoSetpoint: 1.4,
          lastStopDepthMeters: 6,
          availableTanks: const [kAl40, kAl80],
          bailoutReserveBar: reserve,
        );
    double available(PlanResult? r) => r!.bailout.perGas.values
        .map((u) => u.availableL ?? 0)
        .reduce((a, b) => a + b);
    expect(available(run(0)), closeTo(2 * 11.1 * 200, 1e-6));
    expect(available(run(30)), closeTo(2 * 11.1 * 170, 1e-6));
  });

  test('bailout uses the bailout SAC and ascent rates it is given (#288)',
      () {
    PlanResult run({int? sacBottom, int? sacDeco, int? fast, int? slow}) =>
        runPlan(
          gases: const [
            DivePlanGas(oxygenPercent: 21, heliumPercent: 35, isDiluent: true),
            DivePlanGas(oxygenPercent: 50, heliumPercent: 0, isDiluent: false),
          ],
          segments: const [
            DivePlanSegment(
                depthMeters: 40,
                durationMinutes: 20,
                gasMixIndex: 0,
                setpoint: 1.3),
          ],
          bailout: const [
            DivePlanBailoutBottle(
                gasMixIndex: 0, waterCapacityL: 5.7, fillPressureBar: 200),
            DivePlanBailoutBottle(
                gasMixIndex: 1, waterCapacityL: 5.7, fillPressureBar: 232),
          ],
          mode: DivePlanMode.cc,
          gfLow: 30,
          gfHigh: 85,
          useVpmb: false,
          vpmbConservatism: 2,
          ascentRateMpm: 9,
          ascentRateFastMpm: fast,
          ascentRateSlowMpm: slow,
          descentRateMpm: 18,
          bottomSetpoint: 1.3,
          transitSetpoint: 0.7,
          decoSetpoint: 1.4,
          lastStopDepthMeters: 6,
          availableTanks: const [kAl40, kAl80],
          bailoutSacBottom: sacBottom ?? 30,
          bailoutSacDeco: sacDeco ?? 20,
        )!;
    double total(PlanResult r) =>
        r.bailout.perGas.values.fold(0.0, (a, u) => a + u.requiredL);

    final base = run();
    expect(total(run(sacBottom: 15, sacDeco: 10)),
        closeTo(total(base) / 2, total(base) * 0.01));
    // A faster ascent to the first stop needs less gas.
    expect(total(run(fast: 18, slow: 9)), lessThan(total(base)));
  });

  test('a multilevel plan ascends from its last level, not its deepest '
      '(#290)', () {
    final r = runPlan(
      gases: const [
        DivePlanGas(oxygenPercent: 21, heliumPercent: 0, isDiluent: false),
      ],
      segments: const [
        DivePlanSegment(depthMeters: 30, durationMinutes: 10, gasMixIndex: 0),
        DivePlanSegment(depthMeters: 10, durationMinutes: 20, gasMixIndex: 0),
      ],
      bailout: const [],
      mode: DivePlanMode.oc,
      gfLow: 30,
      gfHigh: 85,
      useVpmb: false,
      vpmbConservatism: 2,
      ascentRateMpm: 9,
      ascentRateFastMpm: 9,
      ascentRateSlowMpm: 9,
      descentRateMpm: 18,
      bottomSetpoint: 1.3,
      transitSetpoint: 0.7,
      decoSetpoint: 1.4,
      lastStopDepthMeters: 3,
      availableTanks: const [kAl80],
    )!;
    expect(r.profile.last.depthEndMeters, 10);
    expect(r.diveAscent.first.depthStartMeters, 10);
    expect(r.diveAscent.last.depthEndMeters, 0);
    // Descent 100 s + 600 s + 30→10 m at 9 m/min (133 s) + 1200 s +
    // 10→0 m at 9 m/min (67 s).
    expect(r.totalRuntime.inSeconds, 100 + 600 + 133 + 1200 + 67);
  });

  group('multilevel plans (#290)', () {
    const air =
        DivePlanGas(oxygenPercent: 21, heliumPercent: 0, isDiluent: false);

    PlanResult ocAir(List<DivePlanSegment> segments,
            {List<DivePlanGas> gases = const [air]}) =>
        runPlan(
          gases: gases,
          segments: segments,
          bailout: const [],
          mode: DivePlanMode.oc,
          gfLow: 30,
          gfHigh: 85,
          useVpmb: false,
          vpmbConservatism: 2,
          ascentRateMpm: 9,
          ascentRateFastMpm: 9,
          ascentRateSlowMpm: 3,
          descentRateMpm: 18,
          bottomSetpoint: 1.3,
          transitSetpoint: 0.7,
          decoSetpoint: 1.4,
          lastStopDepthMeters: 3,
          availableTanks: const [kAl40, kAl80],
        )!;

    void expectContinuous(List<AscentStop> legs, String what) {
      expect(legs.first.depthStartMeters, 0, reason: '$what starts at 0 m');
      for (var i = 1; i < legs.length; i++) {
        expect(legs[i].depthStartMeters, legs[i - 1].depthEndMeters,
            reason: '$what leg $i starts where leg ${i - 1} ends');
      }
      expect(legs.last.depthEndMeters, 0, reason: '$what ends at 0 m');
    }

    test('the bailout starts from the deepest level with the tissues from '
        'there', () {
      final r = ocAir(const [
        DivePlanSegment(depthMeters: 40, durationMinutes: 20, gasMixIndex: 0),
        DivePlanSegment(depthMeters: 18, durationMinutes: 10, gasMixIndex: 0),
      ]);
      // Bailing out at the end of the 40 m level is the same bailout as on
      // a plan that ends there.
      final square = ocAir(const [
        DivePlanSegment(depthMeters: 40, durationMinutes: 20, gasMixIndex: 0),
      ]);
      expect(r.bailoutTriggerDepthMeters, 40);
      expect(r.bailout.stops.first.depthStartMeters, 40);
      expect(
          r.bailout.stops
              .map((s) => (s.depthStartMeters, s.depthEndMeters, s.duration)),
          square.bailout.stops
              .map((s) => (s.depthStartMeters, s.depthEndMeters, s.duration)));
      // The chart shows the dive up to the trigger, then the bailout: no
      // 18 m leg followed by a jump back to 40 m.
      expect(r.bailoutProfile.last.depthEndMeters, 40);
      expect(r.bailoutProfile.every((l) => l.depthEndMeters != 18), isTrue);
      expectContinuous([...r.bailoutProfile, ...r.bailout.stops], 'bailout');
      expectContinuous([...r.profile, ...r.diveAscent], 'dive');
    });

    test('the bailout bottom mix comes from the gas at the trigger, not the '
        'first gas', () {
      final r = ocAir(const [
        DivePlanSegment(depthMeters: 30, durationMinutes: 20, gasMixIndex: 1),
      ], gases: const [
        DivePlanGas(oxygenPercent: 50, heliumPercent: 0, isDiluent: false),
        air,
      ]);
      // Air is breathable at 30 m, so it is the bottom mix; EAN 50 is not.
      expect(r.bailout.stops.first.gas.oxygenPercent, 21);
      expect(r.bailout.stops.first.gas.heliumPercent, 0);
    });

    test('an upward transit stops where the ceiling requires', () {
      final r = ocAir(const [
        DivePlanSegment(depthMeters: 50, durationMinutes: 45, gasMixIndex: 0),
        DivePlanSegment(depthMeters: 0, durationMinutes: 1, gasMixIndex: 0),
      ]);
      final holds = r.profile
          .where((l) =>
              l.depthStartMeters == l.depthEndMeters &&
              l.depthStartMeters > 0 &&
              l.depthStartMeters < 50)
          .toList();
      expect(holds, isNotEmpty, reason: 'deco stops on the way to 0 m');
      for (final h in holds) {
        expect(h.depthStartMeters % 3, 0,
            reason: 'stop at ${h.depthStartMeters} m is on the 3 m grid');
      }
      expectContinuous([...r.profile, ...r.diveAscent], 'dive');
      _expectCeilingRespected([...r.profile, ...r.diveAscent], gfHigh: 0.85);
      // Far longer than the 2:47 straight ascent the plan used to show.
      expect(r.totalRuntime.inMinutes, greaterThan(45 + 3 + 30));
    });

    test('the transit stops honour the last stop depth', () {
      PlanResult run(double lastStop) => runPlan(
            gases: const [air],
            segments: const [
              DivePlanSegment(
                  depthMeters: 50, durationMinutes: 45, gasMixIndex: 0),
              DivePlanSegment(
                  depthMeters: 0, durationMinutes: 1, gasMixIndex: 0),
            ],
            bailout: const [],
            mode: DivePlanMode.oc,
            gfLow: 30,
            gfHigh: 85,
            useVpmb: false,
            vpmbConservatism: 2,
            ascentRateMpm: 9,
            descentRateMpm: 18,
            bottomSetpoint: 1.3,
            transitSetpoint: 0.7,
            decoSetpoint: 1.4,
            lastStopDepthMeters: lastStop,
            availableTanks: const [kAl80],
          )!;
      final r = run(6);
      final holdDepths = r.profile
          .where((l) => l.depthStartMeters == l.depthEndMeters)
          .map((l) => l.depthStartMeters);
      expect(holdDepths, isNot(contains(3)));
      expect(holdDepths, contains(6));
    });

    test('a CC multilevel plan with deco between levels stays continuous',
        () {
      final r = runPlan(
        gases: const [
          DivePlanGas(oxygenPercent: 18, heliumPercent: 45, isDiluent: true),
        ],
        segments: const [
          DivePlanSegment(
              depthMeters: 60, durationMinutes: 30, gasMixIndex: 0),
          DivePlanSegment(
              depthMeters: 6, durationMinutes: 5, gasMixIndex: 0),
        ],
        bailout: const [],
        mode: DivePlanMode.cc,
        gfLow: 30,
        gfHigh: 70,
        useVpmb: false,
        vpmbConservatism: 2,
        ascentRateMpm: 9,
        descentRateMpm: 18,
        bottomSetpoint: 1.3,
        transitSetpoint: 0.7,
        decoSetpoint: 1.4,
        lastStopDepthMeters: 3,
        availableTanks: const [kAl40, kAl80],
      )!;
      expect(
          r.profile.where((l) =>
              l.depthStartMeters == l.depthEndMeters &&
              l.depthStartMeters > 6 &&
              l.depthStartMeters < 60),
          isNotEmpty);
      expectContinuous([...r.profile, ...r.diveAscent], 'dive');
      expectContinuous([...r.bailoutProfile, ...r.bailout.stops], 'bailout');
      expect(r.bailoutTriggerDepthMeters, 60);
    });

    test('a multilevel plan that needs no stop between levels keeps one '
        'transit leg', () {
      final r = ocAir(const [
        DivePlanSegment(depthMeters: 40, durationMinutes: 20, gasMixIndex: 0),
        DivePlanSegment(depthMeters: 18, durationMinutes: 10, gasMixIndex: 0),
      ]);
      expect(
          r.profile.where(
              (l) => l.depthStartMeters == 40 && l.depthEndMeters == 18),
          hasLength(1));
      _expectCeilingRespected([...r.profile, ...r.diveAscent], gfHigh: 0.85);
    });

    PlanResult airPlan(List<DivePlanSegment> segments,
            {required int fast, required int slow, double lastStop = 3}) =>
        runPlan(
          gases: const [air],
          segments: segments,
          bailout: const [],
          mode: DivePlanMode.oc,
          gfLow: 30,
          gfHigh: 85,
          useVpmb: false,
          vpmbConservatism: 2,
          ascentRateMpm: fast,
          ascentRateFastMpm: fast,
          ascentRateSlowMpm: slow,
          descentRateMpm: 18,
          bottomSetpoint: 1.3,
          transitSetpoint: 0.7,
          decoSetpoint: 1.4,
          lastStopDepthMeters: lastStop,
          availableTanks: const [kAl80],
        )!;

    test('a transit stop that cannot be cleared is reported as unsolved', () {
      final r = airPlan(const [
        DivePlanSegment(depthMeters: 50, durationMinutes: 45, gasMixIndex: 0),
        DivePlanSegment(depthMeters: 0, durationMinutes: 1, gasMixIndex: 0),
      ], fast: 9, slow: 3, lastStop: 9);
      expect(r.diveAscent, isEmpty);
      expect(r.unsolvedStopDepthMeters, 9);
    });

    test('stops on a transit make the plan a deco plan', () {
      final r = airPlan(const [
        DivePlanSegment(depthMeters: 50, durationMinutes: 45, gasMixIndex: 0),
        DivePlanSegment(depthMeters: 0, durationMinutes: 1, gasMixIndex: 0),
      ], fast: 9, slow: 3);
      expect(r.diveAscent, isEmpty);
      expect(r.decoRequired, isTrue);
    });

    test('a transit keeps the slow ascent from the first stop even without '
        'a hold', () {
      final r = airPlan(const [
        DivePlanSegment(depthMeters: 47, durationMinutes: 5, gasMixIndex: 0),
        DivePlanSegment(depthMeters: 0, durationMinutes: 1, gasMixIndex: 0),
      ], fast: 18, slow: 7);
      final up = r.profile.where((l) =>
          l.depthEndMeters < l.depthStartMeters &&
          l.depthStartMeters <= 47);
      final seconds = up.fold<int>(0, (t, l) => t + l.duration.inSeconds);
      // A straight 47 m at 18 m/min is 157 s; the slow part makes it longer.
      expect(seconds, greaterThan(157 + 30));
      _expectCeilingRespected([...r.profile, ...r.diveAscent], gfHigh: 0.85);
    });

    test('the profile keeps fast and slow transit legs apart', () {
      final r = airPlan(const [
        DivePlanSegment(depthMeters: 17, durationMinutes: 49, gasMixIndex: 0),
        DivePlanSegment(depthMeters: 0, durationMinutes: 1, gasMixIndex: 0),
      ], fast: 18, slow: 7);
      final up = r.profile
          .where((l) => l.depthEndMeters < l.depthStartMeters)
          .toList();
      expect(up.any((l) => l.depthStartMeters == 17 && l.depthEndMeters == 3),
          isFalse,
          reason: 'fast and slow legs are not one straight line');
      for (final l in up) {
        final mpm = (l.depthStartMeters - l.depthEndMeters) /
            (l.duration.inSeconds / 60);
        expect((mpm - 18).abs() < 2 || (mpm - 7).abs() < 1, isTrue,
            reason: '${l.depthStartMeters}→${l.depthEndMeters} m at '
                '${mpm.toStringAsFixed(1)} m/min is one rate');
      }
    });

    test('a transit cut at an off-grid level rounds on the running total',
        () {
      final r = airPlan(const [
        DivePlanSegment(depthMeters: 20, durationMinutes: 45, gasMixIndex: 0),
        DivePlanSegment(depthMeters: 5.5, durationMinutes: 5, gasMixIndex: 0),
      ], fast: 18, slow: 7);
      final travel = r.profile
          .where((l) =>
              l.depthEndMeters < l.depthStartMeters &&
              l.depthStartMeters <= 20)
          .fold<int>(0, (t, l) => t + l.duration.inSeconds);
      // 20→9 m at 18 m/min (36.7 s), then 9→6 m and 6→5.5 m at 7 m/min
      // (25.7 s, 4.3 s): 66.7 s in all. Cutting planDeco's 26 s leg
      // 6→3 m in proportion would give 4 s and 66 s.
      expect(travel, 67);
    });
  });
}

/// Replays OC legs through ZH-L16C and checks that no leg ends above the
/// ceiling at [gfHigh], the loosest gradient the planner ever allows.
void _expectCeilingRespected(List<AscentStop> legs, {required double gfHigh}) {
  const surface = 1.013;
  final pN2 = List<double>.filled(16, surfaceEquilibriumN2Bar);
  final pHe = List<double>.filled(16, 0.0);
  for (final l in legs) {
    final ambient = surface + (l.depthStartMeters + l.depthEndMeters) / 20.0;
    final alveolar = ambient - waterVapourPressureBar;
    final fO2 = l.gas.oxygenPercent / 100.0;
    final fHe = l.gas.heliumPercent / 100.0;
    for (var c = 0; c < 16; c++) {
      pN2[c] = loadCompartment(
        currentLoadBar: pN2[c],
        inertGasPartialPressureBar: (1 - fO2 - fHe) * alveolar,
        halfTimeMin: zhl16cTissues[c].halfTimeN2Min,
        intervalSeconds: l.duration.inSeconds,
      );
      pHe[c] = loadCompartment(
        currentLoadBar: pHe[c],
        inertGasPartialPressureBar: fHe * alveolar,
        halfTimeMin: zhl16cTissues[c].halfTimeHeMin,
        intervalSeconds: l.duration.inSeconds,
      );
    }
    if (l.depthEndMeters >= l.depthStartMeters) continue;
    var ceiling = 0.0;
    for (var c = 0; c < 16; c++) {
      final load = pN2[c] + pHe[c];
      final t = zhl16cTissues[c];
      final fN2 = pN2[c] / (load > 0 ? load : 1);
      final a = t.aN2 * fN2 + t.aHe * (1 - fN2);
      final b = t.bN2 * fN2 + t.bHe * (1 - fN2);
      final tol = (load - a * gfHigh) * b / (b + gfHigh * (1 - b));
      final m = (tol - surface) * 10;
      if (m > ceiling) ceiling = m;
    }
    expect(ceiling, lessThanOrEqualTo(l.depthEndMeters + 0.3),
        reason: 'leg ${l.depthStartMeters}→${l.depthEndMeters} m ends above '
            'the ceiling ($ceiling m)');
  }
}
