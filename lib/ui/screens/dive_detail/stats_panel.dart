import 'package:material_ui/material_ui.dart';
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix, DiveTank;
import 'package:subsurface_core/data/models/sample_set.dart';
import 'package:subsurface_core/data/sample_codec/active_per_mix.dart';
import 'package:subsurface_core/data/sample_codec/dive_stats.dart';
import 'package:subsurface_core/shearwater/parser/parsed_dive.dart' show TankUsage;

import '../../../analysis/bailout/bailout_carry_resolver.dart'
    show isCcrDiveMode;
import '../../../analysis/breathed_gas_series.dart';
import '../../../analysis/end.dart';
import '../../../analysis/gas_density.dart';
import '../../../analysis/gas_naming.dart';
import '../../../data/db/database.dart';
import '../../components/stat_tile.dart';
import '../../notifiers/settings_notifier.dart';
import '../../theme/gf_color.dart';
import '../../theme/safety_colors.dart';
import '../../theme/tokens.dart';
import '../../util/format.dart';
import '../../util/tank_labels.dart';
import 'dive_detail_inputs.dart';

/// The dive's numbers under the profile: average ppO2 (bar), peak CNS, OTU,
/// average temperature (°C), vertical speed (m/min), diluent, tank pressures
/// (bar), scrubber stack time, peak gas density (g/L) and END (m), surface and
/// peak GF99 (%), time in deco and peak TTS (min).
///
/// A tile without data is left out or shows an em dash. Not subscribed to
/// [settingsNotifier]: the numbers follow a setting when the screen rebuilds.
class DiveStatsPanel extends StatelessWidget {
  const DiveStatsPanel({
    super.key,
    required this.dive,
    required this.samples,
    required this.mappedCylinders,
    required this.settingsNotifier,
    required this.replayDeco,
  });

  /// Synthetic for a merged dive. Its id is not used here.
  final Dive dive;
  final SampleSet samples;

  /// The cylinder mapped to each pressure channel, for the tank labels. Empty
  /// when the dive computer has no mappings; the logged labels show then.
  final Map<int, Cylinder> mappedCylinders;
  final SettingsNotifier settingsNotifier;
  final ReplayDeco replayDeco;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final n = samples.sampleCount;
    final ppo2Stats = minAvgMax(samples.ppo2Bar, n);
    final tempStats = minAvgMax(samples.temperatureCelsius, n);
    var maxCns = 0.0;
    for (var i = 0; i < n; i++) {
      if (samples.cns[i] > maxCns) maxCns = samples.cns[i];
    }
    final gasMixes = decodeDiveGasMixes(dive);
    final activeByMix = activeSecondsPerMix(
      gasMixIndexes: samples.gasMixIndex,
      sampleCount: samples.sampleCount,
      sampleIntervalMs: samples.sampleIntervalMs,
    );
    final gasLabel = _activeDiluentLabel(gasMixes, activeByMix);

    final otu = computeOtu(
      ppo2Bar: samples.ppo2Bar,
      sampleCount: samples.sampleCount,
      sampleIntervalMs: samples.sampleIntervalMs,
    );
    final showOtu = otu > 0;

    final vSpeed = verticalSpeedExtremes(
      depthMeters: samples.depthMeters,
      sampleCount: samples.sampleCount,
      sampleIntervalMs: samples.sampleIntervalMs,
    );
    final timeInDecoSec = totalTimeInDecoSeconds(
      decoStopDepthMeters: samples.decoStopDepthMeters,
      depthMeters: samples.depthMeters,
      sampleCount: samples.sampleCount,
      sampleIntervalMs: samples.sampleIntervalMs,
    );
    final peakTtsSec = peakTtsSeconds(
      ttsSeconds: samples.ttsSeconds,
      sampleCount: samples.sampleCount,
    );
    final showDeco = timeInDecoSec > 0;
    var deepestStopM = 0.0; // for the Deco tile hint
    for (var i = 0; i < n; i++) {
      final d = samples.decoStopDepthMeters[i];
      if (!d.isNaN && d > deepestStopM) deepestStopM = d;
    }

    final gasSeries = BreathedGasSeries(
      samples: samples,
      gasMixes: gasMixes,
      isCcr: isCcrDiveMode(dive.diveMode),
      endCountsOxygen: settingsNotifier.endCountsOxygen,
      surfacePressureMbar:
          effectiveSurfacePressureMbar(dive.atmosphericPressureMbar),
    );
    var maxDensity = 0.0;
    for (final d in gasSeries.density) {
      if (!d.isNaN && d > maxDensity) maxDensity = d;
    }
    var maxEnd = 0.0;
    for (final e in gasSeries.end) {
      if (!e.isNaN && e > maxEnd) maxEnd = e;
    }

    // Run replay to get Surface GF + Max GF. Uses the same cached engine
    // instance as the chart (the screen's), so no redundant computation when
    // the chart has already run the replay for the same key.
    final decoReplay = replayDeco(samples, gasMixes);
    final surfaceGf = decoReplay.surfaceGfFinal;
    final maxGf = decoReplay.maxGf99;

    // Amber above the effective GF high, red above the M-value. Peak GF99
    // is the number to judge against GF high; SurfGF is the end-of-dive
    // value.
    Color colourForGf(double gf) =>
        gfBandColor(gf, gfHigh: effectiveGfHigh(dive, settingsNotifier));

    Color colourForDensityValue(double v) => switch (densityBand(v)) {
          DensityBand.green => SafetyColors.bandSafe,
          DensityBand.orange => SafetyColors.bandCaution,
          DensityBand.red => SafetyColors.bandOver,
        };
    Color colourForEndValue(double v) => switch (endBand(v)) {
          EndBand.green => SafetyColors.bandSafe,
          EndBand.orange => SafetyColors.bandCaution,
          EndBand.red => SafetyColors.bandOver,
        };

    final stackEnd = dive.stackRemainingAtEndSeconds;
    final stackStart = dive.stackRemainingAtStartSeconds;
    final stackCfg = dive.configuredStackSeconds;
    final stackLabel = stackEnd == null ? '—' : formatStackHm(stackEnd);
    final stackUsed = (stackEnd != null && stackStart != null)
        ? formatStackHm(stackStart - stackEnd)
        : null;
    final stackConf = stackCfg != null ? formatStackHm(stackCfg) : null;

    return LayoutBuilder(builder: (context, constraints) {
      final cells = <Widget>[
        if (ppo2Stats != null)
          StatTile(
            label: 'PPO2',
            unit: 'bar',
            value: ppo2Stats.avg.toStringAsFixed(2),
            hint:
                '${ppo2Stats.min.toStringAsFixed(2)} / ${ppo2Stats.max.toStringAsFixed(2)}',
          )
        else
          const StatTile(label: 'PPO2', value: '—'),
        StatTile(label: 'CNS', value: '${(maxCns * 100).round()}%'),
        if (showOtu) StatTile(label: 'OTU', value: '${otu.round()}'),
        if (tempStats != null)
          StatTile(
            label: 'Temp',
            unit: '°C',
            value: '${tempStats.avg.round()}',
            hint: '${tempStats.min.round()} / ${tempStats.max.round()}',
          )
        else
          const StatTile(label: 'Temp', unit: '°C', value: '—'),
        StatTile(
          label: 'V-speed',
          unit: 'm/min',
          value:
              '↓${vSpeed.maxDescentMpm.round()} ↑${vSpeed.maxAscentMpm.round()}',
        ),
        StatTile(label: 'Gas', value: gasLabel),
        if (_activeTanks().isNotEmpty) _tanksCell(_activeTanks(), theme),
        if (stackEnd != null)
          StatTile(
            label: 'Stack',
            value: stackLabel,
            hint: [stackUsed, stackConf]
                .whereType<String>()
                .join(' · '),
          ),
        StatTile(
          label: 'Density',
          unit: 'g/L',
          value: maxDensity.toStringAsFixed(1),
          valueColor: colourForDensityValue(maxDensity),
        ),
        StatTile(
          label: 'END',
          unit: 'm',
          value: maxEnd.round().toString(),
          valueColor: colourForEndValue(maxEnd),
        ),
        StatTile(
          label: 'SurfGF',
          unit: '%',
          value: surfaceGf.round().toString(),
          valueColor: colourForGf(surfaceGf),
        ),
        StatTile(
          label: 'GF',
          unit: '%',
          value: maxGf.round().toString(),
          valueColor: colourForGf(maxGf),
        ),
        if (showDeco)
          StatTile(
            label: 'Deco',
            unit: 'min',
            value: '${(timeInDecoSec / 60).round()}',
            hint: 'max ${deepestStopM.toStringAsFixed(0)} m',
          ),
        if (showDeco)
          StatTile(
            label: 'TTS',
            unit: 'min',
            value: '${(peakTtsSec / 60).round()}',
          ),
      ];
      return _fitCells(cells, constraints.maxWidth);
    });
  }

  /// One row when every cell gets its minimum width, else wrapped.
  Widget _fitCells(List<Widget> cells, double maxWidth) {
    // Width per cell at ~80px lands at 4 columns on iPhone-portrait (374
    // available / 80 ≈ 4.7 → 4 cells fit with spacing). Below that, wrap
    // to a second line. Tablets / desktop windows stay single-row.
    const minCellWidth = 80.0;
    final cellWidth =
        (maxWidth - 16) / cells.length; // 16 = horizontal padding
    final useWrap = cellWidth < minCellWidth;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      child: useWrap
          ? Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final c in cells)
                  SizedBox(width: minCellWidth, child: c),
              ],
            )
          : Row(children: [
              for (final c in cells) Expanded(child: c),
            ]),
    );
  }

  /// Choose the diluent label for the GAS column. Picks the diluent with
  /// the most active time; tie-breaker is list order. Returns '—' if the
  /// dive has no diluent (OC dives).
  String _activeDiluentLabel(
      List<DiveGasMix> mixes, Map<int, int> activeSecondsByMix) {
    final diluentEntries = <MapEntry<int, DiveGasMix>>[];
    for (var i = 0; i < mixes.length; i++) {
      if (mixes[i].isDiluent) diluentEntries.add(MapEntry(i, mixes[i]));
    }
    if (diluentEntries.isEmpty) return '—';
    diluentEntries.sort((a, b) {
      final aSec = activeSecondsByMix[a.key] ?? 0;
      final bSec = activeSecondsByMix[b.key] ?? 0;
      return bSec.compareTo(aSec);
    });
    final winner = diluentEntries.first.value;
    return gasMixName(winner.oxygenPercent, winner.heliumPercent);
  }

  /// Active tanks (those with non-zero start or end pressure), sorted
  /// diluent → oxygen → other.
  List<DiveTank> _activeTanks() {
    final list = decodeDiveTanks(dive)
        .where((t) => t.beginPressureBar > 0 || t.endPressureBar > 0)
        .toList();
    int rank(TankUsage u) => switch (u) {
          TankUsage.diluent => 0,
          TankUsage.oxygen => 1,
          TankUsage.sidemount => 2,
          TankUsage.none => 3,
        };
    list.sort((a, b) => rank(a.usage).compareTo(rank(b.usage)));
    return list;
  }

  /// Multi-line tank pressure cell. Kept as a custom widget because each
  /// tank gets its own row (StatTile only supports a single value line).
  /// Uses StatTile-ish styling so it sits cleanly next to the others.
  Widget _tanksCell(List<DiveTank> tanks, ThemeData theme) {
    final scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'TANKS  BAR',
          style: AppTypography.label.copyWith(color: scheme.outlineVariant),
        ),
        const SizedBox(height: Spacing.xs),
        for (final t in tanks)
          Text(
            '${labelForTank(t, mappedCylinders)} '
            '${t.beginPressureBar.round()}→${t.endPressureBar.round()}',
            style: AppTypography.readoutSm.copyWith(color: scheme.onSurface),
          ),
      ],
    );
  }
}
