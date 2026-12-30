import 'dart:math' as math;

import 'package:ccrlogger/analysis/bailout/tank_recommender.dart'
    show kAl40, kAl80;
import 'package:ccrlogger/analysis/oxygen_toxicity.dart';
import 'package:ccrlogger/analysis/planner/plan_result.dart';
import 'package:ccrlogger/analysis/planner/plan_runner.dart';
import 'package:ccrlogger/data/models/dive_plan.dart';
import 'package:flutter_test/flutter_test.dart';

/// Two whole plans pinned to their numbers, so a change of convention in one
/// phase of the planner shows up as a change here (#297). The values are the
/// planner's own output, not taken from another planner.
void main() {
  PlanResult ccr({required double decoSwitchDepthMeters}) => runPlan(
        gases: const [
          DivePlanGas(oxygenPercent: 18, heliumPercent: 45, isDiluent: true),
        ],
        segments: const [
          DivePlanSegment(
              depthMeters: 60,
              durationMinutes: 40,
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
        decoSetpoint: 1.4,
        decoSwitchDepthMeters: decoSwitchDepthMeters,
        lastStopDepthMeters: 6,
        availableTanks: const [kAl40, kAl80],
      )!;

  PlanResult oc() => runPlan(
        gases: const [
          DivePlanGas(oxygenPercent: 21, heliumPercent: 35, isDiluent: false),
          DivePlanGas(oxygenPercent: 50, heliumPercent: 0, isDiluent: false),
        ],
        segments: const [
          DivePlanSegment(
              depthMeters: 45, durationMinutes: 25, gasMixIndex: 0),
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
        lastStopDepthMeters: 6,
        availableTanks: const [kAl40, kAl80],
      )!;

  /// The stops as depth (m) → minutes.
  Map<int, int> stopsOf(PlanResult r) => {
        for (final s in r.diveAscent.where((s) => s.isStop))
          s.depthStartMeters.toInt(): s.duration.inMinutes,
      };

  test('CCR 60 m / 40 min on 18/45, SP 1.3, deco SP 1.4 from 21 m', () {
    final r = ccr(decoSwitchDepthMeters: 21);
    expect(stopsOf(r), {
      33: 2, 30: 1, 27: 3, 24: 2, 21: 4, 18: 4, 15: 6, 12: 8, 9: 10, 6: 45, //
    });
    expect(r.totalRuntime, const Duration(minutes: 135));
    expect(r.cnsPercent, closeTo(82.48, 0.005));
    expect(r.otuTotal, closeTo(208.36, 0.005));
  });

  test('CCR 60 m / 40 min on 18/45, SP 1.3, deco SP 1.4 from the bottom', () {
    final r = ccr(decoSwitchDepthMeters: 99);
    expect(stopsOf(r), {
      33: 2, 30: 1, 27: 2, 24: 3, 21: 3, 18: 5, 15: 6, 12: 7, 9: 10, 6: 44, //
    });
    expect(r.totalRuntime, const Duration(minutes: 133));
    expect(r.cnsPercent, closeTo(82.52, 0.005));
    expect(r.otuTotal, closeTo(206.98, 0.005));
  });

  test('OC 45 m / 25 min on 21/35 with EAN50', () {
    final r = oc();
    expect(stopsOf(r), {21: 1, 18: 1, 15: 1, 12: 2, 9: 3, 6: 19});
    expect(r.totalRuntime, const Duration(minutes: 59, seconds: 30));
    expect(r.cnsPercent, closeTo(21.88, 0.005));
    expect(r.otuTotal, closeTo(59.81, 0.005));
  });

  test('CNS and OTU count every leg at the ppO2 its row shows (#297)', () {
    final r = ccr(decoSwitchDepthMeters: 21);
    // Both setpoints are in use on the ascent, else this proves nothing.
    expect(r.diveAscent.map((s) => s.setpointBar).toSet(), {1.3, 1.4});
    final expected = OxygenExposure();
    for (final s in [...r.profile, ...r.diveAscent]) {
      final ambient = 1.013 + (s.depthStartMeters + s.depthEndMeters) / 20.0;
      expected.addLeg(
        ppo2Bar: math.min(s.setpointBar!, ambient),
        seconds: s.duration.inSeconds,
      );
    }
    expect(r.cnsPercent, closeTo(expected.cnsPercent, 1e-9));
    expect(r.otuTotal, closeTo(expected.otu, 1e-9));
  });
}
