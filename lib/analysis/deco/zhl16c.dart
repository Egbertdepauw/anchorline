/// ZHL-16C + Erik-Baker-GF replay engine. Walks samples one interval at
/// a time, updating each of 16 N2 + 16 He tissue compartments via the
/// Schreiner equation. Per-sample GF99 = current supersaturation as a
/// percentage of the allowed M-value gradient at that depth; SurfGF is the
/// same against the surface M-value.
library;

import 'dart:math';
import 'dart:typed_data';

import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;
import 'gas_pressures.dart';
import 'gradient_factor.dart';
import 'replay_result.dart';
import 'schreiner.dart';
import 'tissue_model.dart';

/// Minimal interface for what the engine needs from a sample stream.
abstract class SampleStream {
  Float32List get depthMeters;
  Uint8List get gasMixIndex;
  Float32List get setpointBar;
  int get sampleIntervalMs;
}

class SampleStub implements SampleStream {
  @override
  final Float32List depthMeters;
  @override
  final Uint8List gasMixIndex;
  @override
  final Float32List setpointBar;
  @override
  final int sampleIntervalMs;
  SampleStub({
    required this.depthMeters,
    required this.gasMixIndex,
    required this.sampleIntervalMs,
    Float32List? setpointBar,
  }) : setpointBar = setpointBar ?? Float32List(depthMeters.length);
}

/// Sea-level fallback used when callers don't supply the dive's recorded
/// atmospheric pressure. Real replays should pass [Dive.atmosphericPressureMbar]
/// through [Zhl16cReplay.run] — even on a sunny sea-level day the actual
/// number is rarely exactly 1013, and at altitude the difference is large
/// enough to swing SurfGF noticeably.
const double _defaultSurfaceAtmBar = 1.013;

class Zhl16cReplay {
  /// [triggerSampleIdx] — if non-null, additionally capture the tissue
  /// state at that sample so the bailout planner can use it as the
  /// "what if we'd had to bail out here?" worst-case tissue load.
  /// Multi-level dives have peak tissue loading near the END of the
  /// bottom phase, not at the deepest moment.
  ///
  /// [surfacePressureBar] — the surface atmospheric pressure recorded by
  /// the dive computer. Used both to convert sample depth → ambient and
  /// to evaluate the M-value at the surface for SurfGF. Defaults to
  /// 1.013 so existing callers + tests don't need to thread it through.
  DecoReplayResult run({
    required SampleStream samples,
    required List<DiveGasMix> gasMixes,
    required int gfLow,
    required int gfHigh,
    int? triggerSampleIdx,
    double surfacePressureBar = _defaultSurfaceAtmBar,
  }) {
    final n = samples.depthMeters.length;
    final gf99 = Float32List(n);
    final gf99Signed = Float32List(n);
    final onGassing = Uint8List(n);
    final surfGf = Float32List(n);
    final ceiling = Float32List(n);
    final tissueLoads = List<Float32List>.generate(
      16,
      (_) => Float32List(n),
      growable: false,
    );

    final initialPn2 = surfaceEquilibriumN2BarAt(surfacePressureBar);
    final pN2 = List<double>.generate(16, (_) => initialPn2);
    final pHe = List<double>.filled(16, 0.0);

    // Use integer truncation matching how the Schreiner call works —
    // a sub-second interval rounds to 0 and loadCompartment returns the
    // current load unchanged, which is correct.
    final intervalSec = samples.sampleIntervalMs ~/ 1000;
    double maxGf99 = 0.0;
    double maxSurfGf = 0.0;

    double maxDepthSoFar = -1;
    List<double> peakN2 = List<double>.from(pN2);
    List<double> peakHe = List<double>.from(pHe);
    List<double>? triggerN2;
    List<double>? triggerHe;

    for (var i = 0; i < n; i++) {
      final depth = samples.depthMeters[i];
      final ambientBar = surfacePressureBar + depth / 10.0;

      final mix =
          gasMixes[samples.gasMixIndex[i].clamp(0, gasMixes.length - 1)];
      // NaN guard: merged-dive surface gaps carry a NaN setpoint (no data
      // logged on the surface). Treat it as 0 (open-circuit / SP off) so the
      // tissue model keeps off-gassing instead of propagating NaN into every
      // downstream GF99/ceiling/surfaceGf value.
      final sp = samples.setpointBar[i];
      final (paN2, paHe) = inertPartialPressures(
        ambientBar: ambientBar,
        mix: mix,
        setpointBar: sp.isNaN ? 0.0 : sp,
      );

      for (var c = 0; c < 16; c++) {
        pN2[c] = loadCompartment(
          currentLoadBar: pN2[c],
          inertGasPartialPressureBar: paN2,
          halfTimeMin: zhl16cTissues[c].halfTimeN2Min,
          intervalSeconds: intervalSec,
        );
        pHe[c] = loadCompartment(
          currentLoadBar: pHe[c],
          inertGasPartialPressureBar: paHe,
          halfTimeMin: zhl16cTissues[c].halfTimeHeMin,
          intervalSeconds: intervalSec,
        );
      }

      double worstGf = 0;
      var leadSigned = double.negativeInfinity;
      var leadC = 0;
      double worstSurfGf = 0;
      double worstCeiling = 0;
      for (var c = 0; c < 16; c++) {
        final totalLoad = pN2[c] + pHe[c];
        final tissueN2Frac = pN2[c] / max(totalLoad, 1e-9);
        final tissueHeFrac = 1.0 - tissueN2Frac;
        final a = zhl16cTissues[c].aN2 * tissueN2Frac +
            zhl16cTissues[c].aHe * tissueHeFrac;
        final b = zhl16cTissues[c].bN2 * tissueN2Frac +
            zhl16cTissues[c].bHe * tissueHeFrac;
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
        // tissueLoadsPct: load as % of current M-value at ambient depth.
        final mValueAtDepth = a + ambientBar / b;
        tissueLoads[c][i] = (totalLoad / mValueAtDepth * 100.0);
        // Ceiling: depth at which tissue load hits the M-value line.
        final pCeilingBar = (totalLoad - a) * b;
        final ceilingForC = (pCeilingBar - surfacePressureBar) * 10.0;
        if (ceilingForC > worstCeiling) worstCeiling = ceilingForC;
      }
      gf99[i] = worstGf;
      gf99Signed[i] = leadSigned.isFinite ? leadSigned : double.nan;
      onGassing[i] = paN2 + paHe > pN2[leadC] + pHe[leadC] ? 1 : 0;
      surfGf[i] = worstSurfGf;
      ceiling[i] = worstCeiling < 0 ? 0 : worstCeiling;
      if (worstGf > maxGf99) maxGf99 = worstGf;
      if (worstSurfGf > maxSurfGf) maxSurfGf = worstSurfGf;

      if (depth > maxDepthSoFar) {
        maxDepthSoFar = depth;
        peakN2 = List<double>.from(pN2);
        peakHe = List<double>.from(pHe);
      }
      if (triggerSampleIdx != null && i == triggerSampleIdx) {
        triggerN2 = List<double>.from(pN2);
        triggerHe = List<double>.from(pHe);
      }
    }

    // Surface GF: re-evaluate all compartments at surface pressure.
    double surfaceGf = 0;
    for (var c = 0; c < 16; c++) {
      final totalLoad = pN2[c] + pHe[c];
      final tissueN2Frac = pN2[c] / max(totalLoad, 1e-9);
      final tissueHeFrac = 1.0 - tissueN2Frac;
      final a = zhl16cTissues[c].aN2 * tissueN2Frac +
          zhl16cTissues[c].aHe * tissueHeFrac;
      final b = zhl16cTissues[c].bN2 * tissueN2Frac +
          zhl16cTissues[c].bHe * tissueHeFrac;
      final gf = gradientFactorPct(
          tissueLoadBar: totalLoad,
          ambientBar: surfacePressureBar,
          a: a,
          b: b);
      if (gf > surfaceGf) surfaceGf = gf;
    }

    return DecoReplayResult(
      gf99Series: gf99,
      gf99SignedSeries: gf99Signed,
      gf99OnGassing: onGassing,
      surfGfSeries: surfGf,
      ceilingMeters: ceiling,
      tissueLoadsPct: tissueLoads,
      surfaceGfFinal: surfaceGf,
      maxGf99: maxGf99,
      maxSurfGf: maxSurfGf,
      algorithm: DecoAlgorithm.zhl16c,
      gfLow: gfLow,
      gfHigh: gfHigh,
      finalN2Bar: List<double>.unmodifiable(pN2),
      finalHeBar: List<double>.unmodifiable(pHe),
      peakDepthN2Bar: List<double>.unmodifiable(peakN2),
      peakDepthHeBar: List<double>.unmodifiable(peakHe),
      triggerN2Bar:
          triggerN2 == null ? const [] : List<double>.unmodifiable(triggerN2),
      triggerHeBar:
          triggerHe == null ? const [] : List<double>.unmodifiable(triggerHe),
    );
  }
}
