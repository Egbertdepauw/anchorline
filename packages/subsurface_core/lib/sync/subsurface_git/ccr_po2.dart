/// Loop ppO2 from the per-cell `sensorN=` readings of a Subsurface
/// Divecomputer file, for dives that carry no `dc_supplied_ppo2=`.
///
/// This follows Subsurface's own computation line for line, so an imported
/// dive replays on the same loop ppO2 that Subsurface plots and uses for
/// its deco. Source: github.com/subsurface/subsurface at commit
/// 01ecbb3f6bf1e41cebcb717f4aa54217ad8e2f05, `core/po2.cpp` and
/// `core/dive.cpp`. Integer millibar arithmetic is kept on purpose: the
/// vote threshold uses C integer division, and rounding differently would
/// vote out a different cell at the boundary.
library;

/// Subsurface's MAX_O2_SENSORS: it reads `sensor1=` .. `sensor6=`.
const int kMaxO2Sensors = 6;

/// The voted loop ppO2 in millibar from one set of (already carried
/// forward) cell readings, or null when no cell has a valid reading.
///
/// Mirrors `calculate_ccr_po2()` in core/po2.cpp:41-79, except that
/// Subsurface returns a caller-supplied fallback (the setpoint) when no
/// cell reads; here null leaves that choice to the caller, who stores no
/// measurement so the replay falls back to the setpoint itself.
///
/// - Only the first [sensorCount] readings count (po2.cpp:47), and only
///   non-zero ones are valid (po2.cpp:48).
/// - One valid reading is returned as is (po2.cpp:54-55).
/// - Otherwise the readings are sorted and, while more than two remain,
///   the lowest or highest is voted out when it differs from its
///   neighbour by more than a fifth of the mean of those remaining, the
///   low end checked first (po2.cpp:57-76). Two readings are therefore
///   never voted, only averaged.
/// - The result is the integer mean of what remains (po2.cpp:78).
int? votedCcrPo2Mbar(List<int> sensorMbar, int sensorCount) {
  final valid = <int>[];
  var sump = 0;
  for (var i = 0; i < sensorCount && i < kMaxO2Sensors && i < sensorMbar.length; i++) {
    final v = sensorMbar[i];
    if (v != 0) {
      valid.add(v);
      sump += v;
    }
  }
  if (valid.isEmpty) return null;
  if (valid.length == 1) return valid.first;

  valid.sort();
  var minp = 0;
  var maxp = valid.length - 1;
  while (maxp - minp > 1) {
    final limit = sump ~/ (maxp - minp + 1) ~/ 5;
    if (valid[minp + 1] - valid[minp] > limit) {
      sump -= valid[minp];
      minp++;
      continue;
    }
    if (valid[maxp] - valid[maxp - 1] > limit) {
      sump -= valid[maxp];
      maxp--;
      continue;
    }
    break;
  }
  return sump ~/ (maxp - minp + 1);
}

/// The cell count of a CCR or PSCR log that records none
/// (`numberofoxygensensors` missing or 0): the most non-zero cells in any
/// one sample. Mirrors `fixup_no_o2sensors()` in core/dive.cpp:966-987,
/// which Subsurface runs on every dive it loads (dive.cpp:1073-1074).
///
/// Each entry is one sample's readings as Subsurface holds them after
/// loading, i.e. carried forward from the lines before
/// (load-git.cpp new_sample()), 0 where a cell has none. It counts cells,
/// not positions: a log with only cells 1 and 3 gets 2, and the vote then
/// looks at cells 1 and 2 only.
int inferO2SensorCount(Iterable<List<int>> sampleReadings) {
  var count = 0;
  for (final readings in sampleReadings) {
    var n = 0;
    for (var j = 0; j < kMaxO2Sensors && j < readings.length; j++) {
      if (readings[j] != 0) n++;
    }
    if (n > count) count = n;
    if (n == kMaxO2Sensors) break;
  }
  return count;
}

/// Walks a dive's samples in order, carrying each cell's last valid
/// reading forward, as `ccr_po2_loop::next()` does in core/po2.cpp:81-99.
class CcrPo2Loop {
  CcrPo2Loop(this.sensorCount);

  /// The Divecomputer header's `numberofoxygensensors`. Subsurface only
  /// looks at that many cells, so a dive without the header gets no
  /// measured ppO2 (po2.cpp:88).
  final int sensorCount;

  final List<int> _last = List<int>.filled(kMaxO2Sensors, 0);

  /// The loop ppO2 in millibar for the next sample, capped at the ambient
  /// pressure (po2.cpp:97), or null when no cell has read yet.
  ///
  /// [sensorMbar] holds this sample's readings, 0 where a cell has none.
  /// A zero, even one written explicitly as `sensor1=0bar`, is replaced by
  /// that cell's last non-zero reading (po2.cpp:88-93).
  int? next(List<int> sensorMbar, {required int ambientMbar}) {
    final carried = List<int>.filled(kMaxO2Sensors, 0);
    for (var j = 0; j < sensorCount && j < kMaxO2Sensors; j++) {
      final v = j < sensorMbar.length ? sensorMbar[j] : 0;
      if (v != 0) _last[j] = v;
      carried[j] = _last[j];
    }
    final po2 = votedCcrPo2Mbar(carried, sensorCount);
    if (po2 == null) return null;
    return po2 < ambientMbar ? po2 : ambientMbar;
  }
}

/// Ambient pressure in millibar at [depthMeters], as Subsurface's
/// `calculate_depth_to_mbarf()` computes it (core/dive.cpp:2509-2519,
/// rounded with lrint in `dive::depth_to_mbar`, dive.cpp:2521-2524).
///
/// [surfaceMbar] 0 means unknown and becomes 1 atm. [salinityGPer10L] is
/// Subsurface's unit (sea water 10300); 0 means unknown and becomes sea
/// water, and a value below 500 is taken as an offset on fresh water
/// (10000), as Subsurface does.
int subsurfaceAmbientMbar({
  required double depthMeters,
  required int surfaceMbar,
  required int salinityGPer10L,
}) {
  final surface = surfaceMbar == 0 ? 1013 : surfaceMbar;
  var salinity = salinityGPer10L == 0 ? 10300 : salinityGPer10L;
  if (salinity < 500) salinity += 10000;
  final specificWeight = salinity * 0.981 / 100000.0;
  final depthMm = (depthMeters * 1000).round();
  return (surface + depthMm * specificWeight).round();
}
