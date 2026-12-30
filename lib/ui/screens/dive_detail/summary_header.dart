import 'package:material_ui/material_ui.dart';
import 'package:subsurface_core/data/models/sample_set.dart';
import 'package:subsurface_core/data/sample_codec/dive_stats.dart';

import '../../../data/db/database.dart';
import '../../components/hero_stat.dart';
import '../../theme/tokens.dart';
import '../../util/dive_computer_labels.dart';
import '../../util/dive_mode_color.dart';
import '../../util/format.dart';
import '../../widgets/star_rating.dart';

/// The summary at the top of the Details tab: site, date, GF setting and
/// buddies, the rating and mode badge, and max depth (m), runtime and average
/// depth (m).
class DiveSummaryHeader extends StatelessWidget {
  const DiveSummaryHeader({
    super.key,
    required this.dive,
    required this.samples,
    required this.siteName,
    required this.buddies,
    required this.rating,
    required this.onOpenMap,
  });

  final Dive dive;

  /// Null until the samples load, and for a dive without samples: the average
  /// depth is then an em dash.
  final SampleSet? samples;

  /// Null or empty when the dive has no site; its line is then left out.
  final String? siteName;
  final List<String> buddies;

  /// 1 to 5 stars, or null when the diver hasn't rated the dive.
  final int? rating;

  /// Opens the site on the map. Null when the site has no coordinates; the
  /// name then has no pin and can't be tapped.
  final VoidCallback? onOpenMap;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final modeColor = diveModeColor(dive.diveMode);
    // Avg depth from the loaded profile (metric, like max depth).
    final s = samples;
    final avgDepthM =
        s != null ? minAvgMax(s.depthMeters, s.sampleCount)?.avg : null;
    // On phones the hero readout reads better centered; wider (tablet /
    // desktop) layouts keep it left-aligned.
    final centerStats = MediaQuery.sizeOf(context).width < 600;
    return Container(
      color: palette.surfaceRaised,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Site (prominent, left) + rating & mode badge stacked on the
          // right.
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: _siteAndDate(palette, modeColor)),
              const SizedBox(width: 12),
              _ratingAndMode(palette, modeColor),
            ],
          ),
          const SizedBox(height: 14),
          Divider(
              height: 1,
              thickness: 1,
              color: palette.surfaceBezel),
          const SizedBox(height: 12),
          // Hero readout: Max depth · Runtime · Avg depth.
          HeroStatRow(
            children: [
              HeroStat(
                  value: (dive.maxDepthMm / 1000)
                      .toStringAsFixed(1),
                  unit: 'm',
                  label: 'MAX DEPTH',
                  valueColor: modeColor,
                  centered: centerStats),
              HeroStat(
                  value: _runtimeReadout(dive.durationSeconds),
                  label: 'RUNTIME',
                  valueColor: palette.textPrimary,
                  centered: centerStats),
              HeroStat(
                  value: avgDepthM != null
                      ? avgDepthM.toStringAsFixed(1)
                      : '—',
                  unit: avgDepthM != null ? 'm' : null,
                  label: 'AVG DEPTH',
                  valueColor: palette.textPrimary,
                  centered: centerStats),
            ],
          ),
        ],
      ),
    );
  }

  Widget _siteAndDate(ThemePalette palette, Color modeColor) {
    final siteName = this.siteName;
    final hasSite = siteName != null && siteName.isNotEmpty;
    final hasCoords = onOpenMap != null;
    // Demoted detail line: GF setting · buddies. (DC model lives in the mode
    // badge on the right.)
    final gf = formatGf(dive.gfLow, dive.gfHigh);
    final metaParts = <String>[
      if (gf.isNotEmpty) gf,
      if (buddies.isNotEmpty) buddies.join(', '),
    ];
    return Column(
      crossAxisAlignment:
          CrossAxisAlignment.start,
      children: [
        if (hasSite)
          // InkWell + vertical padding (mirrors the
          // working SiteMapView tap target) so the
          // hit region comfortably covers the name.
          // The old bare GestureDetector was only
          // as tall as the text line, so clicks on
          // or just below the glyphs missed it — on
          // macOS that read as "needs a double-click
          // slightly above the name" (#56).
          InkWell(
            onTap: onOpenMap,
            borderRadius: BorderRadius.circular(4),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                  vertical: 4),
              child: Row(children: [
                Flexible(
                  child: Text(siteName,
                      maxLines: 1,
                      overflow:
                          TextOverflow.ellipsis,
                      style: TextStyle(
                          color:
                              palette.textPrimary,
                          fontSize: 19,
                          fontWeight:
                              FontWeight.w700,
                          letterSpacing: 0.1)),
                ),
                if (hasCoords) ...[
                  const SizedBox(width: 6),
                  Icon(Icons.place_outlined,
                      size: 17, color: modeColor),
                ],
              ]),
            ),
          ),
        if (hasSite)
          const SizedBox(height: 3),
        Text(formatDateTime(dive.startTime),
            style: TextStyle(
                color: palette.textSecondary,
                fontSize: 13)),
        if (metaParts.isNotEmpty) ...[
          const SizedBox(height: 2),
          Text(metaParts.join('  ·  '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  color: palette.textMuted,
                  fontSize: 12)),
        ],
      ],
    );
  }

  Widget _ratingAndMode(ThemePalette palette, Color modeColor) {
    final rating = this.rating;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        // Fixed-height slot so the stars and the
        // smaller "Not rated" text share one
        // vertical band (badge below stays put).
        SizedBox(
          height: 16,
          child: Align(
            alignment: Alignment.centerRight,
            child: rating != null
                ? StarRating(
                    value: rating,
                    readOnly: true,
                    size: 15)
                : Text('Not rated',
                    style: TextStyle(
                        color: palette.textMuted,
                        fontSize: 11,
                        letterSpacing: 0.4)),
          ),
        ),
        const SizedBox(height: 8),
        _ModeBadge(
            mode: diveModeLabel(dive.diveMode),
            model: diveComputerBadgeName(dive),
            color: modeColor),
      ],
    );
  }
}

/// Compact runtime for the summary readout, e.g. `1h 02m` / `42m`. Zero-pads
/// minutes so the figure stays tidy beside the other tabular readouts.
String _runtimeReadout(int seconds) {
  final h = seconds ~/ 3600;
  final m = (seconds % 3600) ~/ 60;
  return h > 0 ? '${h}h ${m.toString().padLeft(2, '0')}m' : '${m}m';
}

/// Dive-mode badge: the mode (CC / OC / SC …) over the DC model in smaller
/// print, in a bordered mode-coloured box. Sits under the rating, right-aligned
/// in the summary card.
class _ModeBadge extends StatelessWidget {
  final String mode;
  final String model;
  final Color color;
  const _ModeBadge(
      {required this.mode, required this.model, required this.color});

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(mode,
              style: TextStyle(
                  fontFamily: 'JetBrainsMono',
                  color: color,
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.0,
                  height: 1.0)),
          const SizedBox(height: 2),
          Text(model,
              style: TextStyle(
                  fontFamily: 'JetBrainsMono',
                  color: palette.textMuted,
                  fontSize: 10,
                  fontWeight: FontWeight.w500,
                  height: 1.0)),
        ],
      ),
    );
  }
}
