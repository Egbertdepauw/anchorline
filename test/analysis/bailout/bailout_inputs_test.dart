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
}
