import 'package:ccrlogger/analysis/ambient_pressure.dart';
import 'package:ccrlogger/analysis/gas_density.dart';
import 'package:ccrlogger/analysis/loop_gas.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;

void main() {
  // Compared exactly: the helper replaced hand-written copies, and one bit of
  // difference would move the deco goldens (#516).
  test('ambient pressure is exactly the formula it replaced', () {
    expect(kStandardAtmosphereBar, 1.013);
    for (var i = 0; i <= 2000; i++) {
      final d = i / 10.0;
      expect(ambientPressureBar(d, surfacePressureBar: kStandardAtmosphereBar),
          1.013 + d / 10.0);
      expect(ambientPressureBar(d, surfacePressureBar: kPpo2TableSurfaceBar),
          1.0 + d / 10.0);
      // The mean depth of a leg used to be folded into one division.
      expect(
          ambientPressureBar((d + 3.3) / 2.0,
              surfacePressureBar: kStandardAtmosphereBar),
          1.013 + (d + 3.3) / 20.0);
    }
  });

  test('the inverse gives the depth back, and is negative above the surface',
      () {
    for (final surface in [0.8, kPpo2TableSurfaceBar, kStandardAtmosphereBar]) {
      for (final d in [0.0, 6.0, 40.0, 100.0]) {
        expect(
            depthMetersAtPressure(
                ambientPressureBar(d, surfacePressureBar: surface),
                surfacePressureBar: surface),
            closeTo(d, 1e-9));
      }
    }
    expect(depthMetersAtPressure(0.9, surfacePressureBar: 1.0),
        closeTo(-1, 1e-9));
  });

  test('density of one gas is exactly its 1 bar density times ambient', () {
    for (final (o2, he) in [(0.21, 0.0), (0.32, 0.0), (0.18, 0.45)]) {
      for (final d in [0.0, 12.3, 40.0, 60.0]) {
        expect(
            gasDensityAt(
                depthMeters: d,
                o2Fraction: o2,
                heFraction: he,
                surfacePressureBar: kStandardAtmosphereBar),
            mixDensityAt1Atm(o2, he) * (1.013 + d / 10.0));
      }
    }
  });

  group('loop gas of a logged sample', () {
    DiveGasMix mix(int o2, int he, {required bool dil}) =>
        DiveGasMix(oxygenPercent: o2, heliumPercent: he, isDiluent: dil);
    final diluent = mix(18, 45, dil: true);
    final deeper = mix(10, 70, dil: true);
    final bailout = mix(50, 0, dil: false);

    LoopGasFractions? at(DiveGasMix m, DiveGasMix? fallback, double ppo2) =>
        loopGasForSample(
          depthMeters: 40,
          ppo2Bar: ppo2,
          mix: m,
          fallbackDiluent: fallback,
          atmosphericPressureBar: kStandardAtmosphereBar,
        );
    double he(DiveGasMix dil) =>
        loopGasAt(depthMeters: 40, ppo2Bar: 1.2, diluent: dil).heFraction;

    test("the sample's own diluent wins over the fallback", () {
      expect(at(diluent, deeper, 1.2)!.heFraction, he(diluent));
    });
    test('a sample on a non-diluent uses the fallback diluent', () {
      expect(at(bailout, deeper, 1.2)!.heFraction, he(deeper));
    });
    test('no loop on open circuit or without a diluent', () {
      expect(at(diluent, deeper, 0), isNull);
      expect(at(diluent, deeper, double.nan), isNull);
      expect(at(bailout, null, 1.2), isNull);
    });
  });
}
