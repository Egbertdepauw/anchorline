/// The density and END series of a logged dive, computed in one place so the
/// stats tiles, the chart overlays and the deco replay all use the same
/// surface pressure (#454).
library;

import 'dart:typed_data';

import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;
import 'package:subsurface_core/data/models/sample_set.dart';
import 'end.dart';
import 'gas_density.dart';

/// Recorded pressures below this (mbar) are treated as missing or a parser
/// miss, rather than letting them swing the results wildly.
const int kMinPlausibleSurfacePressureMbar = 500;

/// The surface pressure (mbar) to analyse a dive with: the one the dive
/// computer recorded, or the standard atmosphere when [recordedMbar] is
/// missing (0) or implausibly low.
int effectiveSurfacePressureMbar(int recordedMbar) =>
    recordedMbar < kMinPlausibleSurfacePressureMbar
        ? kStandardAtmosphericPressureMbar
        : recordedMbar;

/// Density and END per sample for one logged dive.
///
/// Both are lazy because the chart rebuilds on every crosshair move and
/// needs only the overlays that are switched on.
class BreathedGasSeries {
  BreathedGasSeries({
    required this.samples,
    required this.gasMixes,
    required this.isCcr,
    required this.endCountsOxygen,
    required this.surfacePressureMbar,
  });

  final SampleSet samples;
  final List<DiveGasMix> gasMixes;
  final bool isCcr;

  /// See `countsOxygen` on [computeEndSeries].
  final bool endCountsOxygen;

  /// From [effectiveSurfacePressureMbar].
  final int surfacePressureMbar;

  /// On CCR the breathed O₂ is the measured loop PPO₂, not the setpoint and
  /// not the static mix the parser assigned. Null on OC selects the static
  /// mix at each sample's gasMixIndex.
  Float32List? get _loopPpo2Bar => isCcr ? samples.ppo2Bar : null;

  /// Gas density (g/L) per sample.
  late final Float32List density = computeDensitySeries(
    depthMeters: samples.depthMeters,
    gasMixIndex: samples.gasMixIndex,
    gasMixes: gasMixes,
    atmosphericPressureMbar: surfacePressureMbar,
    ppo2Bar: _loopPpo2Bar,
  );

  /// Equivalent narcotic depth (m) per sample.
  late final Float32List end = computeEndSeries(
    depthMeters: samples.depthMeters,
    gasMixIndex: samples.gasMixIndex,
    gasMixes: gasMixes,
    countsOxygen: endCountsOxygen,
    atmosphericPressureMbar: surfacePressureMbar,
    ppo2Bar: _loopPpo2Bar,
  );
}
