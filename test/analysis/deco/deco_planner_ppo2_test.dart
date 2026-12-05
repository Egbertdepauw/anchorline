// #292: the deco planner keeps every OC gas inside the ppO₂ limits. The
// standard switch depths are preferences inside the deco limit, and a gas
// below the hypoxic floor is not breathable.
import 'package:ccrlogger/analysis/deco/deco_planner.dart';
import 'package:ccrlogger/analysis/deco/deco_step.dart';
import 'package:ccrlogger/analysis/deco/ppo2_limits.dart';
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;
import 'package:flutter_test/flutter_test.dart';

const _tx2135 =
    DiveGasMix(oxygenPercent: 21, heliumPercent: 35, isDiluent: false);
const _tx1555 =
    DiveGasMix(oxygenPercent: 15, heliumPercent: 55, isDiluent: false);
const _tx3525 =
    DiveGasMix(oxygenPercent: 35, heliumPercent: 25, isDiluent: false);
const _tx1065 =
    DiveGasMix(oxygenPercent: 10, heliumPercent: 65, isDiluent: false);
const _ean50 = DiveGasMix(oxygenPercent: 50, heliumPercent: 0, isDiluent: false);
const _o2 = DiveGasMix(oxygenPercent: 100, heliumPercent: 0, isDiluent: false);

List<double> _loadedN2() => List<double>.filled(16, 3.5);
List<double> _loadedHe() => List<double>.filled(16, 0.5);

List<DecoStep> _plan({
  required double depth,
  required List<DiveGasMix> gases,
  double? decoPpo2Max,
  double lastStop = 3,
  double setpoint = 0,
}) =>
    planDeco(
      initialN2Bar: _loadedN2(),
      initialHeBar: _loadedHe(),
      triggerDepthMeters: depth,
      gases: gases,
      gfLow: 50,
      gfHigh: 80,
      ascentRateFastMPerMin: 9,
      ascentRateSlowMPerMin: 9,
      lastStopDepthMeters: lastStop,
      setpointBar: setpoint,
      decoPpo2MaxBar: decoPpo2Max ?? kDecoPpo2MaxDefault,
    );

/// Depth of the first step breathed on [gas].
double _firstDepthOn(List<DecoStep> steps, DiveGasMix gas) =>
    steps.firstWhere((s) => s.gas == gas).depthStartMeters;

void main() {
  group('planDeco keeps OC deco gases inside the deco ppO₂ limit', () {
    test('at 1.4 bar EAN50 starts at 18 m and O₂ at 3 m, not 21 m and 6 m',
        () {
      final steps =
          _plan(depth: 45, gases: const [_tx2135, _ean50, _o2], decoPpo2Max: 1.4);
      expect(_firstDepthOn(steps, _ean50), 18);
      expect(_firstDepthOn(steps, _o2), 3);
      for (final s in steps) {
        expect(ppo2AtDepth(s.gas, s.depthStartMeters),
            lessThanOrEqualTo(1.4 + 1e-9),
            reason: '${s.gas.oxygenPercent}% at ${s.depthStartMeters} m');
      }
    });

    test('at the 1.6 bar default the standard depths stay: EAN50 at 21 m, '
        'O₂ at 6 m', () {
      final steps = _plan(depth: 45, gases: const [_tx2135, _ean50, _o2]);
      expect(_firstDepthOn(steps, _ean50), 21);
      expect(_firstDepthOn(steps, _o2), 6);
    });

    test('a table depth above the limit moves up a stop: TX 35/25 at 33 m '
        '(1.51 bar), not 36 m (1.61 bar)', () {
      final steps = _plan(depth: 60, gases: const [_tx1555, _tx3525]);
      expect(_firstDepthOn(steps, _tx3525), 33);
    });

    test('a last stop deeper than the O₂ switch keeps EAN50 to the surface',
        () {
      final steps = _plan(
          depth: 45,
          gases: const [_tx2135, _ean50, _o2],
          decoPpo2Max: 1.4,
          lastStop: 6);
      expect(steps.any((s) => s.gas == _o2), isFalse);
    });

    test('CCR deco is not changed by the OC limit', () {
      // On the loop the diluent is not breathed at its own ppO₂.
      final steps = _plan(
          depth: 45, gases: const [_tx2135], decoPpo2Max: 1.2, setpoint: 1.3);
      expect(steps.every((s) => s.gas == _tx2135), isTrue);
    });
  });

  group('ppO₂ warnings on the steps the diver breathes', () {
    test('a hypoxic gas surfaced on is flagged at 0 m', () {
      final steps = _plan(depth: 50, gases: const [_tx1065]);
      final w = decoStepPpo2Warnings(steps,
          maxPpo2For: (_) => kDecoPpo2MaxDefault);
      final low = w.singleWhere((w) => w.tooLow);
      expect(low.gas, _tx1065);
      expect(low.depthMeters, 0);
      expect(low.ppo2, closeTo(0.10, 1e-9));
      expect(low.limit, kMinBreathablePpo2);
    });

    test('a fallback gas above the limit is flagged at its deepest point', () {
      // At 150 m no gas is under 1.6 bar; 15/55 is the least bad.
      final steps = _plan(depth: 150, gases: const [_tx1555, _ean50]);
      expect(steps.first.gas, _tx1555);
      final w = decoStepPpo2Warnings(steps,
          maxPpo2For: (_) => kDecoPpo2MaxDefault);
      final high = w.singleWhere((w) => !w.tooLow);
      expect(high.depthMeters, 150);
      expect(high.ppo2, closeTo(2.40, 1e-9));
    });

    test('a plan inside the limits has none', () {
      final steps = _plan(depth: 45, gases: const [_tx2135, _ean50, _o2]);
      expect(
          decoStepPpo2Warnings(steps, maxPpo2For: (_) => kDecoPpo2MaxDefault),
          isEmpty);
    });
  });

  group('ppo2SwitchDepth', () {
    test('is the deepest 3 m stop inside the limit', () {
      expect(ppo2SwitchDepth(_ean50, 1.6), 21);
      expect(ppo2SwitchDepth(_ean50, 1.4), 18);
      expect(ppo2SwitchDepth(_o2, 1.6), 6);
      expect(ppo2SwitchDepth(_o2, 1.4), 3);
      expect(ppo2SwitchDepth(_tx3525, 1.6), 33);
    });
  });
}
