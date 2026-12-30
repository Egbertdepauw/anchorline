// #292: an OC plan reports a gas breathed outside the ppO₂ limits, and its
// deco switches follow the deco ppO₂ limit.
import 'package:ccrlogger/analysis/bailout/tank_recommender.dart'
    show kAl40, kAl80;
import 'package:ccrlogger/analysis/planner/plan_result.dart';
import 'package:ccrlogger/analysis/planner/plan_runner.dart';
import 'package:ccrlogger/data/models/dive_plan.dart';
import 'package:flutter_test/flutter_test.dart';

PlanResult _run({
  required List<DivePlanGas> gases,
  required List<DivePlanSegment> segments,
  DivePlanMode mode = DivePlanMode.oc,
  double? decoPpo2Max,
}) =>
    runPlan(
      gases: gases,
      segments: segments,
      bailout: const [],
      mode: mode,
      gfLow: 30,
      gfHigh: 85,
      useVpmb: false,
      vpmbConservatism: 2,
      ascentRateMpm: 9,
      descentRateMpm: 18,
      bottomSetpoint: 1.3,
      transitSetpoint: 0.7,
      decoSetpoint: 1.4,
      lastStopDepthMeters: 3,
      availableTanks: const [kAl40, kAl80],
      decoPpo2Max: decoPpo2Max ?? 1.6,
    )!;

const _tx2135 =
    DivePlanGas(oxygenPercent: 21, heliumPercent: 35, isDiluent: false);
const _ean50 =
    DivePlanGas(oxygenPercent: 50, heliumPercent: 0, isDiluent: false);
const _o2 = DivePlanGas(oxygenPercent: 100, heliumPercent: 0, isDiluent: false);

void main() {
  test('100 % O₂ on a 12 m level is flagged at 2.2 bar', () {
    final r = _run(
      gases: const [_o2],
      segments: const [
        DivePlanSegment(depthMeters: 12, durationMinutes: 20, gasMixIndex: 0),
      ],
    );
    final w = r.ppo2Warnings.singleWhere((w) => !w.tooLow);
    expect(w.gas.oxygenPercent, 100);
    expect(w.depthMeters, 12);
    expect(w.ppo2, closeTo(2.2, 1e-9));
    expect(w.limit, 1.6);
  });

  test('a hypoxic bottom gas breathed from the surface is flagged', () {
    final r = _run(
      gases: const [
        DivePlanGas(oxygenPercent: 10, heliumPercent: 70, isDiluent: false),
      ],
      segments: const [
        DivePlanSegment(depthMeters: 60, durationMinutes: 10, gasMixIndex: 0),
      ],
    );
    final w = r.ppo2Warnings.singleWhere((w) => w.tooLow);
    expect(w.depthMeters, 0);
    expect(w.ppo2, closeTo(0.10, 1e-9));
  });

  test('the deco ppO₂ limit sets the OC switch depths', () {
    List<double> firstDepths(double limit) {
      final r = _run(
        gases: const [_tx2135, _ean50, _o2],
        segments: const [
          DivePlanSegment(
              depthMeters: 45, durationMinutes: 30, gasMixIndex: 0),
        ],
        decoPpo2Max: limit,
      );
      expect(r.ppo2Warnings, isEmpty);
      double first(int o2) => r.diveAscent
          .firstWhere((s) => s.gas.oxygenPercent == o2)
          .depthStartMeters;
      return [first(50), first(100)];
    }

    expect(firstDepths(1.6), [21, 6]);
    expect(firstDepths(1.4), [18, 3]);
  });

  test('a CC plan has no OC ppO₂ warnings for its diluent', () {
    final r = _run(
      mode: DivePlanMode.cc,
      gases: const [
        DivePlanGas(oxygenPercent: 10, heliumPercent: 70, isDiluent: true),
      ],
      segments: const [
        DivePlanSegment(
            depthMeters: 60, durationMinutes: 10, gasMixIndex: 0, setpoint: 1.3),
      ],
    );
    expect(r.ppo2Warnings, isEmpty);
  });

  // #290 reads the transit's rate phase from planDeco's legs. A gas's
  // hypoxic cut (4 m for Tx12/65) inside a transit with stops must not add
  // a hold or split the ladder there.
  test('a hypoxic cut inside a transit with stops adds no hold', () {
    final r = _run(
      gases: const [
        DivePlanGas(oxygenPercent: 12, heliumPercent: 65, isDiluent: false),
      ],
      segments: const [
        DivePlanSegment(depthMeters: 50, durationMinutes: 30, gasMixIndex: 0),
        DivePlanSegment(depthMeters: 3, durationMinutes: 5, gasMixIndex: 0),
      ],
    );
    final transitStops = r.profile
        .where((s) => s.isStop && s.depthStartMeters != 50)
        .where((s) => s.depthStartMeters != 3 || s.duration.inMinutes != 5)
        .toList();
    expect(transitStops, isNotEmpty);
    for (final s in transitStops) {
      expect(s.depthStartMeters % 3, 0, reason: '${s.depthStartMeters} m');
    }
    expect(
        r.profile.any((s) => s.depthStartMeters == 4 || s.depthEndMeters == 4),
        isFalse);
  });
}
