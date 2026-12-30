/// Per-dive surface-mV and peak-mV series for one sensor slot.
///
/// The website shows the same mV per dive as the app: both use `cellSurfaceMv`
/// and `cellPeakMv` from the app's `cell_health.dart`. `EquipmentDao` itself is
/// not imported because it pulls in Drift and PowerSync.
library;

import 'package:ccrlogger/analysis/cell_health.dart';
import 'package:subsurface_core/data/models/sample_set.dart';

/// Same shape as `MvPoint` in `equipment_dao.dart`.
typedef MvPoint = ({DateTime date, double mv, String diveId});

/// A dive's decoded samples plus its start time.
typedef DiveSamples = ({String diveId, DateTime date, SampleSet samples});

/// [slot] is the 0-based mV column (0..2), i.e. `cell.slot - 1` in the DAO.
///
/// The lists may differ in length: a dive can have a peak but no surface
/// reading.
({List<MvPoint> surface, List<MvPoint> peak}) mvSeriesForSlot(
  Iterable<DiveSamples> dives,
  int slot,
) {
  final surface = <MvPoint>[];
  final peak = <MvPoint>[];
  if (slot < 0 || slot > 2) return (surface: surface, peak: peak);
  for (final dive in dives) {
    final samples = dive.samples;
    final mvs = _mvColumn(samples, slot);
    final s = cellSurfaceMv(
      depthMeters: samples.depthMeters,
      mv: mvs,
      sampleCount: samples.sampleCount,
    );
    if (s != null) {
      surface.add((date: dive.date, mv: s, diveId: dive.diveId));
    }
    final p = cellPeakMv(mv: mvs, sampleCount: samples.sampleCount);
    if (p != null) peak.add((date: dive.date, mv: p, diveId: dive.diveId));
  }
  return (surface: surface, peak: peak);
}

List<double> _mvColumn(SampleSet s, int mvCol) => switch (mvCol) {
  0 => s.cellMv0,
  1 => s.cellMv1,
  _ => s.cellMv2,
};
