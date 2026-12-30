/// Multi-trace dive profile chart.
///
/// Renders depth, PPO2, setpoint, deco ceiling, O2 cells, and an
/// optional crosshair scrubber on a [CustomPaint] canvas.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../analysis/breathed_gas_series.dart';
import '../../analysis/gas_density.dart';
import '../../analysis/end.dart';
import '../../analysis/deco/replay_result.dart';
import '../../data/db/database.dart';
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix, DiveTank;
import 'package:subsurface_core/data/models/sample_set.dart';
import 'trace_segmented_bar.dart' show TraceType;
import '../theme/data_colors.dart';
import '../theme/safety_colors.dart';
import '../theme/tokens.dart';
import '../util/tank_labels.dart';
import '../util/format.dart';

/// Builds a polyline [Path] over the first [n] samples of [data], starting a
/// fresh subpath after any NaN sample. A NaN coordinate makes Skia reject the
/// ENTIRE path (drawing nothing), so without this a merged-dive surface gap
/// (NaN) would erase the whole trace — PPO2, setpoint, temperature, cells.
/// Breaking at NaN also gives the right visual: the trace stops over the
/// surface and resumes on the next dive segment.
Path buildBrokenTracePath(
  Float32List data,
  int n,
  double Function(int) xOf,
  double Function(double) yOf,
) {
  final path = Path();
  var penDown = false;
  for (var i = 0; i < n; i++) {
    final v = data[i];
    if (v.isNaN) {
      penDown = false;
      continue;
    }
    final x = xOf(i);
    final y = yOf(v);
    if (penDown) {
      path.lineTo(x, y);
    } else {
      path.moveTo(x, y);
      penDown = true;
    }
  }
  return path;
}

/// The app's replay ceiling at or above this depth means a 3 m stop would do.
const double _shallowStopMeters = 3.0;

/// Per sample, whether the computer held the diver at a stop deeper than 3 m
/// while the replayed ceiling ([ceilingMeters]) already allowed 3 m or the
/// surface. A Shearwater with its last stop at 6 m keeps showing 6 m until the
/// deco a 3 m stop would have taken is done too; this marks that stretch.
/// Samples past the end of [ceilingMeters], or with a NaN ceiling, are false.
List<bool> shallowerStopAllowed(
  Float32List stopDepthMeters,
  Float32List ceilingMeters,
  int n,
) {
  return List<bool>.generate(n, (i) {
    if (i >= ceilingMeters.length) return false;
    final stop = stopDepthMeters[i];
    final ceiling = ceilingMeters[i];
    return stop > _shallowStopMeters && ceiling <= _shallowStopMeters;
  });
}

// ── Layout constants ────────────────────────────────────────────

/// Where [ProfileChart] draws its plot. Anything that maps a pointer to a
/// sample or puts an overlay on the chart takes it from here, so it can't
/// drift from the painting.
abstract final class ProfileChartGeometry {
  static const double leftPad = 40.0;
  static const double rightPad = 44.0;
  static const double topPad = 8.0;
  static const double bottomPad = 24.0;

  static double plotWidth(double chartWidth) =>
      chartWidth - leftPad - rightPad;

  static Rect plotRect(Size size) => Rect.fromLTRB(
      leftPad, topPad, size.width - rightPad, size.height - bottomPad);

  /// How far [x] is across the plot, from 0 at its left edge to 1 at its
  /// right; positions outside the plot count as the nearest edge.
  static double fractionAt(double x, double chartWidth) =>
      ((x - leftPad) / plotWidth(chartWidth)).clamp(0.0, 1.0);

  /// The x of [fraction] across the plot; the inverse of [fractionAt].
  static double xAt(double fraction, double chartWidth) =>
      leftPad + fraction * plotWidth(chartWidth);
}

// ── Trace colours ───────────────────────────────────────────────
//
// Themed trace colours (depth, PPO2, setpoint, cells, grid) come from the
// active `ThemePalette`, passed into the painter.

const Color _decoColor = SafetyColors.warning;
const Color _gasChangeColor = SafetyColors.info;
const Color _bailoutColor = SafetyColors.danger;

/// Implicit y-axis range for tank traces, in bar.
const double _tankBarMax = 300.0;

// ── Speed gradient (Subsurface anchor speeds, smooth interpolation) ──
//
// Subsurface uses 5 discrete velocity buckets (STABLE/SLOW/MODERATE/FAST/
// CRAZY) with asymmetric thresholds (ascent flagged earlier than descent
// because DCS risk is on the way up). We use the same anchor speeds, but
// interpolate Color.lerp between consecutive anchors so the trace reads
// as a continuous gradient rather than five sharp colour bands.
//
// Speed convention: signed m/min. Negative = ascent (depth decreasing),
// positive = descent (depth increasing). The colours are fixed data
// colours (`DataColors`), the same in every theme.

// Anchor table sorted by speed ascending. _colorForRate finds the bracket
// containing the segment's signed rate and lerps between the two anchors.
const List<({double speed, Color color})> _vSpeedAnchors = [
  (speed: -30.0, color: DataColors.speedExtreme),
  (speed: -18.2, color: DataColors.speedExtreme),
  (speed: -9.1, color: DataColors.speedFast),
  (speed: -4.6, color: DataColors.speedModerate),
  (speed: -1.5, color: DataColors.speedSlow),
  (speed: 0.0, color: DataColors.speedCalm),
  (speed: 1.5, color: DataColors.speedSlow),
  (speed: 9.1, color: DataColors.speedModerate),
  (speed: 18.2, color: DataColors.speedFast),
  (speed: 30.4, color: DataColors.speedExtreme),
  (speed: 60.0, color: DataColors.speedExtreme),
];

const double _ppo2Max = 2.0;

// ── Density + END band colours ───────────────────────────────────

Color _colorForDensityBand(DensityBand b) => switch (b) {
      DensityBand.green => SafetyColors.bandSafe,
      DensityBand.orange => SafetyColors.bandCaution,
      DensityBand.red => SafetyColors.bandOver,
    };

Color _colorForEndBand(EndBand b) => switch (b) {
      EndBand.green => SafetyColors.bandSafe,
      EndBand.orange => SafetyColors.bandCaution,
      EndBand.red => SafetyColors.bandOver,
    };

/// Implicit max g/L for the density y-axis scale. Sized to fit air at
/// ~60 m (≈8.6 g/L) — the colour thresholds (5.2 orange / 5.7 red) are
/// absolute values, so they map to sensible y-positions on this scale.
const double _densityGLMax = 10.0;

/// Depth (m) below which a sample counts as "in the water". Density and
/// END traces only render while this holds — once the diver surfaces, the
/// values collapse to surface values and the trace just runs into post-dive
/// logging time.
const double _surfaceDepthM = 1.0;

/// Petrel default per-cell calibration factor when none is available.
/// Multiplying raw mV by this value yields PPO2 in bar.
const double _defaultCellCal = 0.021;

// ── Widget ──────────────────────────────────────────────────────

/// A [StatelessWidget] that renders a multi-trace dive profile chart.
class ProfileChart extends StatelessWidget {
  final SampleSet samples;
  final Set<TraceType> visibleTraces;
  final int? crosshairIndex;

  /// Viewport range as fractions of the total sample count (0.0–1.0).
  /// (0.0, 1.0) = full dive; (0.3, 0.6) = middle 30%. Driven by the
  /// zoom gesture handler in the parent (dive_detail_screen).
  final double viewStart;
  final double viewEnd;

  /// Per-cell calibration factors (length 3 expected). Used to convert
  /// raw mV to PPO2 (bar) for the cell traces. Falls back to a Petrel
  /// default when null/empty or any factor is non-positive.
  final List<double>? cellCalibration;

  /// Slot-keyed (1-indexed) map of physical cells active at the dive's
  /// start time. Used by [_legend] to label the cell traces.
  final Map<int, OxygenCell>? cellsBySlot;

  /// When true, the depth trace is drawn as per-segment line pieces
  /// coloured by local vertical speed. When false, the trace is drawn
  /// as a single solid stroke in the theme's depth-trace colour with no overlay.
  final bool useSpeedColoredGraph;

  /// Active tanks for the dive (compacted list, one entry per active
  /// slot). Drives the legend labels. Same length as [SampleSet.tankPressuresBar].
  final List<DiveTank>? tanks;

  /// Channel-keyed cylinders mapped via the user's `PressureMappings`.
  /// When present, overrides the parser-derived legend label per tank.
  final Map<int, Cylinder>? mappedCylinders;

  /// Gas mix table for this dive. Indexed by [SampleSet.gasMixIndex].
  /// When present, drives the gas-change markers and bailout highlighting.
  final List<DiveGasMix>? gasMixes;

  /// Whether oxygen counts as narcotic when computing END.
  /// Passed through to [computeEndSeries] when the END trace is visible.
  /// Defaults to `true` — the standard tech-diving convention (O₂ has
  /// narcotic potency equivalent to N₂).
  /// `false` falls back to the older N₂-only formula.
  final bool endCountsOxygen;

  /// True when the dive is a closed-circuit / semi-closed CCR dive.
  /// Enables loop-gas-aware density + END computation: instead of using
  /// the static gas at the sample's `gasMixIndex`, density/END are
  /// derived from the diluent's inert composition + the per-sample
  /// voted PPO₂. Critical for CCR dives where the parser may have
  /// assigned the wrong static mix per sample (e.g. the bailout air
  /// instead of the helium diluent).
  final bool isCcr;

  /// Surface pressure (mbar) for the density and END traces. Pass the dive's
  /// `effectiveSurfacePressureMbar`, the one its deco replay runs on.
  final int surfacePressureMbar;

  /// Optional deco replay result. When non-null and [visibleTraces] contains
  /// [TraceType.gf99] or [TraceType.ceiling], the corresponding traces are
  /// painted on the chart.
  final DecoReplayResult? decoReplay;

  /// Sample index of the turn of an overhead dive, marked on the depth
  /// trace. Null (the switch is off, or no turn was found) draws nothing.
  final int? turnIndex;

  const ProfileChart({
    super.key,
    required this.samples,
    required this.visibleTraces,
    required this.crosshairIndex,
    this.cellCalibration,
    this.cellsBySlot,
    this.useSpeedColoredGraph = true,
    this.tanks,
    this.mappedCylinders,
    this.gasMixes,
    this.endCountsOxygen = true,
    this.isCcr = false,
    this.surfacePressureMbar = kStandardAtmosphericPressureMbar,
    this.decoReplay,
    this.turnIndex,
    this.viewStart = 0.0,
    this.viewEnd = 1.0,
  });

  @override
  Widget build(BuildContext context) {
    final mixes = gasMixes;
    final showTanks = visibleTraces.contains(TraceType.tanks) &&
        (tanks?.isNotEmpty ?? false) &&
        samples.tankPressuresBar.isNotEmpty;

    // Compute density + END series here so they are available to the painter
    // without coupling the painter to SettingsNotifier.
    final series =
        (mixes != null && mixes.isNotEmpty && samples.gasMixIndex.isNotEmpty)
            ? BreathedGasSeries(
                samples: samples,
                gasMixes: mixes,
                isCcr: isCcr,
                endCountsOxygen: endCountsOxygen,
                surfacePressureMbar: surfacePressureMbar,
              )
            : null;
    final densitySeries =
        visibleTraces.contains(TraceType.density) ? series?.density : null;
    final endSeries =
        visibleTraces.contains(TraceType.end) ? series?.end : null;

    return Stack(children: [
      CustomPaint(
        painter: ProfileChartPainter(
          samples: samples,
          visibleTraces: visibleTraces,
          crosshairIndex: crosshairIndex,
          cellCalibration: cellCalibration,
          useSpeedColoredGraph: useSpeedColoredGraph,
          gasMixes: gasMixes,
          densitySeries: densitySeries,
          endSeries: endSeries,
          decoReplay: decoReplay,
          turnIndex: turnIndex,
          viewStart: viewStart,
          viewEnd: viewEnd,
          palette: context.palette,
        ),
        child: const SizedBox.expand(),
      ),
      if (visibleTraces.contains(TraceType.cells) &&
          (cellsBySlot?.isNotEmpty ?? false))
        Positioned(
          left: ProfileChartGeometry.leftPad + 4,
          top: ProfileChartGeometry.topPad + 2,
          child: _CellLegend(cellsBySlot: cellsBySlot!),
        ),
      if (showTanks)
        Positioned(
          right: ProfileChartGeometry.rightPad + 4,
          top: ProfileChartGeometry.topPad + 2,
          child: _TankLegend(
              tanks: tanks!, mappedCylinders: mappedCylinders),
        ),
    ]);
  }
}

class _TankLegend extends StatelessWidget {
  final List<DiveTank> tanks;
  final Map<int, Cylinder>? mappedCylinders;
  const _TankLegend({required this.tanks, this.mappedCylinders});

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        color: palette.surfaceCard.withValues(alpha: 0.75),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < tanks.length; i++)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 1),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                        color: DataColors.tanks[i % DataColors.tanks.length],
                        borderRadius: BorderRadius.circular(2))),
                const SizedBox(width: 4),
                Text(
                  labelForTank(tanks[i], mappedCylinders),
                  style: TextStyle(
                    color: palette.textPrimary,
                    fontSize: 10,
                  ),
                ),
              ]),
            ),
        ],
      ),
    );
  }
}

String cellTraceLabelForSlot(Map<int, OxygenCell>? cellsBySlot, int slot) {
  final cell = cellsBySlot?[slot];
  if (cell == null) return '—';
  final lbl = cell.label?.trim();
  if (lbl == null || lbl.isEmpty) return 'Slot $slot';
  return lbl;
}

class _CellLegend extends StatelessWidget {
  final Map<int, OxygenCell> cellsBySlot;
  const _CellLegend({required this.cellsBySlot});

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final colors = [palette.cell1, palette.cell2, palette.cell3];
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(
        color: palette.surfaceCard.withValues(alpha: 0.75),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var slot = 1; slot <= 3; slot++)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 1),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                        color: colors[slot - 1],
                        borderRadius: BorderRadius.circular(2))),
                const SizedBox(width: 4),
                Text(
                  cellTraceLabelForSlot(cellsBySlot, slot),
                  style: TextStyle(
                    color: palette.textPrimary,
                    fontSize: 10,
                  ),
                ),
              ]),
            ),
        ],
      ),
    );
  }
}

// ── Painter ─────────────────────────────────────────────────────

/// GF99 range (%) drawn over the chart height, with room below 0 for a tissue
/// that is under the ambient pressure.
const double _gf99AxisMin = -50;
const double _gf99AxisMax = 150;

/// What every layer of one [ProfileChartPainter.paint] call shares: where to
/// draw and how a sample maps to a position.
class _Plot {
  final Canvas canvas;

  /// The plot area, inside the margins that hold the axis labels.
  final Rect rect;

  /// Sample count.
  final int n;

  /// Depth (m) at the bottom of [rect].
  final double depthMax;

  /// The visible part of the dive, as fractions of the sample count.
  final double viewStart;
  final double viewSpan;

  const _Plot({
    required this.canvas,
    required this.rect,
    required this.n,
    required this.depthMax,
    required this.viewStart,
    required this.viewSpan,
  });

  /// Metres between the depth grid lines and labels, wider on a deep dive so
  /// a small chart doesn't get too many.
  double get depthStep => depthMax <= 30 ? 5.0 : depthMax <= 60 ? 10.0 : 20.0;

  /// When zoomed, only the visible fraction of the dive maps to the width.
  /// Samples outside it get an off-screen x, which the clip cuts off.
  double xOf(int i) {
    final frac = n > 1 ? i / (n - 1) : 0.0;
    return rect.left + ((frac - viewStart) / viewSpan) * rect.width;
  }

  double yDepth(double d) => rect.top + (d / depthMax) * rect.height;
  double yPpo2(double p) => rect.bottom - (p / _ppo2Max) * rect.height;
}

/// [CustomPainter] that performs all rendering for [ProfileChart].
///
/// Exposed as public so tests can access [shouldRepaint] directly.
class ProfileChartPainter extends CustomPainter {
  final SampleSet samples;
  final Set<TraceType> visibleTraces;
  final int? crosshairIndex;
  final List<double>? cellCalibration;
  final bool useSpeedColoredGraph;
  final List<DiveGasMix>? gasMixes;

  /// Pre-computed per-sample gas density (g/L). Non-null only when
  /// [TraceType.density] is in [visibleTraces] and gas-mix data is available.
  final Float32List? densitySeries;

  /// Pre-computed per-sample END (m). Non-null only when [TraceType.end] is
  /// in [visibleTraces] and gas-mix data is available.
  final Float32List? endSeries;

  /// Optional deco replay result. When non-null and [visibleTraces] contains
  /// [TraceType.gf99] or [TraceType.ceiling], the corresponding traces are
  /// painted on the chart.
  final DecoReplayResult? decoReplay;

  /// Sample index of the overhead turn; see [ProfileChart.turnIndex].
  final int? turnIndex;

  /// Viewport range as fractions of the total sample count (0.0–1.0).
  final double viewStart;
  final double viewEnd;

  /// Colours for the themed traces and grid.
  final ThemePalette palette;

  const ProfileChartPainter({
    required this.samples,
    required this.visibleTraces,
    required this.crosshairIndex,
    required this.palette,
    this.cellCalibration,
    this.useSpeedColoredGraph = true,
    this.gasMixes,
    this.densitySeries,
    this.endSeries,
    this.decoReplay,
    this.turnIndex,
    this.viewStart = 0.0,
    this.viewEnd = 1.0,
  });

  // ── shouldRepaint ──────────────────────────────────────────────

  @override
  bool shouldRepaint(ProfileChartPainter old) {
    return !identical(old.palette, palette) ||
        old.crosshairIndex != crosshairIndex ||
        !_setEquals(old.visibleTraces, visibleTraces) ||
        old.useSpeedColoredGraph != useSpeedColoredGraph ||
        !identical(old.samples, samples) ||
        !identical(old.gasMixes, gasMixes) ||
        !identical(old.densitySeries, densitySeries) ||
        !identical(old.endSeries, endSeries) ||
        !identical(old.decoReplay, decoReplay) ||
        old.turnIndex != turnIndex ||
        old.viewStart != viewStart ||
        old.viewEnd != viewEnd;
  }

  static bool _setEquals(Set<TraceType> a, Set<TraceType> b) {
    if (a.length != b.length) return false;
    for (final e in a) {
      if (!b.contains(e)) return false;
    }
    return true;
  }

  // ── paint ──────────────────────────────────────────────────────

  @override
  void paint(Canvas canvas, Size size) {
    if (samples.sampleCount == 0) return;

    final rect = ProfileChartGeometry.plotRect(size);
    if (rect.width <= 0 || rect.height <= 0) return;

    final plot = _Plot(
      canvas: canvas,
      rect: rect,
      n: samples.sampleCount,
      depthMax: _depthAxisMax(),
      viewStart: viewStart,
      viewSpan: viewEnd - viewStart,
    );

    // The order is the stacking order: later layers cover earlier ones.
    _paintDepthGrid(plot);

    canvas.save();
    canvas.clipRect(rect);
    _paintDecoStops(plot);
    _paintDepth(plot);
    _paintPpo2(plot);
    _paintSetpoint(plot);
    _paintWaterTemperature(plot);
    _paintTankPressures(plot);
    _paintCells(plot);
    _paintGasChangeMarkers(plot);
    _paintDensity(plot);
    _paintEnd(plot);
    _paintGf99(plot);
    _paintCeiling(plot);
    _paintOverheadTurn(plot);
    _paintCrosshair(plot);
    canvas.restore();

    // The axis labels sit in the margins, outside the clip.
    _paintDepthLabels(plot);
    _paintPpo2Labels(plot);
    _paintTimeLabels(plot);
  }

  /// The deepest sample rounded up to 5 m, and at least 10 m so a shallow
  /// dive doesn't fill the chart.
  double _depthAxisMax() {
    double maxDepth = 0.0;
    for (int i = 0; i < samples.sampleCount; i++) {
      if (samples.depthMeters[i] > maxDepth) maxDepth = samples.depthMeters[i];
    }
    return math.max(10.0, (maxDepth / 5.0).ceil() * 5.0);
  }

  // ── Layers, in paint order ─────────────────────────────────────

  /// Behind the clipped traces, one line per [_Plot.depthStep].
  void _paintDepthGrid(_Plot plot) {
    final gridPaint = Paint()
      ..color = palette.chartGrid
      ..strokeWidth = 1.0;

    var d = plot.depthStep;
    while (d <= plot.depthMax) {
      final y = plot.yDepth(d);
      plot.canvas.drawLine(
          Offset(plot.rect.left, y), Offset(plot.rect.right, y), gridPaint);
      d += plot.depthStep;
    }
  }

  /// The stops the computer logged, as a fill from the surface down to the
  /// stop. Where the replayed ceiling already allowed 3 m, the logged stop
  /// keeps its colour down to 3 m and is lighter below that: the computer still
  /// said 6 m, the maths allowed 3 m.
  void _paintDecoStops(_Plot plot) {
    if (!visibleTraces.contains(TraceType.deco)) return;
    bool hasAnyDeco = false;
    for (int i = 0; i < plot.n; i++) {
      if (samples.decoStopDepthMeters[i] > 0) {
        hasAnyDeco = true;
        break;
      }
    }
    if (!hasAnyDeco) return;

    final decoPaint = Paint()
      ..color = _decoColor.withValues(alpha: 0.15)
      ..style = PaintingStyle.fill;

    final lighter = decoReplay == null
        ? List<bool>.filled(plot.n, false)
        : shallowerStopAllowed(
            samples.decoStopDepthMeters, decoReplay!.ceilingMeters, plot.n);
    final decoPath = Path();
    decoPath.moveTo(plot.xOf(0), plot.rect.top);
    for (int i = 0; i < plot.n; i++) {
      final stop = samples.decoStopDepthMeters[i];
      final shown = lighter[i] ? _shallowStopMeters : stop;
      decoPath.lineTo(
          plot.xOf(i), stop > 0 ? plot.yDepth(shown) : plot.rect.top);
    }
    decoPath.lineTo(plot.xOf(plot.n - 1), plot.rect.top);
    decoPath.close();
    plot.canvas.drawPath(decoPath, decoPaint);

    // One band per run of lighter samples, between 3 m and the stop.
    final bandPath = Path();
    var i = 0;
    while (i < plot.n) {
      if (!lighter[i]) {
        i++;
        continue;
      }
      final start = i;
      while (i < plot.n && lighter[i]) {
        i++;
      }
      final end = i - 1;
      bandPath.moveTo(plot.xOf(start), plot.yDepth(_shallowStopMeters));
      for (var j = start; j <= end; j++) {
        bandPath.lineTo(
            plot.xOf(j), plot.yDepth(samples.decoStopDepthMeters[j]));
      }
      bandPath.lineTo(plot.xOf(end), plot.yDepth(_shallowStopMeters));
      bandPath.close();
    }
    plot.canvas.drawPath(
      bandPath,
      Paint()
        ..color = _decoColor.withValues(alpha: 0.06)
        ..style = PaintingStyle.fill,
    );
  }

  /// The depth fill and, on top of it, the depth trace.
  void _paintDepth(_Plot plot) {
    final fillPaint = Paint()
      ..color = palette.chartTraceDepth.withValues(alpha: 0.10)
      ..style = PaintingStyle.fill;

    final fillPath = Path();
    fillPath.moveTo(plot.xOf(0), plot.rect.bottom);
    fillPath.lineTo(plot.xOf(0), plot.yDepth(samples.depthMeters[0]));
    for (int i = 1; i < plot.n; i++) {
      fillPath.lineTo(plot.xOf(i), plot.yDepth(samples.depthMeters[i]));
    }
    fillPath.lineTo(plot.xOf(plot.n - 1), plot.rect.bottom);
    fillPath.close();
    plot.canvas.drawPath(fillPath, fillPaint);

    if (useSpeedColoredGraph) {
      // Per-segment line pieces, coloured by local vertical speed.
      final segPaint = Paint()
        ..strokeWidth = 2.0
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
      final mpmPerSample = 60000.0 / samples.sampleIntervalMs;
      const anchors = _vSpeedAnchors;
      for (int i = 1; i < plot.n; i++) {
        final rate =
            (samples.depthMeters[i] - samples.depthMeters[i - 1]) *
                mpmPerSample;
        segPaint.color = _colorForRate(rate, anchors);
        plot.canvas.drawLine(
          Offset(plot.xOf(i - 1), plot.yDepth(samples.depthMeters[i - 1])),
          Offset(plot.xOf(i), plot.yDepth(samples.depthMeters[i])),
          segPaint,
        );
      }
    } else {
      final strokePaint = Paint()
        ..color = palette.chartTraceDepth
        ..strokeWidth = 2.0
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
      final strokePath = Path();
      strokePath.moveTo(plot.xOf(0), plot.yDepth(samples.depthMeters[0]));
      for (int i = 1; i < plot.n; i++) {
        strokePath.lineTo(plot.xOf(i), plot.yDepth(samples.depthMeters[i]));
      }
      plot.canvas.drawPath(strokePath, strokePaint);
    }
  }

  /// The loop ppO₂, on its own axis (labels on the right).
  void _paintPpo2(_Plot plot) {
    if (!visibleTraces.contains(TraceType.ppo2)) return;
    _drawSolidTrace(
      plot,
      samples.ppo2Bar,
      plot.yPpo2,
      palette.chartTracePpo2,
      1.5,
    );
  }

  /// Dashed, so it stays apart from the measured ppO₂ on the same axis.
  void _paintSetpoint(_Plot plot) {
    if (!visibleTraces.contains(TraceType.setpoint)) return;
    _drawDashedTrace(
      plot,
      samples.setpointBar,
      plot.yPpo2,
      palette.chartTraceSetpoint,
      1.0,
    );
  }

  /// Fixed 0–35 °C scale (extended only if the dive itself exceeds those
  /// bounds). Auto-scaling to the per-dive range made a 2 °C swing fill the
  /// entire chart height and dominate the visual hierarchy; a fixed scale puts
  /// the trace in a calmer band that reflects the actual temperature variation.
  /// Min + max are annotated inline so the diver can read values without
  /// summoning the crosshair scrubber.
  void _paintWaterTemperature(_Plot plot) {
    if (!visibleTraces.contains(TraceType.waterTemp) ||
        samples.temperatureCelsius.isEmpty) {
      return;
    }
    double tMin = double.infinity;
    double tMax = double.negativeInfinity;
    int iMin = 0;
    int iMax = 0;
    for (var i = 0; i < plot.n; i++) {
      final t = samples.temperatureCelsius[i];
      if (t < tMin) {
        tMin = t;
        iMin = i;
      }
      if (t > tMax) {
        tMax = t;
        iMax = i;
      }
    }
    if (!tMin.isFinite || !tMax.isFinite) return;

    final yLo = math.min(0.0, tMin - 1.0);
    final yHi = math.max(35.0, tMax + 1.0);
    final tRange = yHi - yLo;
    double yTemp(double c) =>
        plot.rect.bottom - ((c - yLo) / tRange) * plot.rect.height;
    _drawSolidTrace(
      plot,
      samples.temperatureCelsius,
      yTemp,
      DataColors.waterTemp,
      1.5,
    );
    // Annotate min + max temps so the chart is readable without
    // the crosshair. Skip when the dive has effectively no
    // temperature variation (< 0.5 °C — typically a sensor that
    // didn't equilibrate); the two labels would just overprint
    // each other.
    if ((tMax - tMin) >= 0.5) {
      final labelStyle = TextStyle(
        color: DataColors.waterTemp,
        fontSize: 9,
        fontFeatures: const [FontFeature.tabularFigures()],
      );
      // Max label sits ABOVE the warmest point; min label sits
      // BELOW the coldest. Clamp to chart bounds so labels that
      // fall near the top/bottom edges don't get clipped.
      _drawTempLabel(
        plot,
        '${tMax.toStringAsFixed(0)}°C',
        plot.xOf(iMax),
        yTemp(tMax) - 12,
        labelStyle,
      );
      _drawTempLabel(
        plot,
        '${tMin.toStringAsFixed(0)}°C',
        plot.xOf(iMin),
        yTemp(tMin) + 4,
        labelStyle,
      );
    }
  }

  /// One trace per tank on a fixed 0–[_tankBarMax] scale. A tank that never
  /// sent a pressure is skipped, or it would draw a line along the bottom.
  void _paintTankPressures(_Plot plot) {
    if (!visibleTraces.contains(TraceType.tanks) ||
        samples.tankPressuresBar.isEmpty) {
      return;
    }
    double yTank(double bar) =>
        plot.rect.bottom - (bar / _tankBarMax) * plot.rect.height;
    for (var t = 0; t < samples.tankPressuresBar.length; t++) {
      final ch = samples.tankPressuresBar[t];
      var anyNonZero = false;
      for (var i = 0; i < plot.n; i++) {
        if (ch[i] > 0) {
          anyNonZero = true;
          break;
        }
      }
      if (!anyNonZero) continue;
      _drawSolidTrace(
        plot,
        ch,
        yTank,
        DataColors.tanks[t % DataColors.tanks.length],
        1.5,
      );
    }
  }

  /// Raw mV → ppO₂ (bar) through the per-cell calibration, so the cells share
  /// the ppO₂ axis; falls back to a Petrel default when calibration is missing
  /// or invalid.
  void _paintCells(_Plot plot) {
    if (!visibleTraces.contains(TraceType.cells)) return;
    final cal = cellCalibration;
    double calOf(int idx) {
      if (cal == null || idx >= cal.length) return _defaultCellCal;
      final c = cal[idx];
      return (c > 0) ? c : _defaultCellCal;
    }

    final c0 = calOf(0);
    final c1 = calOf(1);
    final c2 = calOf(2);
    _drawSolidTrace(plot, samples.cellMv0,
        (mv) => plot.yPpo2(mv * c0), palette.cell1, 1.0);
    _drawSolidTrace(plot, samples.cellMv1,
        (mv) => plot.yPpo2(mv * c1), palette.cell2, 1.0);
    _drawSolidTrace(plot, samples.cellMv2,
        (mv) => plot.yPpo2(mv * c2), palette.cell3, 1.0);
  }

  /// A labelled line at every switch. Leaving the diluent for a gas that isn't
  /// one is a bailout, and gets the danger colour.
  void _paintGasChangeMarkers(_Plot plot) {
    if (!visibleTraces.contains(TraceType.gasChanges) ||
        (gasMixes?.isEmpty ?? true) ||
        samples.gasMixIndex.isEmpty) {
      return;
    }
    final mixes = gasMixes!;
    final indices = samples.gasMixIndex;
    if (indices.length < 2 || plot.n < 2) return;

    final hasDiluent = mixes.any((m) => m.isDiluent);

    final transitions = <int>[];
    final limit = plot.n < indices.length ? plot.n : indices.length;
    for (var i = 1; i < limit; i++) {
      if (indices[i] != indices[i - 1]) transitions.add(i);
    }
    if (transitions.isEmpty) return;

    const labelStyleNormal = TextStyle(
      color: SafetyColors.onAlert,
      fontSize: 9,
      fontWeight: FontWeight.w500,
    );
    const labelStyleBailout = TextStyle(
      color: SafetyColors.onAlert,
      fontSize: 9,
      fontWeight: FontWeight.bold,
    );

    // Stack labels vertically when their boxes would overlap. We track
    // the right edge of the last-placed label per row and pick the
    // lowest row where the new box's left edge starts past it.
    final rowRightEdges = <double>[];
    const rowSpacing = 2.0;

    for (final i in transitions) {
      final newIdx = indices[i];
      if (newIdx >= mixes.length) continue;
      final newMix = mixes[newIdx];
      final isBailout = hasDiluent && !newMix.isDiluent;

      final color = isBailout ? _bailoutColor : _gasChangeColor;
      final x = plot.xOf(i);

      final linePaint = Paint()
        ..color = color.withValues(alpha: isBailout ? 0.7 : 0.5)
        ..strokeWidth = isBailout ? 2.0 : 1.2;
      plot.canvas.drawLine(
        Offset(x, plot.rect.top),
        Offset(x, plot.rect.bottom),
        linePaint,
      );

      final label = isBailout
          ? '⚠ ${formatDiveGasMix(newMix)}'
          : formatDiveGasMix(newMix);
      final span = TextSpan(
        text: label,
        style: isBailout ? labelStyleBailout : labelStyleNormal,
      );
      final tp = TextPainter(text: span, textDirection: TextDirection.ltr)
        ..layout();
      const padX = 3.0;
      const padY = 1.5;
      final boxWidth = tp.width + 2 * padX;
      final boxHeight = tp.height + 2 * padY;
      var boxLeft = x - boxWidth / 2;
      if (boxLeft < plot.rect.left) boxLeft = plot.rect.left;
      if (boxLeft + boxWidth > plot.rect.right) {
        boxLeft = plot.rect.right - boxWidth;
      }

      var row = 0;
      while (row < rowRightEdges.length && rowRightEdges[row] > boxLeft) {
        row++;
      }
      if (row == rowRightEdges.length) {
        rowRightEdges.add(boxLeft + boxWidth);
      } else {
        rowRightEdges[row] = boxLeft + boxWidth;
      }

      final boxTop = plot.rect.top + 2 + row * (boxHeight + rowSpacing);
      final boxRect =
          Rect.fromLTWH(boxLeft, boxTop, boxWidth, boxHeight);
      plot.canvas.drawRRect(
        RRect.fromRectAndRadius(boxRect, const Radius.circular(2)),
        Paint()..color = color.withValues(alpha: 0.85),
      );
      tp.paint(plot.canvas, Offset(boxLeft + padX, boxTop + padY));
    }
  }

  /// Density and END are only meaningful while the diver is in the water —
  /// once they surface, the traces collapse to surface values and visually
  /// run off into post-dive logging time. Those samples are skipped.
  bool _isUnderwater(int i) => samples.depthMeters[i] >= _surfaceDepthM;

  /// Mapped to an implicit 0–[_densityGLMax] g/L scale on the same vertical
  /// space as the depth trace, denser is lower. Each segment is colour-coded by
  /// its density band.
  void _paintDensity(_Plot plot) {
    final ds = densitySeries;
    if (ds == null || ds.length < 2) return;
    double yDensity(double gl) =>
        plot.rect.top + (gl / _densityGLMax) * plot.rect.height;
    final segPaint = Paint()
      ..strokeWidth = 1.6
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    for (var i = 1; i < ds.length && i < plot.n; i++) {
      if (!_isUnderwater(i - 1) || !_isUnderwater(i)) continue;
      final d0 = ds[i - 1];
      final d1 = ds[i];
      if (d0.isNaN || d1.isNaN) continue;
      segPaint.color = _colorForDensityBand(densityBand((d0 + d1) / 2));
      plot.canvas.drawLine(
        Offset(plot.xOf(i - 1), yDensity(d0)),
        Offset(plot.xOf(i), yDensity(d1)),
        segPaint,
      );
    }
  }

  /// END ≤ current depth so the trace draws above (shallower than) the depth
  /// fill. Shares the depth y-axis scale.
  void _paintEnd(_Plot plot) {
    final es = endSeries;
    if (es == null || es.length < 2) return;
    final segPaint = Paint()
      ..strokeWidth = 1.6
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    for (var i = 1; i < es.length && i < plot.n; i++) {
      if (!_isUnderwater(i - 1) || !_isUnderwater(i)) continue;
      final e0 = es[i - 1];
      final e1 = es[i];
      if (e0.isNaN || e1.isNaN) continue;
      segPaint.color = _colorForEndBand(endBand((e0 + e1) / 2));
      plot.canvas.drawLine(
        Offset(plot.xOf(i - 1), plot.yDepth(e0)),
        Offset(plot.xOf(i), plot.yDepth(e1)),
        segPaint,
      );
    }
  }

  /// ZHL-16C gives a signed series with the gassing direction; VPM-B only has
  /// the one floored at 0.
  void _paintGf99(_Plot plot) {
    final replay = decoReplay;
    if (replay == null || !visibleTraces.contains(TraceType.gf99)) return;
    final signedGf = replay.gf99SignedSeries;
    final onGassing = replay.gf99OnGassing;
    if (signedGf != null && onGassing != null) {
      _paintSignedGf99(plot, signedGf, onGassing);
    } else {
      _paintUnsignedGf99(plot, replay.gf99Series);
    }
  }

  /// -50% at the bottom of the plot, 150% at the top, a faint baseline at 0%,
  /// red while the leading tissue on-gasses and green while it off-gasses.
  void _paintSignedGf99(
      _Plot plot, Float32List signedGf, Uint8List onGassing) {
    double yGf(double v) =>
        plot.rect.top +
        (1 - ((v - _gf99AxisMin) / (_gf99AxisMax - _gf99AxisMin))
                .clamp(0.0, 1.0)) *
            plot.rect.height;
    final y0 = yGf(0);
    plot.canvas.drawLine(
      Offset(plot.rect.left, y0),
      Offset(plot.rect.right, y0),
      Paint()
        ..color = DataColors.gf99OffGassing.withValues(alpha: 0.25)
        ..strokeWidth = 1.0,
    );
    final gfPaint = Paint()
      ..strokeWidth = 1.6
      ..style = PaintingStyle.stroke;
    for (var i = 1; i < signedGf.length && i < plot.n; i++) {
      if (signedGf[i - 1].isNaN || signedGf[i].isNaN) continue;
      gfPaint.color = onGassing[i] == 1
          ? DataColors.gf99OnGassing
          : DataColors.gf99OffGassing;
      plot.canvas.drawLine(Offset(plot.xOf(i - 1), yGf(signedGf[i - 1])),
          Offset(plot.xOf(i), yGf(signedGf[i])), gfPaint);
    }
  }

  /// 0% at the bottom of the plot, 150% at the top, violet.
  void _paintUnsignedGf99(_Plot plot, Float32List s) {
    double yGf(double v) =>
        plot.rect.top + (1 - (v / 150.0).clamp(0.0, 1.0)) * plot.rect.height;
    final gfPaint = Paint()
      ..color = DataColors.gf99
      ..strokeWidth = 1.6
      ..style = PaintingStyle.stroke;
    for (var i = 1; i < s.length && i < plot.n; i++) {
      if (s[i - 1].isNaN || s[i].isNaN) continue;
      final x0 = plot.xOf(i - 1);
      final x1 = plot.xOf(i);
      plot.canvas.drawLine(
          Offset(x0, yGf(s[i - 1])), Offset(x1, yGf(s[i])), gfPaint);
    }
  }

  /// The replayed ceiling. Shares the depth y-axis. Amber line. Only drawn
  /// where ceiling > 0 (skips no-stop samples).
  void _paintCeiling(_Plot plot) {
    final replay = decoReplay;
    if (replay == null || !visibleTraces.contains(TraceType.ceiling)) return;
    final s = replay.ceilingMeters;
    final ceilPaint = Paint()
      ..color = DataColors.ceiling
      ..strokeWidth = 1.6
      ..style = PaintingStyle.stroke;
    for (var i = 1; i < s.length && i < plot.n; i++) {
      if (s[i - 1] <= 0 || s[i] <= 0) continue;
      final x0 = plot.xOf(i - 1);
      final x1 = plot.xOf(i);
      final y0 = plot.yDepth(s[i - 1]);
      final y1 = plot.yDepth(s[i]);
      plot.canvas.drawLine(Offset(x0, y0), Offset(x1, y1), ceilPaint);
    }
  }

  /// A dot on the depth trace, ringed so it shows on the trace colours.
  void _paintOverheadTurn(_Plot plot) {
    final ti = turnIndex;
    if (ti == null || ti < 0 || ti >= plot.n) return;
    final c = Offset(plot.xOf(ti), plot.yDepth(samples.depthMeters[ti]));
    plot.canvas.drawCircle(c, 5, Paint()..color = palette.textPrimary);
    plot.canvas.drawCircle(
        c,
        5,
        Paint()
          ..color = palette.chartGrid
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5);
  }

  /// Last of the clipped layers, so no trace hides it.
  void _paintCrosshair(_Plot plot) {
    if (crosshairIndex == null) return;
    final ci = crosshairIndex!.clamp(0, plot.n - 1);
    final x = plot.xOf(ci);
    final crossPaint = Paint()
      ..color = palette.textPrimary.withValues(alpha: 0.5)
      ..strokeWidth = 1.0;
    plot.canvas.drawLine(
        Offset(x, plot.rect.top), Offset(x, plot.rect.bottom), crossPaint);
  }

  // ── Trace helpers ──────────────────────────────────────────────

  Color _colorForRate(
      double mPerMin, List<({double speed, Color color})> anchors) {
    if (mPerMin <= anchors.first.speed) {
      return anchors.first.color;
    }
    if (mPerMin >= anchors.last.speed) {
      return anchors.last.color;
    }
    for (var i = 0; i < anchors.length - 1; i++) {
      final a = anchors[i];
      final b = anchors[i + 1];
      if (mPerMin >= a.speed && mPerMin <= b.speed) {
        final t = (mPerMin - a.speed) / (b.speed - a.speed);
        return Color.lerp(a.color, b.color, t)!;
      }
    }
    return DataColors.speedCalm;
  }

  void _drawSolidTrace(
    _Plot plot,
    Float32List data,
    double Function(double) yOf,
    Color color,
    double width,
  ) {
    if (plot.n == 0) return;
    final paint = Paint()
      ..color = color
      ..strokeWidth = width
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    plot.canvas
        .drawPath(buildBrokenTracePath(data, plot.n, plot.xOf, yOf), paint);
  }

  void _drawDashedTrace(
    _Plot plot,
    Float32List data,
    double Function(double) yOf,
    Color color,
    double width,
  ) {
    if (plot.n == 0) return;
    final paint = Paint()
      ..color = color
      ..strokeWidth = width
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.butt;

    final fullPath = buildBrokenTracePath(data, plot.n, plot.xOf, yOf);

    // Materialise as dashes: 6px on, 4px off.
    const dashOn = 6.0;
    const dashOff = 4.0;
    final dashedPath = Path();

    for (final metric in fullPath.computeMetrics()) {
      double distance = 0.0;
      bool drawing = true;
      while (distance < metric.length) {
        final segLen = drawing ? dashOn : dashOff;
        final end = math.min(distance + segLen, metric.length);
        if (drawing) {
          dashedPath.addPath(
            metric.extractPath(distance, end),
            Offset.zero,
          );
        }
        distance = end;
        drawing = !drawing;
      }
    }

    plot.canvas.drawPath(dashedPath, paint);
  }

  // ── Label helpers ──────────────────────────────────────────────

  void _paintDepthLabels(_Plot plot) {
    final style = TextStyle(
      color: palette.textSecondary,
      fontSize: 9,
      fontFeatures: [FontFeature.tabularFigures()],
    );

    var d = plot.depthStep;
    while (d <= plot.depthMax) {
      final y = plot.yDepth(d);
      final span = TextSpan(text: '${d.toInt()}m', style: style);
      final tp = TextPainter(text: span, textDirection: TextDirection.ltr)
        ..layout();
      tp.paint(plot.canvas,
          Offset(plot.rect.left - tp.width - 3, y - tp.height / 2));
      d += plot.depthStep;
    }
  }

  /// Paint a single `NN°C` annotation centred horizontally on
  /// (`x`, `y`), clamped so it never overflows the chart edges. Used
  /// to mark the min + max temperatures on the watertemp trace.
  void _drawTempLabel(
    _Plot plot,
    String text,
    double x,
    double y,
    TextStyle style,
  ) {
    final span = TextSpan(text: text, style: style);
    final tp = TextPainter(text: span, textDirection: TextDirection.ltr)
      ..layout();
    var left = x - tp.width / 2;
    if (left < plot.rect.left) left = plot.rect.left;
    if (left + tp.width > plot.rect.right) left = plot.rect.right - tp.width;
    var top = y;
    if (top < plot.rect.top) top = plot.rect.top;
    if (top + tp.height > plot.rect.bottom) top = plot.rect.bottom - tp.height;
    tp.paint(plot.canvas, Offset(left, top));
  }

  void _paintPpo2Labels(_Plot plot) {
    if (!visibleTraces.contains(TraceType.ppo2) &&
        !visibleTraces.contains(TraceType.setpoint) &&
        !visibleTraces.contains(TraceType.cells)) {
      return;
    }
    final style = TextStyle(
      color: palette.textSecondary,
      fontSize: 9,
      fontFeatures: [FontFeature.tabularFigures()],
    );
    for (final ppo2 in [0.5, 1.0, 1.5, 2.0]) {
      final y = plot.yPpo2(ppo2);
      final span = TextSpan(text: ppo2.toStringAsFixed(1), style: style);
      final tp = TextPainter(text: span, textDirection: TextDirection.ltr)
        ..layout();
      tp.paint(plot.canvas, Offset(plot.rect.right + 3, y - tp.height / 2));
    }
  }

  void _paintTimeLabels(_Plot plot) {
    final style = TextStyle(
      color: palette.textSecondary,
      fontSize: 9,
      fontFeatures: [FontFeature.tabularFigures()],
    );
    final totalSeconds = plot.n * (samples.sampleIntervalMs / 1000.0);

    // Show ~4 time labels.
    const labelCount = 4;
    for (int k = 0; k <= labelCount; k++) {
      final frac = k / labelCount;
      final secs = (totalSeconds * frac).round();
      final mins = secs ~/ 60;
      final x = plot.rect.left + frac * plot.rect.width;
      final label = '${mins}m';
      final span = TextSpan(text: label, style: style);
      final tp = TextPainter(text: span, textDirection: TextDirection.ltr)
        ..layout();
      tp.paint(plot.canvas, Offset(x - tp.width / 2, plot.rect.bottom + 4));
    }
  }
}
