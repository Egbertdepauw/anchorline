import 'package:ccrlogger/analysis/bailout/tank_recommender.dart'
    show kAl40, kAl80;
import 'package:ccrlogger/analysis/planner/plan_result.dart';
import 'package:ccrlogger/analysis/planner/plan_runner.dart';
import 'package:ccrlogger/data/models/dive_plan.dart';
import 'package:flutter_test/flutter_test.dart';

// A cave-style plan: in to 45 m, then back to 30 m for the far end, on
// 21/35 with EAN50 as the deco gas. The turn is the end of the 30 m level.
const _twoLevels = [
  DivePlanSegment(
      depthMeters: 45, durationMinutes: 10, gasMixIndex: 0, setpoint: 1.3),
  DivePlanSegment(
      depthMeters: 30, durationMinutes: 20, gasMixIndex: 0, setpoint: 1.3),
];

PlanResult _run({
  bool overhead = false,
  double factor = 1.0,
  List<DivePlanSegment> segments = _twoLevels,
}) =>
    runPlan(
      gases: const [
        DivePlanGas(oxygenPercent: 21, heliumPercent: 35, isDiluent: true),
        DivePlanGas(oxygenPercent: 50, heliumPercent: 0, isDiluent: false),
      ],
      segments: segments,
      bailout: const [
        DivePlanBailoutBottle(
            gasMixIndex: 0, waterCapacityL: 11.0, fillPressureBar: 200),
        DivePlanBailoutBottle(
            gasMixIndex: 1, waterCapacityL: 5.7, fillPressureBar: 200),
      ],
      mode: DivePlanMode.cc,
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
      decoSetpoint: 1.3,
      lastStopDepthMeters: 3,
      availableTanks: const [kAl40, kAl80],
      overhead: overhead,
      exitTimeFactor: factor,
    )!;

double _litres(PlanResult r) =>
    r.bailout.perGas.values.fold(0.0, (a, u) => a + u.requiredL);

void main() {
  test('overhead off gives an open-water bailout with no route', () {
    final r = _run();
    expect(r.bailout.routeDuration, isNull);
    expect(r.bailout.stagePickups, isEmpty);
  });

  test('overhead on plans the bailout along the route out', () {
    final open = _run();
    final ovh = _run(overhead: true);
    expect(ovh.bailout.routeDuration, isNotNull);
    // Route in: descent 150 s + 10 min + 15 m rise at 9 m/min + 20 min.
    expect(ovh.bailout.routeDuration!.inSeconds,
        closeTo(150 + 600 + 100 + 1200, 5));
    expect(ovh.bailout.totalTime, isNot(open.bailout.totalTime));
    expect(_litres(ovh), greaterThan(0));
    // ignore: avoid_print
    print('open ${_litres(open).round()} L, overhead '
        '${_litres(ovh).round()} L, x1.5 '
        '${_litres(_run(overhead: true, factor: 1.5)).round()} L');
  });

  test('the bailout starts from the end of the last level, not the deepest',
      () {
    final ovh = _run(overhead: true);
    expect(ovh.bailoutTriggerDepthMeters, 30);
    expect(ovh.bailoutProfile.last.depthEndMeters, 30);
    expect(ovh.bailout.stops.first.depthStartMeters, 30);
    expect(_run().bailoutTriggerDepthMeters, 45);
  });

  test('stops held between levels are part of the way out (#426)', () {
    final r = _run(overhead: true, segments: const [
      DivePlanSegment(
          depthMeters: 45, durationMinutes: 40, gasMixIndex: 0, setpoint: 1.3),
      DivePlanSegment(
          depthMeters: 15, durationMinutes: 10, gasMixIndex: 0, setpoint: 1.3),
    ]);
    final held = r.profile.where((s) =>
        s.isStop && s.depthStartMeters > 15 && s.depthStartMeters < 45);
    expect(held, isNotEmpty);
    final wayIn =
        r.profile.fold<int>(0, (a, s) => a + s.duration.inSeconds);
    expect(r.bailout.routeDuration!.inSeconds, wayIn);
  });

  test('an exit factor of 1.5 needs more gas than 1.0', () {
    final base = _run(overhead: true);
    final slow = _run(overhead: true, factor: 1.5);
    expect(_litres(slow), greaterThan(_litres(base)));
    expect(slow.bailout.totalTime, greaterThan(base.bailout.totalTime));
  });

  test('the factor does nothing while overhead is off', () {
    expect(_litres(_run(factor: 1.5)), _litres(_run()));
  });
}
