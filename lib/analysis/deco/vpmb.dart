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

import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;
import 'replay_result.dart';
import 'sample_stream.dart';
import 'tissue_replay.dart';
import 'vpmb_constants.dart';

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
    // GF99 and SurfGF stay plain Bühlmann, unscaled by conservatism,
    // as a Shearwater shows them in VPM-B mode too: the diver compares
    // them with the computer, and scaling only SurfGF made the two
    // disagree at the surface. Conservatism lives in the ceiling below.
    final allowedFactor = vpmbGradientFactor(conservatism);
    final replay = replayTissues(
      samples: samples,
      gasMixes: gasMixes,
      triggerSampleIdx: triggerSampleIdx,
      surfacePressureBar: surfacePressureBar,
      // The pressure at which the load uses up allowedFactor of the
      // M-value gradient, i.e. a flat GF of allowedFactor:
      // load = P + f × (a + P / b − P)
      // → P_ceil = (load − f × a) / (1 − f + f / b)
      // This scales the same gradient GF99 and SurfGF measure, so there
      // is a ceiling exactly while SurfGF is above allowedFactor × 100 %
      // (75 % at conservatism 2). Scaling only the P / b term, as this
      // did before #299, put the limit of the slow tissues below ambient
      // pressure: a ceiling at SurfGF 30 %, and none at SurfGF 88 %.
      // (Approximation — true VPM-B ceiling is derived from bubble radii.)
      ceilingPressure: ({required totalLoadBar, required a, required b}) =>
          (totalLoadBar - allowedFactor * a) /
          (1 - allowedFactor + allowedFactor / b),
    );

    return DecoReplayResult(
      gf99Series: replay.gf99,
      surfGfSeries: replay.surfGf,
      ceilingMeters: replay.ceilingMeters,
      tissueLoadsPct: replay.tissueLoadsPct,
      surfaceGfFinal: replay.surfGf.isNotEmpty ? replay.surfGf.last : 0.0,
      maxGf99: replay.maxGf99,
      maxSurfGf: replay.maxSurfGf,
      algorithm: DecoAlgorithm.vpmb,
      vpmbConservatism: conservatism,
      finalN2Bar: replay.finalState.n2Bar,
      finalHeBar: replay.finalState.heBar,
      peakDepthN2Bar: replay.peakDepthState.n2Bar,
      peakDepthHeBar: replay.peakDepthState.heBar,
      triggerN2Bar: replay.triggerState?.n2Bar ?? const [],
      triggerHeBar: replay.triggerState?.heBar ?? const [],
    );
  }
}
