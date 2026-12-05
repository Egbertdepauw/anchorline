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
  DiveGasMix? startGas,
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
      startGas: startGas,
    );

/// Warnings with the bottom gas [bottom] held to 1.6 and the rest to
/// [limit], as the plan and the bailout check them.
List<Ppo2Warning> _warnings(
        List<DecoStep> steps, DiveGasMix bottom, double limit) =>
    decoStepPpo2Warnings(steps,
        maxPpo2For: (g) => g == bottom ? kDecoPpo2MaxDefault : limit);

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

    test('TX 35/25 keeps its standard 36 m switch (1.61 bar rounds to 1.6)',
        () {
      final steps = _plan(depth: 60, gases: const [_tx1555, _tx3525]);
      expect(_firstDepthOn(steps, _tx3525), 36);
    });

    test('a table depth above the limit moves up a stop: TX 35/25 at 1.5 '
        'switches at 33 m (1.51 bar)', () {
      final steps = _plan(
          depth: 60, gases: const [_tx1555, _tx3525], decoPpo2Max: 1.5);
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

  group('review findings on PR #401', () {
    const ean32 =
        DiveGasMix(oxygenPercent: 32, heliumPercent: 0, isDiluent: false);
    const tx4_50 =
        DiveGasMix(oxygenPercent: 4, heliumPercent: 50, isDiluent: false);
    const tx13_65 =
        DiveGasMix(oxygenPercent: 13, heliumPercent: 65, isDiluent: false);
    const tx8_65 =
        DiveGasMix(oxygenPercent: 8, heliumPercent: 65, isDiluent: false);

    test('a breathable bottom gas is never left for a hypoxic one', () {
      // EAN32 at 25 m is 1.12 bar: over the 1.0 deco limit but fine as the
      // bottom gas. Tx4/50 is 0.14 bar there.
      final steps = _plan(
          depth: 25,
          gases: const [ean32, tx4_50],
          decoPpo2Max: 1.0,
          startGas: ean32);
      expect(steps.any((s) => s.gas == tx4_50), isFalse);
      expect(_warnings(steps, ean32, 1.0), isEmpty);
    });

    test('a gas hypoxic below the last stop is switched on the way up', () {
      // Tx13/65 is 0.13 bar at the surface; O₂ at 3 m is 1.3 bar.
      final steps = _plan(
          depth: 50,
          gases: const [tx13_65, _o2],
          decoPpo2Max: 1.3,
          lastStop: 6);
      expect(steps.last.gas, _o2);
      expect(_firstDepthOn(steps, _o2), 3);
      expect(_warnings(steps, tx13_65, 1.3), isEmpty);
    });

    test('the hypoxic floor is checked at the shallow end of a leg', () {
      // Tx8/65 is 0.16 bar at 10 m and 0.152 at 9 m; EAN50 is 1.0 bar at
      // 10 m.
      final steps = _plan(
          depth: 40, gases: const [tx8_65, _ean50], decoPpo2Max: 1.0);
      expect(_warnings(steps, tx8_65, 1.0), isEmpty);
      for (final s in steps.where((s) => s.gas == tx8_65)) {
        expect(s.depthEndMeters, greaterThanOrEqualTo(10));
      }
    });

    test('a gas at its floor on the departure stop is left there', () {
      // Tx10/65 is exactly 0.16 bar at the 6 m last stop and 0.13 at 3 m;
      // Tx90/10 is 1.44 bar at 6 m.
      const tx10_65 =
          DiveGasMix(oxygenPercent: 10, heliumPercent: 65, isDiluent: false);
      const tx90_10 =
          DiveGasMix(oxygenPercent: 90, heliumPercent: 10, isDiluent: false);
      final steps = _plan(
          depth: 50, gases: const [tx10_65, tx90_10], lastStop: 6);
      expect(_warnings(steps, tx10_65, 1.6), isEmpty);
      for (final s in steps.where((s) => s.gas == tx10_65)) {
        expect(s.depthEndMeters, greaterThanOrEqualTo(6));
      }
      expect(steps.last.gas, tx90_10);
    });

    test('switch depth and warning agree on a limit just under a stop', () {
      // 1.58999995 bar: O₂ at 6 m (1.6) is over it, allowance included, in
      // both places.
      expect(ppo2SwitchDepth(_o2, 1.58999995), 3);
      expect(breathableAt(_o2, 6, maxPpo2: 1.58999995), isFalse);
      expect(ppo2SwitchDepth(_tx3525, 1.6), 36);
      expect(breathableAt(_tx3525, 36, maxPpo2: 1.6), isTrue);
      expect(ppo2SwitchDepth(_o2, 1.6), 6);
      expect(breathableAt(_o2, 6, maxPpo2: 1.6), isTrue);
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
      expect(ppo2SwitchDepth(_tx3525, 1.6), 36);
      expect(ppo2SwitchDepth(_tx3525, 1.5), 33);
    });
  });
}
