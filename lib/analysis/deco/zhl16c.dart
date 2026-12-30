/// ZHL-16C + Erik-Baker-GF replay engine. Walks samples one interval at
/// a time, updating each of 16 N2 + 16 He tissue compartments via the
/// Schreiner equation. Per-sample GF99 = current supersaturation as a
/// percentage of the allowed M-value gradient at that depth; SurfGF is the
/// same against the surface M-value.
library;

import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;
import 'replay_result.dart';
import 'sample_stream.dart';
import 'tissue_replay.dart';

export 'sample_stream.dart';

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
    final replay = replayTissues(
      samples: samples,
      gasMixes: gasMixes,
      triggerSampleIdx: triggerSampleIdx,
      surfacePressureBar: surfacePressureBar,
      // The pressure at which the load equals the M-value. Plain Bühlmann:
      // the gradient factors don't move this ceiling.
      ceilingPressure: ({required totalLoadBar, required a, required b}) =>
          (totalLoadBar - a) * b,
    );

    return DecoReplayResult(
      gf99Series: replay.gf99,
      gf99SignedSeries: replay.gf99Signed,
      gf99OnGassing: replay.onGassing,
      surfGfSeries: replay.surfGf,
      ceilingMeters: replay.ceilingMeters,
      tissueLoadsPct: replay.tissueLoadsPct,
      surfaceGfFinal: replay.lastSurfGf,
      maxGf99: replay.maxGf99,
      maxSurfGf: replay.maxSurfGf,
      algorithm: DecoAlgorithm.zhl16c,
      gfLow: gfLow,
      gfHigh: gfHigh,
      finalN2Bar: replay.finalState.n2Bar,
      finalHeBar: replay.finalState.heBar,
      peakDepthN2Bar: replay.peakDepthState.n2Bar,
      peakDepthHeBar: replay.peakDepthState.heBar,
      triggerN2Bar: replay.triggerState?.n2Bar ?? const [],
      triggerHeBar: replay.triggerState?.heBar ?? const [],
    );
  }
}
