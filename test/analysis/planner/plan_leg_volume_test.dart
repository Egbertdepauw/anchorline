import 'package:ccrlogger/analysis/planner/plan_runner.dart';
import 'package:ccrlogger/data/models/dive_plan.dart';
import 'package:flutter_test/flutter_test.dart';

/// Every comparison is exact, not closeTo: the plan's gas numbers must keep
/// the same order of arithmetic.
void main() {
  const gases = [
    DivePlanGas(oxygenPercent: 18, heliumPercent: 45, isDiluent: false),
    DivePlanGas(oxygenPercent: 50, heliumPercent: 0, isDiluent: false),
  ];

  test('OC: legs use SAC x average ambient x minutes, O2 its fraction of it',
      () {
    const sac = 17;
    for (var depth = 33.0; depth <= 60; depth += 3) {
      final r = runPlan(
        gases: gases,
        segments: [
          DivePlanSegment(
              depthMeters: depth, durationMinutes: 23, gasMixIndex: 0),
        ],
        bailout: const [],
        mode: DivePlanMode.oc,
        gfLow: 30,
        gfHigh: 70,
        useVpmb: false,
        vpmbConservatism: 2,
        ascentRateMpm: 9,
        descentRateMpm: 18,
        bottomSetpoint: 1.3,
        transitSetpoint: 1.3,
        decoSetpoint: 1.3,
        lastStopDepthMeters: 6,
        availableTanks: const [],
        ocSacLPerMin: sac,
      )!;
      var oxygen = 0.0;
      for (final leg in [...r.profile, ...r.diveAscent]) {
        final avgDepth = (leg.depthStartMeters + leg.depthEndMeters) / 2.0;
        final ambient = 1.013 + avgDepth / 10.0;
        final minutes = leg.duration.inSeconds / 60.0;
        expect(leg.volumeLitresConsumed, sac * ambient * minutes,
            reason: '$depth m');
        oxygen += sac * ambient * (leg.gas.oxygenPercent / 100.0) * minutes;
      }
      expect(r.oxygenConsumedLitres, oxygen, reason: '$depth m');
    }
  });
}
