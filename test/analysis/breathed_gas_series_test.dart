import 'dart:typed_data';

import 'package:ccrlogger/analysis/breathed_gas_series.dart';
import 'package:ccrlogger/analysis/end.dart';
import 'package:ccrlogger/analysis/gas_density.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;
import 'package:subsurface_core/data/models/sample_set.dart';

/// One sample at 55.3 m on a 22/41 diluent, measured loop PPO₂ 1.4 bar. The
/// setpoint is deliberately 0.7: the series must not read it.
SampleSet _oneSample() => SampleSet(
      diveId: 'altitude',
      sampleCount: 1,
      sampleIntervalMs: 10000,
      depthMeters: Float32List.fromList([55.3]),
      temperatureCelsius: Float32List(1),
      ppo2Bar: Float32List.fromList([1.4]),
      cellMv0: Float32List(1),
      cellMv1: Float32List(1),
      cellMv2: Float32List(1),
      setpointBar: Float32List.fromList([0.7]),
      cns: Float32List(1),
      decoStopDepthMeters: Float32List(1),
      decoTimeSeconds: Int32List(1),
      ttsSeconds: Int32List(1),
      gasMixIndex: Uint8List(1),
      statusFlags: Uint8List(1),
    );

BreathedGasSeries _seriesAt(int recordedMbar, {bool isCcr = true}) =>
    BreathedGasSeries(
      samples: _oneSample(),
      gasMixes: [
        DiveGasMix(oxygenPercent: 22, heliumPercent: 41, isDiluent: true),
      ],
      isCcr: isCcr,
      endCountsOxygen: true,
      surfacePressureMbar: effectiveSurfacePressureMbar(recordedMbar),
    );

void main() {
  group('effectiveSurfacePressureMbar', () {
    test('keeps a plausible recorded pressure', () {
      expect(effectiveSurfacePressureMbar(850), 850);
      expect(effectiveSurfacePressureMbar(500), 500);
    });
    test('falls back to the standard atmosphere when missing or too low', () {
      expect(effectiveSurfacePressureMbar(0), 1013);
      expect(effectiveSurfacePressureMbar(499), 1013);
    });
  });

  group('BreathedGasSeries on a CCR dive', () {
    test('recorded at 850 mbar', () {
      // pAmb   = 0.850 + 5.53 = 6.380 bar
      // loopO2 = 1.4 / 6.380 = 0.21944, inert = 0.78056
      // loopHe = 0.78056 × 0.41 / 0.78 = 0.41029
      // loopN2 = 0.78056 × 0.37 / 0.78 = 0.37027
      // density at 1 ATA = 0.21944 × 1.314 + 0.41029 × 0.166
      //                  + 0.37027 × 1.2013 = 0.80126 g/L
      // density = 0.80126 × 6.380 = 5.112 g/L
      // END = 65.3 × (1 − 0.41029) − 10 = 28.508 m
      final s = _seriesAt(850);
      expect(s.density[0], closeTo(5.112, 0.002));
      expect(s.end[0], closeTo(28.508, 0.005));
    });

    test('without a recorded pressure gives the 1013 mbar values', () {
      // pAmb   = 1.013 + 5.53 = 6.543 bar
      // loopO2 = 1.4 / 6.543 = 0.21397, inert = 0.78603
      // loopHe = 0.41317, loopN2 = 0.37286
      // density = 0.79767 × 6.543 = 5.219 g/L
      // END = 65.3 × (1 − 0.41317) − 10 = 28.320 m
      final missing = _seriesAt(0);
      expect(missing.density[0], closeTo(5.219, 0.002));
      expect(missing.end[0], closeTo(28.320, 0.005));
    });
  });

  test('an OC dive ignores the PPO₂ trace and breathes the static mix', () {
    final s = _seriesAt(850, isCcr: false);
    // 1 ATA 22/41: 0.22 × 1.314 + 0.41 × 0.166 + 0.37 × 1.2013 = 0.80162
    // density = 0.80162 × 6.380 = 5.114 g/L; END = 65.3 × 0.59 − 10 = 28.527
    expect(s.density[0], closeTo(mixDensityAt1Atm(0.22, 0.41) * 6.38, 0.001));
    expect(
        s.end[0],
        closeTo(
            endMeters(
                depthMeters: 55.3,
                o2Fraction: 0.22,
                heFraction: 0.41,
                countsOxygen: true),
            0.001));
  });
}
