/// Reading the recorded dive and the carry rows into bailout planner inputs.
library;

import 'dart:typed_data';

import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;

/// Samples at or above this depth are the surface, not a bailout point (#298).
const double kBailoutTriggerMinDepthMeters = 1.0;

/// Bailout trigger = the LATEST sample within 5 m of max depth, which is
/// end-of-bottom-time on square and multi-level profiles: the diver can't
/// pass through that band on ascent without having been there. A wider band
/// locks onto a sample mid-ascent and the planner under-counts bottom-mix
/// gas. Samples at the surface are ignored, so a dive whose depth is all
/// near 0 m (or has a stray surface sample) can't pick one. Returns 0 when
/// no sample is deep enough.
int bailoutTriggerIndex(Float32List depthMeters) {
  double maxDepth = 0;
  for (final d in depthMeters) {
    if (d > maxDepth) maxDepth = d;
  }
  final threshold = maxDepth - 5.0;
  for (var i = depthMeters.length - 1; i >= 0; i--) {
    final d = depthMeters[i];
    if (d > kBailoutTriggerMinDepthMeters && d >= threshold) return i;
  }
  return 0;
}

/// Parses a `dive_bailout_carry.gas_mix` string ("21/35", "100", "32") into
/// a [DiveGasMix]. Returns null on empty or malformed input, including a
/// helium part that isn't a number: "21/foo" must not pass for air.
DiveGasMix? parseCarryGasMix(String raw) {
  final parts = raw.trim().split('/');
  if (parts.length > 2) return null;
  final o2 = int.tryParse(parts[0].trim());
  if (o2 == null || o2 <= 0 || o2 > 100) return null;
  var he = 0;
  if (parts.length == 2) {
    final parsed = int.tryParse(parts[1].trim());
    if (parsed == null) return null;
    he = parsed;
  }
  if (he < 0 || o2 + he > 100) return null;
  return DiveGasMix(oxygenPercent: o2, heliumPercent: he, isDiluent: false);
}
