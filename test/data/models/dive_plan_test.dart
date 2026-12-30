import 'package:ccrlogger/data/models/dive_plan.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('DivePlanGas JSON round-trip', () {
    const g = DivePlanGas(
        oxygenPercent: 21, heliumPercent: 35, isDiluent: true);
    final j = g.toJson();
    expect(DivePlanGas.fromJson(j), g);
  });

  test('DivePlanSegment JSON round-trip (CC with setpoint)', () {
    const s = DivePlanSegment(
      depthMeters: 50,
      durationMinutes: 20,
      gasMixIndex: 0,
      setpoint: 1.3,
    );
    expect(DivePlanSegment.fromJson(s.toJson()), s);
  });

  test('DivePlanSegment JSON round-trip (no setpoint)', () {
    const s = DivePlanSegment(
        depthMeters: 50, durationMinutes: 0, gasMixIndex: 1);
    expect(DivePlanSegment.fromJson(s.toJson()).setpoint, isNull);
  });

  test('DivePlanBailoutBottle JSON round-trip', () {
    const b = DivePlanBailoutBottle(
      gasMixIndex: 0,
      waterCapacityL: 5.7,
      fillPressureBar: 200,
    );
    expect(DivePlanBailoutBottle.fromJson(b.toJson()), b);
  });

  group('DivePlanSettings overhead', () {
    test('defaults: off, factor 1.0, and old JSON loads with them', () {
      const d = DivePlanSettings();
      expect(d.overhead, isFalse);
      expect(d.exitTimeFactor, 1.0);
      final old = DivePlanSettings.fromJson({'gfLo': 30, 'gfHi': 70});
      expect(old.overhead, isFalse);
      expect(old.exitTimeFactor, 1.0);
      expect(old, const DivePlanSettings(gfLow: 30, gfHigh: 70));
    });

    test('defaults are not written to JSON', () {
      expect(const DivePlanSettings().toJson(), isEmpty);
    });

    test('JSON round-trip keeps the switch and the factor', () {
      const s = DivePlanSettings(overhead: true, exitTimeFactor: 1.5);
      final back = DivePlanSettings.fromJson(s.toJson());
      expect(back.overhead, isTrue);
      expect(back.exitTimeFactor, 1.5);
      expect(back, s);
      expect(back.hashCode, s.hashCode);
    });

    test('the factor is clamped to 0.5-2.0, also from JSON', () {
      expect(const DivePlanSettings(exitTimeFactor: 0.1).exitTimeFactor, 0.5);
      expect(const DivePlanSettings(exitTimeFactor: 9).exitTimeFactor, 2.0);
      expect(DivePlanSettings.fromJson({'exitF': 5}).exitTimeFactor, 2.0);
      expect(
        const DivePlanSettings().copyWith(exitTimeFactor: 0.0).exitTimeFactor,
        0.5,
      );
    });

    test('== and hashCode tell settings apart', () {
      expect(const DivePlanSettings(overhead: true),
          isNot(const DivePlanSettings()));
      expect(const DivePlanSettings(exitTimeFactor: 1.2),
          isNot(const DivePlanSettings()));
    });
  });

  test('DivePlanSettings JSON round-trip with sparse fields', () {
    const s = DivePlanSettings(gfLow: 30, useVpmb: true);
    final json = s.toJson();
    final back = DivePlanSettings.fromJson(json);
    expect(back.gfLow, 30);
    expect(back.useVpmb, true);
    expect(back.gfHigh, isNull);
  });

  // Plans stored by builds up to 1.3 can hold 'asc', a single ascent rate
  // the planner never used (#534). They still have to load.
  test('a stored plan with the old ascent rate key loads and drops it', () {
    final plan = decodeSettings('{"gfLo":30,"asc":6,"des":20}');
    expect(plan, const DivePlanSettings(gfLow: 30, descentRateMpm: 20));
    expect(plan!.toJson(), {'gfLo': 30, 'des': 20});
  });

  test('encodeGases / decodeGases handle empty + multi-mix lists', () {
    expect(decodeGases(encodeGases(const [])), isEmpty);
    const gases = [
      DivePlanGas(oxygenPercent: 21, heliumPercent: 35, isDiluent: true),
      DivePlanGas(oxygenPercent: 50, heliumPercent: 0, isDiluent: false),
    ];
    expect(decodeGases(encodeGases(gases)), gases);
  });
}
