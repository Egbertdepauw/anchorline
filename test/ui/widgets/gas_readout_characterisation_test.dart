// The END, ppO₂ and density the widgets showed before their formulas moved to
// lib/analysis (#516). The expected values are the old widget formulas,
// copied as they were, and are compared bit for bit: a change here changes a
// number a diver sees. Since #524 every ppO₂ counts 1 bar at the surface.
import 'package:ccrlogger/analysis/bailout/mix_resolver.dart';
import 'package:ccrlogger/data/models/dive_plan.dart' show DivePlanGas;
import 'package:ccrlogger/ui/widgets/gas_safety_readout.dart';
import 'package:ccrlogger/ui/widgets/stop_ladder_table.dart';
import 'package:material_ui/material_ui.dart' show Color;
import 'package:flutter_test/flutter_test.dart';
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;

/// (O₂ %, He %): air, nitrox, O₂, normoxic and hypoxic trimix, heliox.
const _mixes = [
  (21, 0), (32, 0), (50, 0), (100, 0), //
  (35, 25), (21, 35), (18, 45), (10, 70), (20, 80),
];

/// null and 0 are open circuit; 0.1 is the highest value that still is.
const _setpoints = [null, 0.0, 0.1, 0.4, 0.7, 1.0, 1.2, 1.3, 1.6];

/// Every 0.3 m to 150 m, so stops and the depths between them are covered.
final _depths = [for (var i = 0; i <= 500; i++) i * 3 / 10.0];

/// The loop's O₂ and He fractions as `loopGasAt` gave them at 1.013 bar.
(double, double) _oldLoop(int o2, int he, double depth, double setpoint) {
  final loopO2 = (setpoint / (1.013 + depth / 10.0)).clamp(0.0, 1.0);
  final dilHe = he / 100.0;
  final dilInert = dilHe + (1.0 - o2 / 100.0 - dilHe);
  if (dilInert <= 0 || loopO2 >= 1.0) return (loopO2, 0.0);
  return (loopO2, (1.0 - loopO2) * (dilHe / dilInert));
}

double _oldLadderPpo2(int o2, double depth, double? setpoint) {
  final ambient = 1.0 + depth / 10.0;
  if (setpoint != null && setpoint > 0.1) {
    return setpoint > ambient ? ambient : setpoint;
  }
  return o2 / 100.0 * (1.0 + depth / 10.0);
}

(double, double) _oldLadderGas(int o2, int he, double depth, double? sp) =>
    sp != null && sp > 0.1
        ? _oldLoop(o2, he, depth, sp)
        : (o2 / 100.0, he / 100.0);

double _oldEnd(double depth, double fHe) {
  final end = (depth + 10) * (1.0 - fHe) - 10;
  return end < 0 ? 0 : end;
}

double _oldDensity(double fO2, double fHe, double depth) =>
    (fO2 * 1.314 + fHe * 0.166 + (1.0 - fO2 - fHe) * 1.2013) *
    (1.013 + depth / 10.0);

/// `resolveBottomMix`'s acceptance of a recorded diluent.
bool _oldAccepts(int o2, int he, double depth) =>
    o2 / 100.0 * ((depth + 10.0) / 10.0) <= (depth > 65 ? 1.5 : 1.6) &&
    (depth + 10.0) * (1.0 - he / 100.0) - 10.0 <= 39.0;

void main() {
  test('stop ladder: ppO₂, END and density, on open circuit and the loop', () {
    for (final (o2, he) in _mixes) {
      final gas =
          DiveGasMix(oxygenPercent: o2, heliumPercent: he, isDiluent: true);
      for (final sp in _setpoints) {
        for (final d in _depths) {
          final why = '$o2/$he at $d m, setpoint $sp';
          final (fO2, fHe) = _oldLadderGas(o2, he, d, sp);
          expect(StopLadderTable.ppo2At(gas, d, setpointBar: sp),
              _oldLadderPpo2(o2, d, sp),
              reason: why);
          expect(StopLadderTable.endAt(gas, d, setpointBar: sp),
              _oldEnd(d, fHe),
              reason: why);
          expect(StopLadderTable.densityAt(gas, d, setpointBar: sp),
              _oldDensity(fO2, fHe, d),
              reason: why);
        }
      }
    }
  });

  test('gas safety readout: ppO₂ and END, as values and as text', () {
    for (final (o2, he) in _mixes) {
      final gas =
          DivePlanGas(oxygenPercent: o2, heliumPercent: he, isDiluent: true);
      for (final d in _depths) {
        final why = '$o2/$he at $d m';
        final ppo2 = o2 / 100.0 * (1.0 + d / 10.0);
        final end = _oldEnd(d, he / 100.0);
        expect(ocPpo2At(gas, d), ppo2, reason: why);
        expect(endAt(gas, d), end, reason: why);
        expect(isGasSelectableAt(gas, d), ppo2 <= 1.61, reason: why);
        final readout =
            computeGasSafetyReadout(gas, d, idleColor: const Color(0xFF000000))!;
        expect(
            readout.text,
            contains('END ${end.toStringAsFixed(0)} m '
                '@ ${d.toStringAsFixed(0)} m · '
                'OC PPO₂ ${ppo2.toStringAsFixed(2)}'),
            reason: why);
        expect(readout.isUnsafe, ppo2 > 1.51, reason: why);
        expect(readout.isWarning, ppo2 <= 1.51 && (ppo2 > 1.1 || end > 30),
            reason: why);
      }
    }
  });

  test('bottom mix: the same diluents are accepted at the same depths', () {
    for (final (o2, he) in _mixes) {
      final gas =
          DiveGasMix(oxygenPercent: o2, heliumPercent: he, isDiluent: true);
      for (final d in _depths) {
        final got = resolveBottomMix(
            recordedDiluent: gas,
            maxDepthMeters: d,
            bailoutCapableDiluent: false);
        expect(identical(got, gas), _oldAccepts(o2, he, d),
            reason: '$o2/$he at $d m');
      }
    }
  });
}
