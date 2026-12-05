/// VPM-B replay engine. v1 implementation uses ZHL-16C compartment
/// loading combined with a conservatism-reduced allowed-gradient
/// scheme (see vpmb_constants.dart). The output type and call shape
/// match Zhl16cReplay so DecoReplayEngine can dispatch transparently.
///
/// NOTE: This is a v1 approximation — not a faithful Subsurface VPM-B
/// port. A proper VPM-B implementation regenerates bubble nucleation
/// radii per ascent phase; that refinement can be layered on later if
/// divergence from Shearwater's / Subsurface's VPM-B becomes
/// user-visible in practice.
library;

import 'dart:math';
import 'dart:typed_data';

import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;
import 'gas_pressures.dart';
import 'gradient_factor.dart';
import 'replay_result.dart';
import 'schreiner.dart';
import 'tissue_model.dart';
import 'vpmb_constants.dart';
import 'zhl16c.dart' show SampleStream;

/// Sea-level fallback. Production replays should pass the dive's recorded
/// atmospheric pressure via [VpmbReplay.run]'s `surfacePressureBar` so the
/// SurfGF / GF99 numbers track Subsurface's at altitude / on weather days
/// where the actual pressure deviates from 1.013.
const double _defaultSurfaceAtmBar = 1.013;

class VpmbReplay {
  /// [triggerSampleIdx] — same semantics as [Zhl16cReplay.run]: when
  /// non-null, capture tissue state at that sample for bailout planning.
  ///
  /// [surfacePressureBar] — defaults to 1.013 so existing tests + callers
  /// stay deterministic; production callers should pass the dive's
  /// `atmosphericPressureMbar / 1000.0`.
  DecoReplayResult run({
    required SampleStream samples,
    required List<DiveGasMix> gasMixes,
    required int conservatism,
    int? triggerSampleIdx,
    double surfacePressureBar = _defaultSurfaceAtmBar,
  }) {
    final n = samples.depthMeters.length;
    final gf99 = Float32List(n);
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

    // Fractional, as in Zhl16cReplay: 500 ms samples must load gas (#299).
    final intervalSec = samples.sampleIntervalMs / 1000.0;
    final allowedFactor = vpmbGradientFactor(conservatism);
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
      // NaN guard, as in Zhl16cReplay: a merged-dive surface gap carries a
      // NaN setpoint, which otherwise turns every later load into NaN.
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
      double worstGfSurface = 0;
      double worstCeiling = 0;
      for (var c = 0; c < 16; c++) {
        final totalLoad = pN2[c] + pHe[c];
        final tissueN2Frac = pN2[c] / max(totalLoad, 1e-9);
        final tissueHeFrac = 1.0 - tissueN2Frac;
        final a = zhl16cTissues[c].aN2 * tissueN2Frac +
            zhl16cTissues[c].aHe * tissueHeFrac;
        final b = zhl16cTissues[c].bN2 * tissueN2Frac +
            zhl16cTissues[c].bHe * tissueHeFrac;

        // GF99 and SurfGF stay plain Bühlmann, unscaled by conservatism,
        // as a Shearwater shows them in VPM-B mode too: the diver compares
        // them with the computer, and scaling only SurfGF made the two
        // disagree at the surface. Conservatism lives in the ceiling below.
        final sgf = gradientFactorPct(
            tissueLoadBar: totalLoad,
            ambientBar: surfacePressureBar,
            a: a,
            b: b);
        if (sgf > worstGfSurface) worstGfSurface = sgf;

        final gf = gradientFactorPct(
            tissueLoadBar: totalLoad, ambientBar: ambientBar, a: a, b: b);
        if (gf > worstGf) worstGf = gf;

        // tissueLoadsPct: load as % of current at-depth M-value.
        final mValueAtDepth = a + ambientBar / b;
        tissueLoads[c][i] = ((totalLoad / mValueAtDepth) * 100.0).toDouble();

        // Ceiling: the pressure at which the load uses up allowedFactor of
        // the M-value gradient, i.e. a flat GF of allowedFactor:
        // load = P + f × (a + P / b − P)
        // → P_ceil = (load − f × a) / (1 − f + f / b)
        // This scales the same gradient GF99 and SurfGF measure, so there
        // is a ceiling exactly while SurfGF is above allowedFactor × 100 %
        // (75 % at conservatism 2). Scaling only the P / b term, as this
        // did before #299, put the limit of the slow tissues below ambient
        // pressure: a ceiling at SurfGF 30 %, and none at SurfGF 88 %.
        // (Approximation — true VPM-B ceiling is derived from bubble radii.)
        final pCeilingBar = allowedFactor > 0
            ? (totalLoad - allowedFactor * a) /
                (1 - allowedFactor + allowedFactor / b)
            : ambientBar;
        final ceilingForC = (pCeilingBar - surfacePressureBar) * 10.0;
        if (ceilingForC > worstCeiling) worstCeiling = ceilingForC;
      }
      gf99[i] = worstGf;
      surfGf[i] = worstGfSurface;
      ceiling[i] = worstCeiling < 0 ? 0 : worstCeiling;
      if (worstGf > maxGf99) maxGf99 = worstGf;
      if (worstGfSurface > maxSurfGf) maxSurfGf = worstGfSurface;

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

    return DecoReplayResult(
      gf99Series: gf99,
      surfGfSeries: surfGf,
      ceilingMeters: ceiling,
      tissueLoadsPct: tissueLoads,
      surfaceGfFinal: surfGf.isNotEmpty ? surfGf.last : 0.0,
      maxGf99: maxGf99,
      maxSurfGf: maxSurfGf,
      algorithm: DecoAlgorithm.vpmb,
      vpmbConservatism: conservatism,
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
