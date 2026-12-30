import 'package:ccrlogger/analysis/bailout/tank_recommender.dart'
    show kAl40, kAl80;
import 'package:ccrlogger/analysis/deco/deco_planner.dart';
import 'package:ccrlogger/analysis/planner/plan_result.dart';
import 'package:ccrlogger/analysis/planner/plan_runner.dart';
import 'package:ccrlogger/analysis/planner/plan_validation.dart';
import 'package:ccrlogger/data/models/dive_plan.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;

const _dil = DivePlanGas(oxygenPercent: 21, heliumPercent: 35, isDiluent: true);
const _seg = DivePlanSegment(
    depthMeters: 40, durationMinutes: 20, gasMixIndex: 0, setpoint: 1.3);

String? _validate({
  List<DivePlanGas> gases = const [_dil],
  List<DivePlanSegment> segments = const [_seg],
  List<DivePlanBailoutBottle> bailout = const [],
  int ascentFast = 9,
  int ascentSlow = 9,
  int descent = 18,
  double bottomSp = 1.3,
  double ascentSp = 0.7,
  double decoSp = 1.4,
  double lastStop = 6,
  double decoSwitch = 0,
  int ocSac = 20,
}) =>
    validatePlanInputs(
      gases: gases,
      segments: segments,
      bailout: bailout,
      ascentRateFastMpm: ascentFast,
      ascentRateSlowMpm: ascentSlow,
      descentRateMpm: descent,
      bottomSetpoint: bottomSp,
      transitSetpoint: ascentSp,
      decoSetpoint: decoSp,
      lastStopDepthMeters: lastStop,
      decoSwitchDepthMeters: decoSwitch,
      ocSacLPerMin: ocSac,
    );

PlanResult? _run({
  List<DivePlanGas> gases = const [_dil],
  List<DivePlanSegment> segments = const [_seg],
  int ascent = 9,
  int ocSac = 20,
  double lastStop = 6,
}) =>
    runPlan(
      gases: gases,
      segments: segments,
      bailout: const [],
      mode: DivePlanMode.cc,
      gfLow: 30,
      gfHigh: 85,
      useVpmb: false,
      vpmbConservatism: 2,
      ascentRateMpm: ascent,
      descentRateMpm: 18,
      bottomSetpoint: 1.3,
      transitSetpoint: 0.7,
      decoSetpoint: 1.4,
      lastStopDepthMeters: lastStop,
      ocSacLPerMin: ocSac,
      availableTanks: const [kAl40, kAl80],
    );

void main() {
  group('validatePlanInputs', () {
    test('a normal plan is valid', () {
      expect(_validate(), isNull);
    });

    test('a gas over 100 % in total is invalid', () {
      expect(
          _validate(gases: const [
            DivePlanGas(oxygenPercent: 80, heliumPercent: 60, isDiluent: true)
          ]),
          isNotNull);
    });

    test('a gas with O2 below 1 or above 100, or He below 0, is invalid', () {
      for (final g in const [
        DivePlanGas(oxygenPercent: 0, heliumPercent: 100, isDiluent: true),
        DivePlanGas(oxygenPercent: 101, heliumPercent: 0, isDiluent: true),
        DivePlanGas(oxygenPercent: 21, heliumPercent: -1, isDiluent: true),
      ]) {
        expect(_validate(gases: [g]), isNotNull, reason: '$g');
      }
    });

    test('a non-finite or negative depth or a negative duration is invalid',
        () {
      for (final d in [double.nan, double.infinity, -1.0]) {
        expect(
            _validate(segments: [
              DivePlanSegment(
                  depthMeters: d, durationMinutes: 10, gasMixIndex: 0)
            ]),
            isNotNull,
            reason: '$d');
      }
      expect(
          _validate(segments: const [
            DivePlanSegment(depthMeters: 30, durationMinutes: -5, gasMixIndex: 0)
          ]),
          isNotNull);
    });

    test('a switch after the last level deeper than that level is invalid '
        '(#296)', () {
      const level = DivePlanSegment(
          depthMeters: 18, durationMinutes: 30, gasMixIndex: 0);
      const ean50 =
          DivePlanGas(oxygenPercent: 50, heliumPercent: 0, isDiluent: true);
      expect(
          _validate(gases: const [_dil, ean50], segments: const [
            level,
            DivePlanSegment(depthMeters: 21, durationMinutes: 0, gasMixIndex: 1),
          ]),
          isNotNull);
      // At or above the level it is a switch on the ascent.
      for (final d in [18.0, 9.0]) {
        expect(
            _validate(gases: const [_dil, ean50], segments: [
              level,
              DivePlanSegment(depthMeters: d, durationMinutes: 0, gasMixIndex: 1),
            ]),
            isNull,
            reason: '$d m');
      }
      // A 0-minute waypoint between levels may be deeper.
      expect(
          _validate(gases: const [_dil, ean50], segments: const [
            level,
            DivePlanSegment(depthMeters: 21, durationMinutes: 0, gasMixIndex: 1),
            DivePlanSegment(depthMeters: 15, durationMinutes: 5, gasMixIndex: 1),
          ]),
          isNull);
    });

    test('a non-finite or negative segment setpoint is invalid', () {
      for (final sp in [double.nan, -0.5]) {
        expect(
            _validate(segments: [
              DivePlanSegment(
                  depthMeters: 30,
                  durationMinutes: 10,
                  gasMixIndex: 0,
                  setpoint: sp)
            ]),
            isNotNull,
            reason: '$sp');
      }
    });

    test('zero or negative rates are invalid', () {
      expect(_validate(ascentFast: 0), isNotNull);
      expect(_validate(ascentSlow: 0), isNotNull);
      expect(_validate(descent: 0), isNotNull);
      expect(_validate(ascentSlow: -3), isNotNull);
    });

    test('non-finite or negative setpoints, depths and SAC are invalid', () {
      expect(_validate(bottomSp: double.nan), isNotNull);
      expect(_validate(ascentSp: -0.1), isNotNull);
      expect(_validate(decoSp: double.infinity), isNotNull);
      expect(_validate(lastStop: -3), isNotNull);
      expect(_validate(decoSwitch: double.nan), isNotNull);
      expect(_validate(ocSac: -20), isNotNull);
    });

    test('a bad bailout bottle is invalid', () {
      expect(
          _validate(bailout: const [
            DivePlanBailoutBottle(
                gasMixIndex: 0, waterCapacityL: double.nan, fillPressureBar: 200)
          ]),
          isNotNull);
      expect(
          _validate(bailout: const [
            DivePlanBailoutBottle(
                gasMixIndex: 0, waterCapacityL: 5.7, fillPressureBar: -1)
          ]),
          isNotNull);
    });
  });

  group('runPlan is the last line of defence', () {
    test('a valid plan still computes', () {
      expect(_run(), isNotNull);
    });

    test('invalid input returns no result instead of throwing', () {
      expect(
          _run(segments: const [
            DivePlanSegment(
                depthMeters: double.nan, durationMinutes: 10, gasMixIndex: 0)
          ]),
          isNull);
      expect(_run(ocSac: -20), isNull);
      expect(_run(ascent: 0), isNull);
      expect(
          _run(gases: const [
            DivePlanGas(oxygenPercent: 80, heliumPercent: 60, isDiluent: true)
          ]),
          isNull);
    });
  });

  group('a gas without oxygen (#299)', () {
    const heOnly =
        DiveGasMix(oxygenPercent: 0, heliumPercent: 100, isDiluent: true);

    test('standardSwitchDepth is 0, not infinity', () {
      expect(standardSwitchDepth(heOnly), 0);
    });

    test('planDeco does not throw with a 0/100 diluent', () {
      expect(
          () => planDeco(
                initialN2Bar: List.filled(16, 0.79),
                initialHeBar: List.filled(16, 0.0),
                triggerDepthMeters: 40,
                gases: const [heOnly],
                gfLow: 30,
                gfHigh: 85,
                ascentRateFastMPerMin: 9,
                ascentRateSlowMPerMin: 9,
                setpointBar: 1.3,
              ),
          returnsNormally);
    });

    test('a plan on a 0/100 diluent does not throw', () {
      expect(
          () => _run(gases: const [
                DivePlanGas(
                    oxygenPercent: 0, heliumPercent: 100, isDiluent: true)
              ]),
          returnsNormally);
    });
  });
}
