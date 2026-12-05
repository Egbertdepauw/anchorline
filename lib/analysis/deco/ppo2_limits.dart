/// The ppO₂ range an open-circuit gas is breathable in, for the planner and
/// the bailout (#292). Pure Dart.
///
/// Ambient pressure is 1 bar plus 1 bar per 10 m, the convention of
/// `mod.dart`, the standard switch table and the bailout mix resolver: O₂ at
/// 6 m is exactly 1.6 bar.
library;

import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;

import '../mod.dart' show kDepthFloorToleranceMeters, kMinBreathablePpo2;
import 'deco_step.dart';

export '../mod.dart' show kMinBreathablePpo2;

/// Default highest ppO₂ (bar) for an OC deco gas, and the hard ceiling for
/// any OC gas the planner checks. MultiDeco's default is the same.
const double kDecoPpo2MaxDefault = 1.6;

/// Lowest value the deco ppO₂ setting accepts.
const double kDecoPpo2MaxMin = 1.0;

/// Slack on every limit check, so a gas exactly at a limit (O₂ at 6 m and
/// 1.6 bar) isn't pushed out by floating-point noise.
const double _kPpo2Tolerance = 1e-9;

/// ppO₂ (bar) of [gas] breathed on open circuit at [depthMeters].
double ppo2AtDepth(DiveGasMix gas, double depthMeters) =>
    gas.oxygenPercent / 100.0 * (1.0 + depthMeters / 10.0);

/// True when [gas] is within [minPpo2]..[maxPpo2] at [depthMeters].
bool breathableAt(
  DiveGasMix gas,
  double depthMeters, {
  required double maxPpo2,
  double minPpo2 = kMinBreathablePpo2,
}) {
  final p = ppo2AtDepth(gas, depthMeters);
  return p <= maxPpo2 + _kPpo2Tolerance && p >= minPpo2 - _kPpo2Tolerance;
}

/// How far [gas] is outside the breathable range at [depthMeters], in bar;
/// 0 inside it.
double ppo2Excess(
  DiveGasMix gas,
  double depthMeters, {
  required double maxPpo2,
  double minPpo2 = kMinBreathablePpo2,
}) {
  final p = ppo2AtDepth(gas, depthMeters);
  if (p > maxPpo2 + _kPpo2Tolerance) return p - maxPpo2;
  if (p < minPpo2 - _kPpo2Tolerance) return minPpo2 - p;
  return 0;
}

/// The deepest 3 m stop depth at which [gas] is at or under [maxPpo2]; 0 when
/// none is (and for a gas without oxygen, which has no limit depth but is
/// never a deco gas).
double ppo2SwitchDepth(DiveGasMix gas, double maxPpo2) {
  if (gas.oxygenPercent <= 0) return 0;
  final mod = (maxPpo2 / (gas.oxygenPercent / 100.0) - 1.0) * 10.0;
  if (mod < 0) return 0;
  return ((mod + kDepthFloorToleranceMeters) / 3).floor() * 3.0;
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
    final high = ppo2AtDepth(l.gas, deep);
    if (max != null && high > max + _kPpo2Tolerance) {
      keep(Ppo2Warning(gas: l.gas, depthMeters: deep, ppo2: high, limit: max));
    }
    final low = ppo2AtDepth(l.gas, shallow);
    if (low < minPpo2 - _kPpo2Tolerance) {
      keep(Ppo2Warning(
          gas: l.gas, depthMeters: shallow, ppo2: low, limit: minPpo2));
    }
  }
  return worst.values.toList();
}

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
