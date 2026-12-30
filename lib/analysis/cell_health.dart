/// Pure-Dart cell health heuristics.
///
/// No Flutter, no DB. Callers feed `(diveStartTime, peakMvForSlot)` tuples;
/// the equipment DAO has a thin adapter that wires real data into this.
///
/// The limits and the per-dive mV functions below are shared by the DAO, the
/// cell chart, the health strip and the website showcase tool
/// (`tool/site_showcase`), so keep this file free of imports.
library;

/// Recent peak mV divided by baseline peak mV (no unit) from which a cell is
/// [CellMvStatus.healthy]; also where the chart draws its WATCH line.
/// Our own heuristic: no manufacturer or manual publishes a percentage drop
/// as a replacement criterion. The nearest figure is Analytical Industries'
/// drift of under 1 % of signal a month, about 11 % over a 12-month service
/// life, so a larger drop is outside the datasheet (#469).
const double kCellHealthyMinRatio = 0.85;

/// Recent peak mV divided by baseline peak mV (no unit) from which a cell is
/// [CellMvStatus.watch] rather than [CellMvStatus.replace]; also where the
/// chart draws its REPLACE line. Our own heuristic, with no published source
/// (#469).
const double kCellWatchMinRatio = 0.70;

/// Number of dives in the baseline window (the cell's first dives) and in the
/// recent window (its last dives); with fewer dives than this there is no
/// verdict. Our own choice (#469).
const int kCellHealthWindowDives = 5;

/// Lowest cell reading, in mV, that counts towards the surface and peak values;
/// lower samples are ignored as a disconnected or voted-out cell.
/// Source: a new cell in air reads 7.6-13 mV (AP Diving Vision manual),
/// 9-13 mV (JJ-CCR manual) or 8.5-14 mV (Analytical Industries PSR-11-39-MD),
/// and AP's controller refuses a cell below 7 mV, so a connected cell never
/// reads this low at 0.21 bar or more. See also "Voted-out heuristic",
/// docs/superpowers/specs/2026-04-26-equipment-view-design.md.
const double kCellMinReadingMv = 5.0;

/// Depth in metres below which (exclusive) a sample counts towards a dive's
/// surface mV. Our own choice (#469).
const double kCellSurfaceDepthLimitM = 1.0;

/// Cell age in months from which the age bar turns to the warning colour.
/// Our own choice, four months ahead of [kCellAgeLimitMonths]; no manufacturer
/// names it (#469).
const int kCellAgeWarningMonths = 8;

/// Cell age in months from which the age bar turns to the danger colour; also
/// the full length of the bar. Source: the JJ-CCR manual allows 12 months of
/// use in the rebreather (15 from manufacture) and AP Diving 12 to 18 months,
/// never more than 18 from manufacture. The age here counts from the install
/// date only (#469).
const int kCellAgeLimitMonths = 12;

/// Average length of a month in days (365.25 / 12, rounded), for turning the
/// days since installation into months.
const double _daysPerMonth = 30.44;

/// A dive's surface mV for one cell: the mean of [mv] over the samples with a
/// depth below [kCellSurfaceDepthLimitM] and a reading of at least
/// [kCellMinReadingMv]. Null when no sample qualifies. Reads the first
/// [sampleCount] entries of both columns.
double? cellSurfaceMv({
  required List<double> depthMeters,
  required List<double> mv,
  required int sampleCount,
}) {
  var sum = 0.0;
  var count = 0;
  for (var i = 0; i < sampleCount; i++) {
    if (depthMeters[i] >= kCellSurfaceDepthLimitM) continue;
    final v = mv[i];
    if (v < kCellMinReadingMv) continue;
    sum += v;
    count++;
  }
  return count == 0 ? null : sum / count;
}

/// A dive's peak mV for one cell: the highest of the first [sampleCount]
/// readings in [mv] that is at least [kCellMinReadingMv], at any depth. Null
/// when no sample qualifies.
double? cellPeakMv({required List<double> mv, required int sampleCount}) {
  var peak = double.negativeInfinity;
  var any = false;
  for (var i = 0; i < sampleCount; i++) {
    final v = mv[i];
    if (v < kCellMinReadingMv) continue;
    if (v > peak) peak = v;
    any = true;
  }
  return any ? peak : null;
}

/// Verdict on a cell's millivolts: the best peak of its recent dives divided by
/// the best peak of its first dives, compared with [kCellHealthyMinRatio] and
/// [kCellWatchMinRatio]. [insufficientData] below [kCellHealthWindowDives]
/// dives or without a positive baseline.
enum CellMvStatus { insufficientData, healthy, watch, replace }

class CellHealth {
  final double? ageMonths;
  final int diveCount;
  final CellMvStatus mvStatus;
  final double? baselinePeakMv;
  final double? recentPeakMv;

  const CellHealth({
    required this.ageMonths,
    required this.diveCount,
    required this.mvStatus,
    required this.baselinePeakMv,
    required this.recentPeakMv,
  });
}

/// Computes [CellHealth] from a chronologically-sorted list of
/// `(diveStartTime, peakMvForSlot)` tuples within the cell's
/// install/retire window.
///
/// Pass [installedDate] separately so the age component degrades
/// gracefully when the user hasn't recorded an install date.
CellHealth evaluateCellHealth({
  required DateTime now,
  required DateTime? installedDate,
  required List<({DateTime start, double peakMv})> divePeaks,
}) {
  final sorted = [...divePeaks]..sort((a, b) => a.start.compareTo(b.start));
  final n = sorted.length;

  double? ageMonths;
  if (installedDate != null) {
    ageMonths = now.difference(installedDate).inDays / _daysPerMonth;
  }

  if (n < kCellHealthWindowDives) {
    return CellHealth(
      ageMonths: ageMonths,
      diveCount: n,
      mvStatus: CellMvStatus.insufficientData,
      baselinePeakMv: null,
      recentPeakMv: null,
    );
  }

  double maxOf(Iterable<({DateTime start, double peakMv})> xs) =>
      xs.map((p) => p.peakMv).reduce((a, b) => a > b ? a : b);

  final baselinePeak = maxOf(sorted.take(kCellHealthWindowDives));
  final recentPeak = maxOf(sorted.skip(n - kCellHealthWindowDives));

  final CellMvStatus status;
  // No ratio can be formed from a baseline of zero or less.
  if (baselinePeak <= 0) {
    status = CellMvStatus.insufficientData;
  } else {
    final ratio = recentPeak / baselinePeak;
    if (ratio >= kCellHealthyMinRatio) {
      status = CellMvStatus.healthy;
    } else if (ratio >= kCellWatchMinRatio) {
      status = CellMvStatus.watch;
    } else {
      status = CellMvStatus.replace;
    }
  }

  return CellHealth(
    ageMonths: ageMonths,
    diveCount: n,
    mvStatus: status,
    baselinePeakMv: baselinePeak,
    recentPeakMv: recentPeak,
  );
}
