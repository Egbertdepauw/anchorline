/// The most common positive gap between consecutive [times], in their unit;
/// the smaller one on a tie; [fallback] when there is no gap to measure.
///
/// The sample interval of a recording that is not on a fixed grid.
int mostCommonGap(List<int> times, {required int fallback}) {
  final counts = <int, int>{};
  for (var i = 1; i < times.length; i++) {
    final gap = times[i] - times[i - 1];
    if (gap > 0) counts[gap] = (counts[gap] ?? 0) + 1;
  }
  var best = fallback;
  var bestCount = 0;
  counts.forEach((gap, count) {
    if (count > bestCount || (count == bestCount && gap < best)) {
      best = gap;
      bestCount = count;
    }
  });
  return best;
}
