import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:material_ui/material_ui.dart';
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;
import 'package:subsurface_core/data/models/sample_set.dart';

import '../../../analysis/bailout/bailout_carry_resolver.dart'
    show isCcrDiveMode;
import '../../../analysis/breathed_gas_series.dart'
    show effectiveSurfacePressureMbar;
import '../../../analysis/deco/replay_result.dart';
import '../../../data/db/database.dart';
import '../../notifiers/dive_annotations_notifier.dart';
import '../../notifiers/settings_notifier.dart';
import '../../theme/tokens.dart';
import '../../util/dive_computer_labels.dart';
import '../../widgets/crosshair_overlay.dart';
import '../../widgets/crosshair_tooltip.dart';
import '../../widgets/profile_chart.dart';
import '../../widgets/trace_segmented_bar.dart';
import 'dive_detail_inputs.dart';

/// Opens the fullscreen chart on what the inline chart shows.
typedef OpenFullscreenChart = void Function({
  required SampleSet samples,
  required Set<TraceType> visibleTraces,
  required List<DiveGasMix>? gasMixes,
  required bool useSpeedColored,
  required DecoReplayResult? decoReplay,
});

/// The dive profile with its crosshair, the deco algorithm picker and the
/// trace switches. Redraws by itself when a setting changes.
class DiveProfilePanel extends StatelessWidget {
  const DiveProfilePanel({
    super.key,
    required this.dive,
    required this.samples,
    required this.crosshairIndex,
    required this.cellsBySlot,
    required this.mappedCylinders,
    required this.turnIndex,
    required this.annotationsNotifier,
    required this.settingsNotifier,
    required this.replayDeco,
    required this.onCrosshairChanged,
    required this.onCrosshairReleased,
    required this.onOpenFullscreen,
  });

  /// Synthetic for a merged dive. Its id is not used here.
  final Dive dive;
  final SampleSet samples;

  /// The sample under the crosshair, or null when there is none.
  final int? crosshairIndex;

  /// The oxygen cells in use on the day of the dive, by slot.
  final Map<int, OxygenCell> cellsBySlot;

  /// The cylinder mapped to each pressure channel; empty without mappings.
  final Map<int, Cylinder> mappedCylinders;

  /// The sample where an overhead CCR dive turned, marked on the chart. Null
  /// with the overhead switch off, or when no turn was found.
  final int? turnIndex;

  /// Holds the deco algorithm picked for this dive.
  final DiveAnnotationsNotifier annotationsNotifier;
  final SettingsNotifier settingsNotifier;
  final ReplayDeco replayDeco;
  final ValueChanged<int> onCrosshairChanged;
  final VoidCallback onCrosshairReleased;
  final OpenFullscreenChart onOpenFullscreen;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: settingsNotifier,
      builder: (context, _) {
        var visibleTraces = settingsNotifier.visibleTraces;
        // Another brand's dive has no cell millivolts: its mV channels are
        // zero-filled, so the Cells trace and its tooltip rows would show
        // flat zeros.
        if (!isShearwaterDive(dive) && !_hasCellMv(samples)) {
          visibleTraces = {
            for (final t in visibleTraces)
              if (t != TraceType.cells) t,
          };
        }
        return Column(
          children: [
            SizedBox(
              height: _chartHeight(context),
              child: _chart(visibleTraces),
            ),
            _algorithmRow(context),
            TraceSegmentedBar(
                visibleTraces: visibleTraces,
                onToggle: settingsNotifier.toggleTrace),
          ],
        );
      },
    );
  }

  /// In PHONE landscape the user is here to study the graph — let the chart
  /// fill most of the viewport height instead of being clipped to 250 dp.
  /// 250 dp keeps room for the cards below. Guard on phone: desktop/tablet
  /// windows also report Orientation.landscape (width > height), and there
  /// the fill-height branch made the chart absurdly tall and pushed the trace
  /// toggles + cards off-screen.
  double _chartHeight(BuildContext context) {
    final mq = MediaQuery.of(context);
    final isMobile = defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.android;
    final isPhone = isMobile && mq.size.shortestSide < 600;
    final isPhoneLandscape =
        isPhone && mq.orientation == Orientation.landscape;
    return isPhoneLandscape
        ? (mq.size.height - 160).clamp(240.0, 600.0)
        : 250.0;
  }

  Widget _chart(Set<TraceType> visibleTraces) {
    final useSpeedColored = settingsNotifier.useSpeedColoredGraph;
    final crosshairIndex = this.crosshairIndex;
    return LayoutBuilder(builder: (context, constraints) {
      final gasMixes = decodeDiveGasMixes(dive);
      final decoReplay = replayDeco(samples, gasMixes);
      return CrosshairOverlay(
        sampleCount: samples.sampleCount,
        chartLeftPad: ProfileChartGeometry.leftPad,
        chartRightPad: ProfileChartGeometry.rightPad,
        onIndexChanged: onCrosshairChanged,
        onRelease: onCrosshairReleased,
        child: Stack(children: [
          ProfileChart(
              samples: samples,
              visibleTraces: visibleTraces,
              crosshairIndex: crosshairIndex,
              cellsBySlot: cellsBySlot,
              tanks: decodeDiveTanks(dive),
              mappedCylinders: mappedCylinders,
              gasMixes: gasMixes,
              useSpeedColoredGraph: useSpeedColored,
              endCountsOxygen: settingsNotifier.endCountsOxygen,
              isCcr: isCcrDiveMode(dive.diveMode),
              surfacePressureMbar:
                  effectiveSurfacePressureMbar(dive.atmosphericPressureMbar),
              decoReplay: decoReplay,
              turnIndex: turnIndex),
          // Fullscreen affordance — zoom/pan live in the dedicated fullscreen
          // route (no TabBarView gesture conflict). See #24.
          Positioned(
            top: 2,
            right: ProfileChartGeometry.rightPad + 4,
            child: Material(
              color: Colors.transparent,
              child: IconButton(
                tooltip: 'Fullscreen',
                visualDensity: VisualDensity.compact,
                iconSize: 18,
                icon: Icon(Icons.fullscreen,
                    color: context.palette.textSecondary),
                onPressed: () => onOpenFullscreen(
                  samples: samples,
                  visibleTraces: visibleTraces,
                  gasMixes: gasMixes,
                  useSpeedColored: useSpeedColored,
                  decoReplay: decoReplay,
                ),
              ),
            ),
          ),
          if (crosshairIndex != null)
            CrosshairTooltip(
              samples: samples,
              sampleIndex: crosshairIndex,
              visibleTraces: visibleTraces,
              chartX: ProfileChartGeometry.xAt(
                  crosshairIndex / (samples.sampleCount - 1),
                  constraints.maxWidth),
              chartWidth: constraints.maxWidth,
              cellsBySlot: cellsBySlot,
              tanks: decodeDiveTanks(dive),
              mappedCylinders: mappedCylinders,
              gasMixes: decodeDiveGasMixes(dive),
              decoReplay: decoReplay,
              gfHigh: effectiveGfHigh(dive, settingsNotifier),
            ),
        ]),
      );
    });
  }

  Widget _algorithmRow(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Row(
        children: [
          Text(
            'Algorithm:',
            style: TextStyle(
              fontSize: 12,
              color: Theme.of(context).colorScheme.outlineVariant,
            ),
          ),
          const SizedBox(width: 8),
          AnimatedBuilder(
            animation: annotationsNotifier,
            builder: (context, _) {
              return DropdownButton<String>(
                value: annotationsNotifier.displayDecoAlgorithm,
                isDense: true,
                underline: const SizedBox.shrink(),
                items: const [
                  DropdownMenuItem(value: 'zhl16c', child: Text('ZHL-16C')),
                  DropdownMenuItem(value: 'vpmb', child: Text('VPM-B')),
                ],
                onChanged: (v) {
                  if (v != null) {
                    annotationsNotifier.setDisplayDecoAlgorithm(v);
                  }
                },
              );
            },
          ),
        ],
      ),
    );
  }
}

/// Whether any of the three raw cell-millivolt channels carries a reading.
bool _hasCellMv(SampleSet s) {
  for (final ch in [s.cellMv0, s.cellMv1, s.cellMv2]) {
    for (final v in ch) {
      if (v != 0) return true;
    }
  }
  return false;
}
