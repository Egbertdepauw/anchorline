/// The ppO₂ range an open-circuit gas is breathable in, for the planner and
/// the bailout (#292). Pure Dart.
///
/// Ambient pressure is 1 bar plus 1 bar per 10 m, the convention of
/// `mod.dart`, the standard switch table and the bailout mix resolver: O₂ at
/// 6 m is exactly 1.6 bar.
library;

import 'dart:math' show min;

import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;

import '../ambient_pressure.dart';
import '../mod.dart'
    show
        kDepthFloorToleranceMeters,
        kMinBreathablePpo2,
        minDepthMeters,
        modMeters;
import 'deco_step.dart';

export '../mod.dart' show kMinBreathablePpo2;

/// Default highest ppO₂ (bar) for an OC deco gas, and the hard ceiling for
/// any OC gas the planner checks. MultiDeco's default is the same.
const double kDecoPpo2MaxDefault = 1.6;

/// Lowest value the deco ppO₂ setting accepts.
const double kDecoPpo2MaxMin = 1.0;

/// Range (bar) of the diver's own maximum ppO₂ for the bottom bailout gas
/// (#541).
const double kBottomBailoutPpo2MaxMin = 1.0;
const double kBottomBailoutPpo2MaxMax = 1.6;

/// Slack on every limit check, so a gas exactly at a limit (O₂ at 6 m and
/// 1.6 bar) isn't pushed out by floating-point noise. Every check goes
/// through [overMax] and [belowFloor], so a switch and its warning always
/// agree.
const double _kPpo2Tolerance = 1e-9;

/// ppO₂ (bar) of [gas] breathed on open circuit at [depthMeters]. The plan
/// table shows this value too, so what it shows is what was checked.
double ppo2AtDepth(DiveGasMix gas, double depthMeters) =>
    gas.oxygenPercent /
    100.0 *
    ambientPressureBar(depthMeters, surfacePressureBar: kPpo2TableSurfaceBar);

/// How far over a maximum a gas may be and still count as within it. Dive
/// tables round ppO₂ to one decimal, so the standard switch of TX 35/25 at
/// 36 m (1.61 bar) counts as 1.6, as it did before #292 (#308).
const double kPpo2MaxAllowance = 0.01;

/// True when [gas] is above [maxPpo2] (plus [kPpo2MaxAllowance]) at
/// [depthMeters].
bool overMax(DiveGasMix gas, double depthMeters, double maxPpo2) =>
    ppo2AtDepth(gas, depthMeters) >
        maxPpo2 + kPpo2MaxAllowance + _kPpo2Tolerance;

/// True when [gas] is below the hypoxic floor [minPpo2] at [depthMeters].
bool belowFloor(DiveGasMix gas, double depthMeters,
        {double minPpo2 = kMinBreathablePpo2}) =>
    ppo2AtDepth(gas, depthMeters) < minPpo2 - _kPpo2Tolerance;

/// True when [gas] is within [minPpo2]..[maxPpo2] at [depthMeters].
bool breathableAt(
  DiveGasMix gas,
  double depthMeters, {
  required double maxPpo2,
  double minPpo2 = kMinBreathablePpo2,
}) =>
    !overMax(gas, depthMeters, maxPpo2) &&
    !belowFloor(gas, depthMeters, minPpo2: minPpo2);

/// The deepest 3 m stop depth at which [gas] is at or under [maxPpo2]; 0 when
/// none is (and for a gas without oxygen, which has no limit depth but is
/// never a deco gas). Decided by [overMax], like the warnings.
double ppo2SwitchDepth(DiveGasMix gas, double maxPpo2) {
  if (gas.oxygenPercent <= 0) return 0;
  final mod = modMeters(gas.oxygenPercent / 100.0, maxPpo2);
  if (mod < 0) return 0;
  var stops = ((mod + kDepthFloorToleranceMeters) / 3).floor() + 1;
  while (stops > 0 && overMax(gas, stops * 3.0, maxPpo2)) {
    stops--;
  }
  return stops * 3.0;
}

/// The highest ppO₂ [gas] may have on an ascent that starts on [bottomGas]:
/// [bottomPpo2Max] for that gas, [decoPpo2Max] for a gas switched to, and the
/// stricter of the two for the [bottomLimitedGases] (#541). The open-water and
/// the overhead ascent share it, so they place a gas at the same depth.
double ocGasMaxPpo2(
  DiveGasMix gas, {
  required DiveGasMix bottomGas,
  required double bottomPpo2Max,
  required double decoPpo2Max,
  Set<DiveGasMix> bottomLimitedGases = const {},
}) {
  if (gas == bottomGas) return bottomPpo2Max;
  return bottomLimitedGases.contains(gas)
      ? min(bottomPpo2Max, decoPpo2Max)
      : decoPpo2Max;
}

/// The shallowest whole metre at which [gas] is still at or above the
/// hypoxic floor; 0 when it is breathable at the surface. A gas without
/// oxygen has none either (it is never chosen).
double hypoxicDepth(DiveGasMix gas) {
  if (gas.oxygenPercent <= 0) return 0;
  final d = minDepthMeters(gas.oxygenPercent / 100.0);
  if (d <= 0) return 0;
  var m = (d - kDepthFloorToleranceMeters).ceil().toDouble();
  while (belowFloor(gas, m)) {
    m++;
  }
  return m;
}

/// A gas breathed outside the breathable ppO₂ range at a depth (#305,
/// #292): above [limit] when [tooLow] is false, below the hypoxic floor
/// [limit] when it is true.
class Ppo2Warning {
  final DiveGasMix gas;
  final double depthMeters;
  final double ppo2;

  /// The limit it breaks: a maximum, or the hypoxic floor when [tooLow].
  final double limit;

  const Ppo2Warning({
    required this.gas,
    required this.depthMeters,
    required this.ppo2,
    required this.limit,
  });

  /// True for a gas below the hypoxic floor.
  bool get tooLow => ppo2 < limit;
}

/// One leg the diver breathes: [gas] from [fromMeters] to [toMeters].
typedef Ppo2Leg = ({DiveGasMix gas, double fromMeters, double toMeters});

/// The legs in [legs] whose gas is above its maximum at the leg's deepest
/// point or below [minPpo2] at its shallowest. [maxPpo2For] gives each
/// gas's maximum; null skips the maximum for that gas. At most one warning
/// per gas and direction: the worst.
List<Ppo2Warning> legPpo2Warnings(
  Iterable<Ppo2Leg> legs, {
  required double? Function(DiveGasMix gas) maxPpo2For,
  double minPpo2 = kMinBreathablePpo2,
}) {
  final worst = <(DiveGasMix, bool), Ppo2Warning>{};
  void keep(Ppo2Warning w) {
    final key = (w.gas, w.tooLow);
    final prev = worst[key];
    if (prev == null ||
        (w.ppo2 - w.limit).abs() > (prev.ppo2 - prev.limit).abs()) {
      worst[key] = w;
    }
  }

  for (final l in legs) {
    final deep = l.fromMeters > l.toMeters ? l.fromMeters : l.toMeters;
    final shallow = l.fromMeters > l.toMeters ? l.toMeters : l.fromMeters;
    final max = maxPpo2For(l.gas);
    if (max != null && overMax(l.gas, deep, max)) {
      keep(Ppo2Warning(
          gas: l.gas,
          depthMeters: deep,
          ppo2: ppo2AtDepth(l.gas, deep),
          limit: max));
    }
    if (belowFloor(l.gas, shallow, minPpo2: minPpo2)) {
      keep(Ppo2Warning(
          gas: l.gas,
          depthMeters: shallow,
          ppo2: ppo2AtDepth(l.gas, shallow),
          limit: minPpo2));
    }
  }
  return worst.values.toList();
}

/// How bad [warnings] are together: the summed distance past each limit,
/// in bar. 0 for none.
double ppo2Severity(Iterable<Ppo2Warning> warnings) =>
    warnings.fold(0.0, (sum, w) => sum + (w.ppo2 - w.limit).abs());

/// [legPpo2Warnings] over the steps of an OC ascent from `planDeco`.
List<Ppo2Warning> decoStepPpo2Warnings(
  Iterable<DecoStep> steps, {
  required double? Function(DiveGasMix gas) maxPpo2For,
  double minPpo2 = kMinBreathablePpo2,
}) =>
    legPpo2Warnings(
      steps.map((s) => (
            gas: s.gas,
            fromMeters: s.depthStartMeters,
            toMeters: s.depthEndMeters,
          )),
      maxPpo2For: maxPpo2For,
      minPpo2: minPpo2,
    );
