import 'dart:typed_data';

import 'package:ccrlogger/analysis/bailout/bailout_inputs.dart';
import 'package:ccrlogger/analysis/bailout/tank_recommender.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('bailoutTriggerIndex (#298)', () {
    test('picks the last sample within 5 m of max depth', () {
      final d = Float32List.fromList([0, 20, 40, 38, 30, 10, 0]);
      expect(bailoutTriggerIndex(d), 3);
    });

    test('ignores a surface sample inside the band', () {
      // Max depth 4 m: the band reaches the 0 m sample at the end.
      final d = Float32List.fromList([0, 3, 4, 2, 0]);
      expect(bailoutTriggerIndex(d), 3);
    });

    test('a dive that never leaves the surface falls back to 0', () {
      expect(bailoutTriggerIndex(Float32List.fromList([0, 0.5, 0])), 0);
    });
  });

  group('parseCarryGasMix (#298)', () {
    test('parses O2 and O2/He', () {
      expect(parseCarryGasMix('21')!.oxygenPercent, 21);
      final m = parseCarryGasMix('21/35')!;
      expect((m.oxygenPercent, m.heliumPercent), (21, 35));
    });

    test('rejects an unparsable helium part instead of reading air', () {
      expect(parseCarryGasMix('21/foo'), isNull);
      expect(parseCarryGasMix('21/'), isNull);
      expect(parseCarryGasMix('21/35/1'), isNull);
    });

    test('rejects impossible mixes', () {
      expect(parseCarryGasMix(''), isNull);
      expect(parseCarryGasMix('0'), isNull);
      expect(parseCarryGasMix('101'), isNull);
      expect(parseCarryGasMix('80/30'), isNull);
    });
  });

  test('a generic AL80 is never recommended above 207 bar (#298)', () {
    expect(kAl80.ratedPressureBar, 207);
    final r = recommend(volumeLitres: 2300, availableTanks: [kAl80]);
    // 2300 L / 11.1 L = 208 bar: over the stamp, so two tanks.
    expect(r!.count, 2);
    expect(r.minFillPressureBar, lessThanOrEqualTo(207));
  });

  group('maximum fill of aluminium cylinders (#380)', () {
    test('default 207 never fills aluminium above 207 bar', () {
      final tanks = aluminiumTanks();
      expect(tanks.map((t) => t.ratedPressureBar), everyElement(207));
      final r = recommend(volumeLitres: 2300, availableTanks: tanks);
      expect(r!.minFillPressureBar, lessThanOrEqualTo(207));
      expect(aluminiumFillNote(r), isNull);
    });

    test('232 lets a volume fit one AL80 at 220 bar, with the note', () {
      final r = recommend(
        volumeLitres: 2400,
        availableTanks: aluminiumTanks(maxFillBar: 232),
      );
      expect(r!.tank.name, 'AL80');
      expect(r.count, 1);
      expect(r.minFillPressureBar, 217);
      expect(aluminiumFillNote(r),
          'above the 207 bar stamped on most AL80s');
    });

    test('steel tanks never get the note', () {
      final r = recommend(
          volumeLitres: 1700, availableTanks: [kTank68L300]);
      expect(aluminiumFillNote(r!), isNull);
    });

    test('the limit is clamped to 207..232', () {
      expect(aluminiumTanks(maxFillBar: 300).first.ratedPressureBar, 232);
      expect(aluminiumTanks(maxFillBar: 100).first.ratedPressureBar, 207);
    });
  });
}
