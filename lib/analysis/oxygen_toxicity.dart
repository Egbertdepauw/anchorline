/// Oxygen exposure of a planned dive: the CNS clock and OTU. The one place
/// the planner gets them from, so its phases can't drift apart (#297).
/// Pure Dart.
library;

import 'dart:math' as math;

/// Below this ppO₂ (bar) neither the CNS clock nor OTU accumulate.
const double _kMinToxicPpo2Bar = 0.5;

/// Exponent of the OTU formula.
const double _kOtuExponent = 5.0 / 6.0;

/// NOAA single-exposure limits: (ppO₂ in bar, minutes). The plan it came in
/// with (docs/superpowers/plans/2026-05-20-dive-plan-tab.md) calls them "NOAA
/// single-exposure 24-h limits" and names no edition or page. Source not
/// recorded; see #516.
const List<(double, double)> _kNoaaSingleExposureLimits = [
  (0.5, 720), (0.6, 720), (0.7, 570), (0.8, 450), (0.9, 360),
  (1.0, 300), (1.1, 240), (1.2, 210), (1.3, 180), (1.4, 150),
  (1.5, 120), (1.6, 45),
];

/// The CNS limit (minutes) held above 1.6 bar, where the table ends: its
/// 1.6 bar value. Why it is held rather than lowered is not recorded; see
/// #516.
const double _kCnsLimitAboveTableMinutes = 45;

/// NOAA single-exposure CNS limit (minutes) at [ppo2Bar], interpolated
/// linearly between the published points. Null below 0.5 bar, where the CNS
/// clock doesn't run. Above 1.6 bar NOAA gives no limit;
/// [_kCnsLimitAboveTableMinutes] is used, which understates the exposure there.
double? cnsLimitMinutes(double ppo2Bar) {
  if (ppo2Bar < _kMinToxicPpo2Bar) return null;
  const points = _kNoaaSingleExposureLimits;
  for (var i = 0; i < points.length - 1; i++) {
    final (loPpo2, loLimit) = points[i];
    final (hiPpo2, hiLimit) = points[i + 1];
    if (ppo2Bar < hiPpo2) {
      final f = (ppo2Bar - loPpo2) / (hiPpo2 - loPpo2);
      return loLimit + (hiLimit - loLimit) * f;
    }
  }
  return _kCnsLimitAboveTableMinutes;
}

/// OTU per minute at [ppo2Bar]: ((ppO₂ − 0.5) / 0.5)^(5/6), 0 up to 0.5 bar.
double otuPerMinute(double ppo2Bar) => ppo2Bar <= _kMinToxicPpo2Bar
    ? 0
    : math
        .pow((ppo2Bar - _kMinToxicPpo2Bar) / _kMinToxicPpo2Bar, _kOtuExponent)
        .toDouble();

/// Running CNS and OTU totals over the legs of a dive.
class OxygenExposure {
  double _cnsPercent = 0;
  double _otu = 0;

  /// CNS clock, in percent of the NOAA single-exposure limit.
  double get cnsPercent => _cnsPercent;
  double get otu => _otu;

  /// Adds a leg of [seconds] breathed at [ppo2Bar] throughout.
  void addLeg({required double ppo2Bar, required int seconds}) {
    final minutes = seconds / 60.0;
    final limit = cnsLimitMinutes(ppo2Bar);
    if (limit != null) _cnsPercent += minutes / limit * 100.0;
    _otu += otuPerMinute(ppo2Bar) * minutes;
  }
}
