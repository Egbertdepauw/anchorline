import 'package:ccrlogger/analysis/deco/gas_pressures.dart';
import 'package:ccrlogger/analysis/deco/schreiner.dart' show loadCompartment;
import 'package:ccrlogger/analysis/deco/tissue_model.dart' show zhl16cTissues;
import 'package:ccrlogger/analysis/oxygen_toxicity.dart';
import 'package:ccrlogger/analysis/planner/plan_result.dart'
    show PlanSimulatorOutput;
import 'package:ccrlogger/analysis/planner/plan_simulator.dart';
import 'package:ccrlogger/data/models/dive_plan.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('square 30 m / 20 min on 21/35 dil at SP 1.3 loads compartments above '
      'surface', () {
    final out = simulatePlan(
      gases: const [
        DivePlanGas(oxygenPercent: 21, heliumPercent: 35, isDiluent: true),
      ],
      segments: const [
        DivePlanSegment(
            depthMeters: 30,
            durationMinutes: 20,
            gasMixIndex: 0,
            setpoint: 1.3),
      ],
      mode: DivePlanMode.cc,
      descentRateMpm: 18,
      ascentRateMpm: 9,
      bottomSetpoint: 1.3,
      transitSetpoint: 0.7,
      gfLow: 30,
      gfHigh: 85,
    );
    // N2 in the fast compartments must have risen above 0.75 bar (surface).
    expect(out.triggerN2Bar[0], greaterThan(0.75));
    expect(out.triggerN2Bar[3], greaterThan(0.75));
    // He must have risen above 0 in the fast compartments.
    expect(out.triggerHeBar[0], greaterThan(0));
    // Trigger depth = the deepest segment with time > 0.
    expect(out.triggerDepthMeters, 30);
    // Bottom-time before trigger > 0.
    expect(out.totalRuntime.inMinutes, greaterThan(20));
  });

  test('empty segments returns surface-equivalent trigger state', () {
    final out = simulatePlan(
      gases: const [],
      segments: const [],
      mode: DivePlanMode.cc,
      descentRateMpm: 18,
      ascentRateMpm: 9,
      bottomSetpoint: 1.3,
      transitSetpoint: 0.7,
      gfLow: 30,
      gfHigh: 85,
    );
    expect(out.triggerDepthMeters, 0);
    expect(out.triggerN2Bar.every((n2) => (n2 - 0.745).abs() < 0.01), isTrue);
  });

  test('time-0 setpoint change updates active SP without advancing time', () {
    final out = simulatePlan(
      gases: const [
        DivePlanGas(oxygenPercent: 21, heliumPercent: 35, isDiluent: true),
      ],
      segments: const [
        DivePlanSegment(
            depthMeters: 50,
            durationMinutes: 20,
            gasMixIndex: 0,
            setpoint: 0.7),
        DivePlanSegment(
            depthMeters: 50, durationMinutes: 0, gasMixIndex: 0, setpoint: 1.3),
        DivePlanSegment(
            depthMeters: 50,
            durationMinutes: 10,
            gasMixIndex: 0,
            setpoint: 1.3),
      ],
      mode: DivePlanMode.cc,
      descentRateMpm: 18,
      ascentRateMpm: 9,
      bottomSetpoint: 1.3,
      transitSetpoint: 0.7,
      gfLow: 30,
      gfHigh: 85,
    );
    // Total time = descent (50m / 18 = 2.78 min ≈ 167 s) + 20 min + 10 min.
    // Allow ±1 s rounding tolerance.
    expect(out.totalRuntime.inSeconds, closeTo(167 + 30 * 60, 2));
  });

  test('multi-level dive: deeper segment + shallower segment',
      () {
    final out = simulatePlan(
      gases: const [
        DivePlanGas(oxygenPercent: 21, heliumPercent: 35, isDiluent: true),
      ],
      segments: const [
        DivePlanSegment(
            depthMeters: 50,
            durationMinutes: 15,
            gasMixIndex: 0,
            setpoint: 1.3),
        DivePlanSegment(
            depthMeters: 30,
            durationMinutes: 20,
            gasMixIndex: 0,
            setpoint: 1.3),
      ],
      mode: DivePlanMode.cc,
      descentRateMpm: 18,
      ascentRateMpm: 9,
      bottomSetpoint: 1.3,
      transitSetpoint: 0.7,
      gfLow: 30,
      gfHigh: 85,
    );
    expect(out.triggerDepthMeters, 50,
        reason: 'trigger = deepest segment, even if shallower segments '
            'are later in the dive');
  });

  test('CNS accumulates above zero at high PPO2 / depth', () {
    final out = simulatePlan(
      gases: const [
        DivePlanGas(oxygenPercent: 21, heliumPercent: 35, isDiluent: true),
      ],
      segments: const [
        DivePlanSegment(
            depthMeters: 50,
            durationMinutes: 30,
            gasMixIndex: 0,
            setpoint: 1.4),
      ],
      mode: DivePlanMode.cc,
      descentRateMpm: 18,
      ascentRateMpm: 9,
      bottomSetpoint: 1.4,
      transitSetpoint: 0.7,
      gfLow: 30,
      gfHigh: 85,
    );
    expect(out.cnsPercent, greaterThan(0));
    expect(out.otuTotal, greaterThan(0));
    expect(out.maxDensityGramsPerLitre, greaterThan(2.5));
  });

  test('profile emits descent + level legs in order', () {
    final out = simulatePlan(
      gases: const [
        DivePlanGas(oxygenPercent: 21, heliumPercent: 0, isDiluent: true),
      ],
      segments: const [
        DivePlanSegment(
            depthMeters: 30,
            durationMinutes: 20,
            gasMixIndex: 0,
            setpoint: 1.0),
      ],
      mode: DivePlanMode.cc,
      descentRateMpm: 18,
      ascentRateMpm: 9,
      bottomSetpoint: 1.0,
      transitSetpoint: 0.7,
      gfLow: 30,
      gfHigh: 85,
    );
    expect(out.profile.length, 2,
        reason: 'one descent leg + one level leg');
    expect(out.profile[0].depthStartMeters, 0);
    expect(out.profile[0].depthEndMeters, 30);
    expect(out.profile[0].isStop, isFalse);
    expect(out.profile[1].depthStartMeters, 30);
    expect(out.profile[1].depthEndMeters, 30);
    expect(out.profile[1].isStop, isTrue);
    expect(out.profile[1].duration, const Duration(minutes: 20));
  });

  test('multi-level dive emits descent + level + transit + level', () {
    final out = simulatePlan(
      gases: const [
        DivePlanGas(oxygenPercent: 21, heliumPercent: 0, isDiluent: true),
      ],
      segments: const [
        DivePlanSegment(
            depthMeters: 30,
            durationMinutes: 10,
            gasMixIndex: 0,
            setpoint: 1.0),
        DivePlanSegment(
            depthMeters: 20,
            durationMinutes: 15,
            gasMixIndex: 0,
            setpoint: 1.0),
      ],
      mode: DivePlanMode.cc,
      descentRateMpm: 18,
      ascentRateMpm: 9,
      bottomSetpoint: 1.0,
      transitSetpoint: 0.7,
      gfLow: 30,
      gfHigh: 85,
    );
    expect(out.profile.length, 4,
        reason:
            'descent (0→30) + level (30 m, 10 min) + transit (30→20) + level (20 m, 15 min)');
    expect(out.profile[2].depthStartMeters, 30);
    expect(out.profile[2].depthEndMeters, 20);
    expect(out.profile[2].isStop, isFalse);
    expect(out.profile[3].duration, const Duration(minutes: 15));
  });

  test('a 0-minute switch takes effect at its own depth (#299)', () {
    final out = simulatePlan(
      gases: const [
        DivePlanGas(oxygenPercent: 21, heliumPercent: 0, isDiluent: false),
        DivePlanGas(oxygenPercent: 50, heliumPercent: 0, isDiluent: false),
      ],
      segments: const [
        DivePlanSegment(depthMeters: 30, durationMinutes: 20, gasMixIndex: 0),
        DivePlanSegment(depthMeters: 21, durationMinutes: 0, gasMixIndex: 1),
        DivePlanSegment(depthMeters: 21, durationMinutes: 10, gasMixIndex: 1),
      ],
      mode: DivePlanMode.oc,
      descentRateMpm: 18,
      ascentRateMpm: 9,
      bottomSetpoint: 1.3,
      transitSetpoint: 0.7,
      gfLow: 30,
      gfHigh: 85,
    );
    final transit = out.profile.singleWhere((s) =>
        s.depthStartMeters == 30 && s.depthEndMeters == 21);
    expect(transit.gas.oxygenPercent, 21,
        reason: 'the diver reaches 21 m before switching');
    expect(out.profile.last.gas.oxygenPercent, 50);
    expect(out.endDepthMeters, 21);
  });

  test('a 0-minute waypoint between levels counts for the max depth (#296)',
      () {
    final out = simulatePlan(
      gases: const [
        DivePlanGas(oxygenPercent: 21, heliumPercent: 0, isDiluent: false),
      ],
      segments: const [
        DivePlanSegment(depthMeters: 30, durationMinutes: 10, gasMixIndex: 0),
        DivePlanSegment(depthMeters: 40, durationMinutes: 0, gasMixIndex: 0),
        DivePlanSegment(depthMeters: 20, durationMinutes: 10, gasMixIndex: 0),
        // An ascent switch after the last level is not visited.
        DivePlanSegment(depthMeters: 50, durationMinutes: 0, gasMixIndex: 0),
      ],
      mode: DivePlanMode.oc,
      descentRateMpm: 18,
      ascentRateMpm: 9,
      bottomSetpoint: 1.3,
      transitSetpoint: 0.7,
      gfLow: 30,
      gfHigh: 85,
    );
    expect(out.triggerDepthMeters, 40);
  });

  group('trigger snapshot and transits (#290)', () {
    const air =
        DivePlanGas(oxygenPercent: 21, heliumPercent: 0, isDiluent: false);

    test('the trigger is the end of the deepest level, the end is the last '
        'level', () {
      final multi = simulatePlan(
        gases: const [air],
        segments: const [
          DivePlanSegment(
              depthMeters: 40, durationMinutes: 20, gasMixIndex: 0),
          DivePlanSegment(
              depthMeters: 18, durationMinutes: 10, gasMixIndex: 0),
        ],
        mode: DivePlanMode.oc,
        descentRateMpm: 18,
        ascentRateMpm: 9,
        bottomSetpoint: 1.3,
        transitSetpoint: 0.7,
        gfLow: 30,
        gfHigh: 85,
      );
      final square = simulatePlan(
        gases: const [air],
        segments: const [
          DivePlanSegment(
              depthMeters: 40, durationMinutes: 20, gasMixIndex: 0),
        ],
        mode: DivePlanMode.oc,
        descentRateMpm: 18,
        ascentRateMpm: 9,
        bottomSetpoint: 1.3,
        transitSetpoint: 0.7,
        gfLow: 30,
        gfHigh: 85,
      );
      expect(multi.triggerDepthMeters, 40);
      expect(multi.triggerN2Bar, square.triggerN2Bar);
      expect(multi.triggerRuntime, square.totalRuntime);
      expect(multi.triggerProfileLegCount, square.profile.length);
      expect(multi.triggerGasIndex, 0);
      expect(multi.endDepthMeters, 18);
      expect(multi.endN2Bar, isNot(multi.triggerN2Bar));
    });

    test('an upward transit holds deco stops before the next level', () {
      final out = simulatePlan(
        gases: const [air],
        segments: const [
          DivePlanSegment(
              depthMeters: 50, durationMinutes: 45, gasMixIndex: 0),
          DivePlanSegment(depthMeters: 0, durationMinutes: 1, gasMixIndex: 0),
        ],
        mode: DivePlanMode.oc,
        descentRateMpm: 18,
        ascentRateMpm: 9,
        bottomSetpoint: 1.3,
        transitSetpoint: 0.7,
        gfLow: 30,
        gfHigh: 85,
      );
      final up = out.profile
          .skipWhile((l) => l.depthEndMeters != 50 ||
              l.depthStartMeters != 50)
          .skip(1)
          .toList();
      // Transit legs and stops, then the 1 minute at 0 m.
      expect(up.first.depthStartMeters, 50);
      expect(up.last.depthStartMeters, 0);
      expect(up.where((l) => l.depthStartMeters == l.depthEndMeters &&
          l.depthStartMeters > 0), isNotEmpty);
      for (var i = 1; i < up.length; i++) {
        expect(up[i].depthStartMeters, up[i - 1].depthEndMeters);
      }
      // 50 m at 9 m/min alone is 333 s; with stops it is far longer.
      expect(out.totalRuntime.inSeconds,
          greaterThan(167 + 45 * 60 + 333 + 60 + 20 * 60));
    });
  });

  group('transit review findings (#290)', () {
    const air =
        DivePlanGas(oxygenPercent: 21, heliumPercent: 0, isDiluent: false);
    const ean50 =
        DivePlanGas(oxygenPercent: 50, heliumPercent: 0, isDiluent: false);

    PlanSimulatorOutput run(List<DivePlanSegment> segments,
            {required int fast,
            required int slow,
            double lastStop = 3,
            List<DivePlanGas> gases = const [air]}) =>
        simulatePlan(
          gases: gases,
          segments: segments,
          mode: DivePlanMode.oc,
          descentRateMpm: 18,
          ascentRateMpm: fast,
          ascentRateSlowMpm: slow,
          bottomSetpoint: 1.3,
          transitSetpoint: 0.7,
          gfLow: 30,
          gfHigh: 85,
          lastStopDepthMeters: lastStop,
        );

    test('a transit only has to clear its destination, not the surface', () {
      final out = run(const [
        DivePlanSegment(depthMeters: 50, durationMinutes: 45, gasMixIndex: 0),
        DivePlanSegment(depthMeters: 8, durationMinutes: 10, gasMixIndex: 1),
      ], fast: 9, slow: 3, lastStop: 9, gases: const [air, ean50]);
      expect(out.transitUnsolvedStopDepthMeters, isNull);
      final hold9 = out.profile.singleWhere((l) =>
          l.depthStartMeters == 9 && l.depthEndMeters == 9);
      expect(hold9.duration.inMinutes, lessThan(600));
      // The 9 m hold is shorter than the one needed to surface from 9 m.
      final toSurface = run(const [
        DivePlanSegment(depthMeters: 50, durationMinutes: 45, gasMixIndex: 0),
        DivePlanSegment(depthMeters: 0, durationMinutes: 1, gasMixIndex: 0),
      ], fast: 9, slow: 3, lastStop: 9);
      expect(toSurface.transitUnsolvedStopDepthMeters, 9);
    });

    test('a constant-rate transit stays one leg at its own time', () {
      final out = run(const [
        DivePlanSegment(depthMeters: 12, durationMinutes: 1, gasMixIndex: 0),
        DivePlanSegment(depthMeters: 9.5, durationMinutes: 1, gasMixIndex: 0),
      ], fast: 18, slow: 15);
      final up = out.profile
          .where((l) => l.depthEndMeters < l.depthStartMeters)
          .toList();
      expect(up, hasLength(1));
      // 2.5 m at 18 m/min is 8.3 s.
      expect(up.single.duration.inSeconds, 8);
    });
  });

  group('one gas convention with the ascent and the replay (#297)', () {
    PlanSimulatorOutput level(
      DivePlanGas gas, {
      required DivePlanMode mode,
      required double depth,
      required int minutes,
      double setpoint = 1.3,
    }) =>
        simulatePlan(
          gases: [gas],
          segments: [
            DivePlanSegment(
                depthMeters: depth, durationMinutes: minutes, gasMixIndex: 0),
          ],
          mode: mode,
          descentRateMpm: 18,
          ascentRateMpm: 9,
          bottomSetpoint: setpoint,
          transitSetpoint: 0.7,
          gfLow: 30,
          gfHigh: 85,
        );

    test('a dive starts at the shared surface equilibrium', () {
      final out = simulatePlan(
        gases: const [],
        segments: const [],
        mode: DivePlanMode.oc,
        descentRateMpm: 18,
        ascentRateMpm: 9,
        bottomSetpoint: 1.3,
        transitSetpoint: 0.7,
        gfLow: 30,
        gfHigh: 85,
      );
      expect(out.endN2Bar, everyElement(surfaceEquilibriumN2Bar));
    });

    test('tissues load on the inert pressure without water vapour', () {
      const trimix =
          DivePlanGas(oxygenPercent: 18, heliumPercent: 45, isDiluent: true);
      for (final mode in DivePlanMode.values) {
        final out = level(trimix, mode: mode, depth: 30, minutes: 20);
        final onLoop = mode == DivePlanMode.cc;
        final n2 = List<double>.filled(16, surfaceEquilibriumN2Bar);
        final he = List<double>.filled(16, 0.0);
        // The descent at its mean depth on the transit SP, then the level.
        const legs = [(15.0, 100, 0.7), (30.0, 1200, 1.3)];
        for (final (depth, seconds, sp) in legs) {
          final (paN2, paHe) = inertPartialPressures(
            ambientBar: 1.013 + depth / 10.0,
            mix: toDiveGasMix(trimix),
            setpointBar: onLoop ? sp : 0.0,
          );
          for (var c = 0; c < 16; c++) {
            n2[c] = loadCompartment(
              currentLoadBar: n2[c],
              inertGasPartialPressureBar: paN2,
              halfTimeMin: zhl16cTissues[c].halfTimeN2Min,
              intervalSeconds: seconds,
            );
            he[c] = loadCompartment(
              currentLoadBar: he[c],
              inertGasPartialPressureBar: paHe,
              halfTimeMin: zhl16cTissues[c].halfTimeHeMin,
              intervalSeconds: seconds,
            );
          }
        }
        for (var c = 0; c < 16; c++) {
          expect(out.endN2Bar[c], closeTo(n2[c], 1e-9), reason: '$mode N2 $c');
          expect(out.endHeBar[c], closeTo(he[c], 1e-9), reason: '$mode He $c');
        }
      }
    });

    test('a setpoint the depth cannot hold counts as ambient', () {
      const air =
          DivePlanGas(oxygenPercent: 21, heliumPercent: 0, isDiluent: true);
      final out = level(air,
          mode: DivePlanMode.cc, depth: 3, minutes: 60, setpoint: 1.6);
      // 3 m in 10 s on the transit SP, then an hour at ambient, 1.313 bar.
      final expected = OxygenExposure()
        ..addLeg(ppo2Bar: 0.7, seconds: 10)
        ..addLeg(ppo2Bar: 1.313, seconds: 3600);
      expect(out.cnsPercent, closeTo(expected.cnsPercent, 1e-9));
      expect(out.otuTotal, closeTo(expected.otu, 1e-9));
    });
  });
}
