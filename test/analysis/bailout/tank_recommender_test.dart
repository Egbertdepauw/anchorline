import 'package:ccrlogger/analysis/bailout/tank_recommender.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('500 L → AL40 (88 bar)', () {
    final r = recommend(
      volumeLitres: 500,
      availableTanks: [kAl40, kAl80],
    );
    expect(r, isNotNull);
    expect(r!.tank.name, 'AL40');
    expect(r.minFillPressureBar, closeTo(88, 1));
  });

  test('1465 L → AL80 (132 bar)', () {
    final r = recommend(
      volumeLitres: 1465,
      availableTanks: [kAl40, kAl80],
    );
    expect(r, isNotNull);
    expect(r!.tank.name, 'AL80');
    expect(r.minFillPressureBar, closeTo(132, 1));
  });

  test('4000 L without 12L/300 → multi-tank recommendation', () {
    // No single tank in the list can hold 4000 L. Fall back to 2 of the
    // largest (AL80 = 11.1 L × 232 bar = 2575 L). 4000 L / 2 = 2000 L per
    // tank → 2000/11.1 = ceil(180.18) = 181 bar per tank.
    final r = recommend(
      volumeLitres: 4000,
      availableTanks: [kAl40, kAl80, kTank68L300],
    );
    expect(r, isNotNull);
    expect(r!.count, 2);
    // AL80 and 6.8L/300 both need two; AL80 holds more (181 vs 295 bar).
    // This expected 6.8L/300, the last tank in the list, before #298.
    expect(r.tank.name, 'AL80');
    expect(r.minFillPressureBar, 181);
  });

  test('4000 L with 12L/300 → 2× 12L/300 multi-tank', () {
    // 4000 L > 1× 12L/300 capacity (3600 L). Fall back to 2× 12L/300,
    // each filled to ceil(4000/2/12) = 167 bar.
    final r = recommend(
      volumeLitres: 4000,
      availableTanks: [kAl40, kAl80, kTank68L300, kTank12L300],
    );
    expect(r, isNotNull);
    expect(r!.count, 2);
    expect(r.tank.name, '12L/300');
    expect(r.minFillPressureBar, 167);
  });

  test('3500 L → 12L/300 (~292 bar)', () {
    final r = recommend(
      volumeLitres: 3500,
      availableTanks: [kAl40, kAl80, kTank68L300, kTank12L300],
    );
    expect(r, isNotNull);
    expect(r!.tank.name, '12L/300');
  });

  test('empty available list → null', () {
    final r = recommend(volumeLitres: 100, availableTanks: []);
    expect(r, isNull);
  });

  // #298: the planner passes [AL40, AL50, AL80, 6.8L/300], not sorted.
  test('picks the smallest fitting tank whatever the list order', () {
    final r = recommend(
      volumeLitres: 1700,
      availableTanks: [kAl40, kAl50, kAl80, kTank68L300],
    );
    expect(r!.tank.name, '6.8L/300');
    expect(r.count, 1);
    expect(r.minFillPressureBar, 250);
  });

  test('uses the fewest tanks when none fits alone, whatever the order', () {
    final r = recommend(
      volumeLitres: 4500,
      availableTanks: [kAl40, kAl50, kAl80, kTank68L300],
    );
    // 2 × AL80 (2 × 2575 L) beats 3 × 6.8L/300.
    expect(r!.tank.name, 'AL80');
    expect(r.count, 2);
  });

  group('reserve (#298)', () {
    test('usableGasLitres counts the fill above the reserve only', () {
      expect(usableGasLitres(waterCapacityL: 11.1, fillBar: 200),
          closeTo(2220, 1e-9));
      expect(
          usableGasLitres(waterCapacityL: 11.1, fillBar: 200, reserveBar: 30),
          closeTo(11.1 * 170, 1e-9));
      expect(
          usableGasLitres(waterCapacityL: 11.1, fillBar: 20, reserveBar: 30),
          0);
    });

    test('reserve 0 changes nothing', () {
      final a = recommend(volumeLitres: 1100, availableTanks: [kAl40, kAl80]);
      final b = recommend(
          volumeLitres: 1100, availableTanks: [kAl40, kAl80], reserveBar: 0);
      expect(b!.tank.name, a!.tank.name);
      expect(b.minFillPressureBar, a.minFillPressureBar);
      expect(b.count, a.count);
    });

    test('the minimum fill is the volume plus the reserve', () {
      final r = recommend(
          volumeLitres: 500, availableTanks: [kAl40, kAl80], reserveBar: 30);
      expect(r!.tank.name, 'AL40');
      expect(r.minFillPressureBar, 88 + 30);
    });

    test('a tank fits only if volume plus reserve is within its rating', () {
      // 1100 L is 193 bar in an AL40 (207 bar): fits with no reserve.
      final none =
          recommend(volumeLitres: 1100, availableTanks: [kAl40, kAl80]);
      expect(none!.tank.name, 'AL40');
      // With 30 bar kept it needs 223 bar, so the AL80 (100 + 30 bar).
      final r = recommend(
          volumeLitres: 1100, availableTanks: [kAl40, kAl80], reserveBar: 30);
      expect(r!.tank.name, 'AL80');
      expect(r.minFillPressureBar, 130);
    });

    test('several tanks: each keeps the reserve', () {
      // An AL80 gives 11.1 * (207 - 30) = 1964.7 L usable: 4000 L is 3 tanks.
      final r = recommend(
          volumeLitres: 4000, availableTanks: [kAl80], reserveBar: 30);
      expect(r!.count, 3);
      expect(r.minFillPressureBar, (4000 / 3 / 11.1).ceil() + 30);
    });

    test('no tank rated above the reserve gives no recommendation', () {
      expect(
          recommend(
              volumeLitres: 100, availableTanks: [kAl40], reserveBar: 207),
          isNull);
    });
  });
}
