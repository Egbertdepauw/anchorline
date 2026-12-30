/// The sample loop shared by the ZHL-16C and VPM-B replays: loads the 16
/// tissue compartments interval by interval and evaluates each against the
/// Bühlmann M-values. The two engines differ only in the ceiling they
/// derive from a load, which they pass in as a [CeilingPressure].
library;

import 'dart:typed_data';

import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;
import '../ambient_pressure.dart';
import 'gas_pressures.dart';
import 'gradient_factor.dart';
import 'sample_stream.dart';
import 'schreiner.dart';
import 'tissue_model.dart';

/// The lowest ambient pressure (bar) a compartment holding [totalLoadBar]
/// tolerates, given its blended coefficients [a] and [b].
typedef CeilingPressure = double Function({
  required double totalLoadBar,
  required double a,
  required double b,
});

/// N2 and He pressure (bar) in each compartment at one moment.
typedef TissueState = ({List<double> n2Bar, List<double> heBar});

/// Everything [replayTissues] measures. The fields mean the same as those
/// of `DecoReplayResult`, which each engine fills from them.
class TissueReplay {
  final Float32List gf99;
  final Float32List gf99Signed;
  final Uint8List onGassing;
  final Float32List surfGf;
  final Float32List ceilingMeters;
  final List<Float32List> tissueLoadsPct;

  /// SurfGF (%) at the last sample, before rounding to the 32-bit
  /// [surfGf]; 0 without samples.
  final double lastSurfGf;
  final double maxGf99;
  final double maxSurfGf;
  final TissueState finalState;
  final TissueState peakDepthState;

  /// Null unless the caller asked for a trigger sample.
  final TissueState? triggerState;

  const TissueReplay({
    required this.gf99,
    required this.gf99Signed,
    required this.onGassing,
    required this.surfGf,
    required this.ceilingMeters,
    required this.tissueLoadsPct,
    required this.lastSurfGf,
    required this.maxGf99,
    required this.maxSurfGf,
    required this.finalState,
    required this.peakDepthState,
    required this.triggerState,
  });
}

/// Replays [samples] from tissues in equilibrium with air at
/// [surfacePressureBar]. [triggerSampleIdx] as in `Zhl16cReplay.run`.
TissueReplay replayTissues({
  required SampleStream samples,
  required List<DiveGasMix> gasMixes,
  required int? triggerSampleIdx,
  required double surfacePressureBar,
  required CeilingPressure ceilingPressure,
}) {
  final n = samples.depthMeters.length;
  final compartments = zhl16cTissues.length;
  final gf99 = Float32List(n);
  final gf99Signed = Float32List(n);
  final onGassing = Uint8List(n);
  final surfGf = Float32List(n);
  final ceiling = Float32List(n);
  final tissueLoads = List<Float32List>.generate(
    compartments,
    (_) => Float32List(n),
    growable: false,
  );

  final pN2 = List<double>.filled(
      compartments, surfaceEquilibriumN2BarAt(surfacePressureBar));
  final pHe = List<double>.filled(compartments, 0.0);
  // The lists are loaded in place, so a state to keep must be a copy.
  TissueState snapshot() => (
        n2Bar: List<double>.unmodifiable(pN2),
        heBar: List<double>.unmodifiable(pHe),
      );

  // Fractional: integer division turned a 500 ms interval into 0 s, and
  // the replay then loaded no gas at all (#299).
  final intervalSec = samples.sampleIntervalMs / 1000.0;
  double lastSurfGf = 0.0;
  double maxGf99 = 0.0;
  double maxSurfGf = 0.0;

  double maxDepthSoFar = -1;
  var peakDepthState = snapshot();
  TissueState? triggerState;

  for (var i = 0; i < n; i++) {
    final depth = samples.depthMeters[i];
    final ambientBar =
        ambientPressureBar(depth, surfacePressureBar: surfacePressureBar);
    final mix = gasMixes[samples.gasMixIndex[i].clamp(0, gasMixes.length - 1)];
    // A merged-dive surface gap has a NaN setpoint and is replayed on air;
    // see replayInertPressures.
    final (paN2, paHe) = replayInertPressures(
      ambientBar: ambientBar,
      depthMeters: depth,
      mix: mix,
      setpointBar: samples.setpointBar[i],
    );
    advanceTissues(
      pN2: pN2,
      pHe: pHe,
      inertN2Bar: paN2,
      inertHeBar: paHe,
      intervalSeconds: intervalSec,
    );

    double worstGf = 0;
    var leadSigned = double.negativeInfinity;
    var leadC = 0;
    double worstSurfGf = 0;
    double worstCeiling = 0;
    for (var c = 0; c < compartments; c++) {
      final totalLoad = pN2[c] + pHe[c];
      final (:a, :b) =
          zhl16cTissues[c].blendedAb(n2Bar: pN2[c], heBar: pHe[c]);
      final gf = gradientFactorPct(
          tissueLoadBar: totalLoad, ambientBar: ambientBar, a: a, b: b);
      if (gf > worstGf) worstGf = gf;
      final signed = signedGradientFactorPct(
          tissueLoadBar: totalLoad, ambientBar: ambientBar, a: a, b: b);
      if (signed > leadSigned) {
        leadSigned = signed;
        leadC = c;
      }
      final sgf = gradientFactorPct(
          tissueLoadBar: totalLoad,
          ambientBar: surfacePressureBar,
          a: a,
          b: b);
      if (sgf > worstSurfGf) worstSurfGf = sgf;
      // Load as % of the M-value at the current depth.
      final mValueAtDepth = a + ambientBar / b;
      tissueLoads[c][i] = totalLoad / mValueAtDepth * 100.0;
      final pCeilingBar = ceilingPressure(totalLoadBar: totalLoad, a: a, b: b);
      final ceilingForC = depthMetersAtPressure(pCeilingBar,
          surfacePressureBar: surfacePressureBar);
      if (ceilingForC > worstCeiling) worstCeiling = ceilingForC;
    }
    gf99[i] = worstGf;
    gf99Signed[i] = leadSigned.isFinite ? leadSigned : double.nan;
    onGassing[i] = paN2 + paHe > pN2[leadC] + pHe[leadC] ? 1 : 0;
    surfGf[i] = worstSurfGf;
    ceiling[i] = worstCeiling;
    lastSurfGf = worstSurfGf;
    if (worstGf > maxGf99) maxGf99 = worstGf;
    if (worstSurfGf > maxSurfGf) maxSurfGf = worstSurfGf;

    if (depth > maxDepthSoFar) {
      maxDepthSoFar = depth;
      peakDepthState = snapshot();
    }
    if (i == triggerSampleIdx) triggerState = snapshot();
  }

  return TissueReplay(
    gf99: gf99,
    gf99Signed: gf99Signed,
    onGassing: onGassing,
    surfGf: surfGf,
    ceilingMeters: ceiling,
    tissueLoadsPct: tissueLoads,
    lastSurfGf: lastSurfGf,
    maxGf99: maxGf99,
    maxSurfGf: maxSurfGf,
    finalState: snapshot(),
    peakDepthState: peakDepthState,
    triggerState: triggerState,
  );
}
