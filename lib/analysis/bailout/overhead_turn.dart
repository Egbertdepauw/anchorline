import 'dart:math' as math;
import 'dart:typed_data';

/// Where an overhead dive turned, found from its depth profile (#417, spec
/// section 2.3).
class OverheadTurn {
  const OverheadTurn({
    required this.sampleIndex,
    required this.seconds,
    required this.depthMeters,
    required this.meanDifferenceMeters,
    this.isEstimate = false,
  });

  /// Index into the original depth column.
  final int sampleIndex;

  /// Time of that sample from the start of the column.
  final int seconds;
  final double depthMeters;

  /// DTW cost per step between the way in (reversed) and the way out. Lower
  /// is a better mirror.
  final double meanDifferenceMeters;

  /// The profile doesn't show where the diver turned, so this is the middle
  /// of the stretch where they may have (#426, #433).
  final bool isEstimate;
}

const _gridSeconds = 30;
// Two minutes at the grid step, kept clear at both ends.
const _edgeGridPoints = 4;
const _minDiveSeconds = 6 * 60;
const _maxMeanDifferenceMeters = 3.0;
const _snapGapSeconds = 180;

// Moments within this much of the best mirror are as good as the best one.
// On the five real cave dives they span 5 to 9 % of the time in and out; in
// a flat passage nearly all of it, and then the profile doesn't show the
// turn. Deco after the way out doesn't count, or a long stop would hide a
// flat passage (#433).
const _tieMeters = 0.1;
const _maxTieShare = 0.15;

/// Finds the turn: the moment after which the profile best mirrors the one
/// before it. Returns null for a dive under 6 minutes.
///
/// The turn is never put before the middle of the moments that mirror
/// equally well. Picking the first of them would leave out part of a flat
/// passage, and with it the gas for that part (#426, #433).
///
/// When those moments are far apart, as in a flat passage, the middle is an
/// estimate ([OverheadTurn.isEstimate]). When even the best candidate
/// differs by 3 m or more on average, the estimate is the halfway point of
/// the dive.
///
/// A surface gap is a sample at depth <= 0 with a NaN setpoint, the way
/// `replayInertPressures` recognises it. On a merged dive these are the dry
/// rooms between segments; a turn inside one moves to the last underwater
/// sample before it, where a bailout on the way out would start.
OverheadTurn? findOverheadTurn({
  required Float32List depthMeters,
  required Float32List setpointBar,
  required int sampleIntervalMs,
}) {
  final count = depthMeters.length;
  if (count == 0 || sampleIntervalMs <= 0) return null;
  if (count * sampleIntervalMs < _minDiveSeconds * 1000) return null;

  final stepMs = _gridSeconds * 1000;
  final n = ((count - 1) * sampleIntervalMs) ~/ stepMs + 1;
  if (n < 2 * _edgeGridPoints + 1) return null;

  int sampleAt(int k) => (k * stepMs) ~/ sampleIntervalMs;
  final p = Float64List(n);
  for (var k = 0; k < n; k++) {
    p[k] = depthMeters[sampleAt(k)];
  }

  final costs = Float64List(n)..fillRange(0, n, double.infinity);
  var bestT = _edgeGridPoints;
  final rowA = Float64List(n + 1);
  final rowB = Float64List(n + 1);
  for (var t = _edgeGridPoints; t < n - _edgeGridPoints; t++) {
    costs[t] = _dtw(p, t, rowA, rowB);
    if (costs[t] < costs[bestT]) bestT = t;
  }
  final best = costs[bestT];
  final firstTie = costs.indexWhere((c) => c <= best + _tieMeters);
  final lastTie = costs.lastIndexWhere((c) => c <= best + _tieMeters);

  final firstWet = depthMeters.indexWhere((d) => d > 0);
  if (firstWet < 0) return null;
  final lastWet = depthMeters.lastIndexWhere((d) => d > 0);
  final diveMs = (lastWet - firstWet) * sampleIntervalMs;
  final middle = (sampleAt(firstTie) + sampleAt(lastTie)) ~/ 2;
  // The time in and out is twice the time to the turn; the rest is deco.
  final inAndOutMs =
      math.min(diveMs, 2 * (middle - firstWet) * sampleIntervalMs);
  final noMirror = best >= _maxMeanDifferenceMeters;
  final isEstimate =
      noMirror || (lastTie - firstTie) * stepMs > _maxTieShare * inAndOutMs;

  var idx = noMirror
      ? (firstWet + lastWet) ~/ 2
      : isEstimate
          ? middle
          : math.max(sampleAt(bestT), middle);
  bool isGap(int i) => setpointBar[i].isNaN && depthMeters[i] <= 0.0;
  while (idx > 0 && isGap(idx)) {
    idx--;
  }
  if (isGap(idx)) return null;

  // A diver who turns in a dry room swims out from the end of the segment
  // before it, and DTW can land a little before that end. A gap that starts
  // soon after the turn, and is followed by more diving, is that room. A gap
  // that never ends (the surface at the end of an open-circuit dive, which
  // also has no setpoint) is not.
  final snapLimit = idx + (_snapGapSeconds * 1000) ~/ sampleIntervalMs;
  for (var i = idx + 1; i <= snapLimit && i < count; i++) {
    if (!isGap(i)) continue;
    var end = i;
    while (end < count && isGap(end)) {
      end++;
    }
    if (end < count) idx = i - 1;
    break;
  }
  return OverheadTurn(
    sampleIndex: idx,
    seconds: (idx * sampleIntervalMs) ~/ 1000,
    depthMeters: depthMeters[idx],
    meanDifferenceMeters: best,
    isEstimate: isEstimate,
  );
}

/// DTW between the reversed profile p[0..t] and p[t..], normalised by the
/// lengths. Two rolling rows keep it allocation-free per candidate.
double _dtw(Float64List p, int t, Float64List rowA, Float64List rowB) {
  final n = t + 1; // a[i] = p[t - i]
  final m = p.length - t; // b[j] = p[t + j]
  const inf = 1e18;
  var prev = rowA;
  var cur = rowB;
  for (var j = 0; j <= m; j++) {
    prev[j] = inf;
  }
  prev[0] = 0;
  for (var i = 1; i <= n; i++) {
    final a = p[t - (i - 1)];
    cur[0] = inf;
    for (var j = 1; j <= m; j++) {
      var d = a - p[t + j - 1];
      if (d < 0) d = -d;
      var lo = prev[j];
      final left = cur[j - 1];
      if (left < lo) lo = left;
      final diag = prev[j - 1];
      if (diag < lo) lo = diag;
      cur[j] = d + lo;
    }
    final tmp = prev;
    prev = cur;
    cur = tmp;
  }
  return prev[m] / (n + m);
}
