import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../data/db/database.dart';
import '../../data/db/dive_annotations_dao.dart';
import '../../data/db/dive_dao.dart';
import '../../data/db/equipment_dao.dart';
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix, DiveTank;
import 'package:subsurface_core/data/models/sample_set.dart';
import '../../data/models/dive_attachment.dart';
import 'package:subsurface_core/shearwater/parser/parsed_dive.dart' show TankUsage;
import 'package:subsurface_core/data/sample_codec/active_per_mix.dart';
import 'package:subsurface_core/data/sample_codec/dive_stats.dart';
import '../../sync/attachments/attachment_downloader.dart';
import '../notifiers/dive_annotations_notifier.dart';
import '../notifiers/dive_attachments_notifier.dart';
import '../notifiers/dive_detail_notifier.dart';
import '../notifiers/settings_notifier.dart';
import '../util/attachment_picker.dart';
import '../util/dive_computer_labels.dart';
import '../util/dive_mode_color.dart';
import '../util/format.dart';
import '../util/tank_labels.dart';
import '../components/hero_stat.dart';
import '../widgets/background_watermark.dart' show SuppressWatermark;
import '../widgets/crosshair_overlay.dart';
import '../widgets/crosshair_tooltip.dart';
import '../widgets/dive_annotations_section.dart';
import '../widgets/dive_bailout_carry_section.dart';
import '../widgets/dive_cylinders_section.dart';
import '../widgets/dive_possible_duplicates_banner.dart';
import '../widgets/dive_information_section.dart';
import '../widgets/dive_media_tab.dart';
import '../widgets/dive_equipment_section.dart';
import '../widgets/cell_data_chart.dart';
import '../widgets/profile_chart.dart';
import 'fullscreen_chart_screen.dart';
import 'image_viewer_screen.dart';
import 'pdf_viewer_screen.dart';
import 'sites_map_screen.dart';
import '../widgets/star_rating.dart';
import '../widgets/tissue_saturation_heatmap.dart';
import '../widgets/trace_segmented_bar.dart';
import '../components/stat_tile.dart';
import '../theme/safety_colors.dart';
import '../theme/tokens.dart';
import '../theme/gf_color.dart';
import '../../analysis/gas_density.dart';
import '../../analysis/bailout/bailout_carry_resolver.dart'
    show isCcrDiveMode, isOpenCircuitDiveMode;
import '../util/bailout_carry_inputs.dart';
import '../../analysis/end.dart';
import '../../analysis/deco/replay_engine.dart';
import '../../analysis/deco/replay_result.dart';
import '../../analysis/deco/sample_set_stream.dart';
import '../../analysis/bailout/bailout_planner.dart';
import '../../analysis/bailout/bailout_result.dart' show BailoutResult;
import '../../analysis/bailout/tank_recommender.dart';
import '../../analysis/bailout/team_bailout.dart' show distributeForTeam;
import '../widgets/bailout_section.dart';
import '../../analysis/bailout/bailout_inputs.dart';
import '../../analysis/bailout/overhead_exit.dart' show routeFromSamples;
import '../../analysis/bailout/overhead_keep_depths.dart'
    show stageSwitchDepths;
import '../../analysis/bailout/overhead_turn.dart';
import '../../analysis/gas_naming.dart';

class DiveDetailScreen extends StatefulWidget {
  final Dive dive;
  final DiveDao dao;
  final DiveAnnotationsDao annotationsDao;
  final EquipmentDao equipmentDao;
  final SettingsNotifier settingsNotifier;

  /// Navigation callbacks for the prev/next AppBar buttons. `null` means
  /// "no sibling in that direction"; the button is rendered disabled.
  /// Wired by [DiveDetailPager] when this screen is part of a browsable
  /// list. Solo presentations (single-shot navigation, tests) leave both
  /// null and the buttons stay disabled.
  final VoidCallback? onPrev;
  final VoidCallback? onNext;

  /// Externally-owned annotations notifier. When provided, this widget
  /// uses it as-is and does NOT create or dispose a notifier — the
  /// parent owns the lifecycle, so dirty state survives PageView page
  /// rebuilds. Solo callers leave it null and a per-screen notifier is
  /// created internally.
  ///
  /// When [annotationsNotifier] is provided, the inner unsaved-changes
  /// PopScope is also suppressed; the pager wraps everything with its
  /// own scope-wide guard that knows about every cached page's dirty
  /// state, not just the visible one.
  final DiveAnnotationsNotifier? annotationsNotifier;

  /// Externally-owned attachments notifier. When provided, the
  /// attachments section is rendered; when null (solo callers like
  /// the cell-detail screen), the section is hidden. Lifecycle is
  /// owned by the parent so uploads in flight survive page swipes.
  final DiveAttachmentsNotifier? attachmentsNotifier;

  /// Wired by the pager so file-attachment "Open" actions can fetch
  /// bytes through the cache before sharing. Null when the attachments
  /// section is not rendered.
  final AttachmentDownloader? attachmentDownloader;

  /// CCRLog-internal sequence number used for the `#N` label. See
  /// [DiveListNotifier.sequenceByDiveId]. Falls back to the DC's own
  /// dive number when null (solo callers / tests).
  final int? sequenceNumber;

  /// When true, the screen renders only the per-tab body (no Scaffold,
  /// AppBar, DefaultTabController, or TabBar) — the parent is expected
  /// to provide them. [DiveDetailPager] uses this so its top chrome stays
  /// fixed while only the body slides between dives. Default false; solo
  /// callers (cell_detail_screen, tests) get a full self-contained screen.
  final bool wrappedInPager;

  /// Pre-built (synthetic) sample set to use instead of loading from the
  /// database. When non-null, [DiveDetailNotifier] will use this directly
  /// and skip the DAO lookup. Used by merged-dive presentations where the
  /// combined [SampleSet] is built in memory and has no database row.
  final SampleSet? preloadedSamples;

  /// Real dive id to load/save annotations against. For a merged dive, [dive]
  /// is synthetic (its id is a group id), so this points at the earliest
  /// member's real dive id — edits persist there and a pre-merge annotation on
  /// that dive shows through. Null for solo dives → falls back to [dive].id.
  final String? annotationsDiveId;

  const DiveDetailScreen({
    super.key,
    required this.dive,
    required this.dao,
    required this.annotationsDao,
    required this.equipmentDao,
    required this.settingsNotifier,
    this.onPrev,
    this.onNext,
    this.annotationsNotifier,
    this.attachmentsNotifier,
    this.attachmentDownloader,
    this.sequenceNumber,
    this.wrappedInPager = false,
    this.preloadedSamples,
    this.annotationsDiveId,
  });
  @override
  State<DiveDetailScreen> createState() => _DiveDetailScreenState();
}

class _DiveDetailScreenState extends State<DiveDetailScreen> {
  late final DiveDetailNotifier _notifier;
  late final DiveAnnotationsNotifier _annotationsNotifier;
  late final bool _ownsAnnotations;

  /// The overhead switch's per-site default (spec 2.2), read from the DAO
  /// for the saved site [_overheadSite]. Only used while this dive's own
  /// switch is unset.
  bool _overheadSiteDefault = false;
  String? _overheadSite;

  /// The turn of an overhead dive, found once per sample set: the search is
  /// O(n^3) and must not rerun on every rebuild.
  OverheadTurn? _turn;
  SampleSet? _turnSamples;
  final _decoEngine = DecoReplayEngine();

  // The replay input for the samples on screen, kept so a redraw doesn't
  // rebuild the loop ppO2 series.
  SampleSet? _streamSamples;
  SampleSetStream? _stream;
  SampleSetStream _replayStream(SampleSet samples) {
    if (!identical(samples, _streamSamples)) {
      _streamSamples = samples;
      _stream = SampleSetStream(samples);
    }
    return _stream!;
  }

  /// Opens the dive profile in a dedicated fullscreen route where it can
  /// be pinched / dragged to zoom + pan freely — the inline chart stays
  /// a static preview because its TabBarView host makes those gestures
  /// ambiguous (see #24).
  void _openFullscreenChart({
    required SampleSet samples,
    required Set<TraceType> visibleTraces,
    required List<DiveGasMix>? gasMixes,
    required bool useSpeedColored,
    required DecoReplayResult? decoReplay,
  }) {
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => FullscreenChartScreen(
        samples: samples,
        visibleTraces: visibleTraces,
        title:
            'Dive #${widget.sequenceNumber ?? widget.dive.dcDiveNumber} profile',
        cellsBySlot: _notifier.activeCells,
        tanks: _decodeTanks(),
        mappedCylinders: _notifier.mappedCylinders,
        gasMixes: gasMixes,
        useSpeedColoredGraph: useSpeedColored,
        endCountsOxygen: widget.settingsNotifier.endCountsOxygen,
        isCcr: isCcrDiveMode(widget.dive.diveMode),
        decoReplay: decoReplay,
        gfHigh: _effectiveGfHigh,
      ),
    ));
  }

  /// GF high that GF99 readouts are coloured against: the one the computer
  /// logged for this dive, else the planner's. One value for the GF tile
  /// and every crosshair so they never disagree on a colour.
  double get _effectiveGfHigh =>
      (widget.dive.gfHigh ?? widget.settingsNotifier.plannerGfHigh)
          .toDouble();

  /// The surface atmospheric pressure (in bar) the dive computer recorded
  /// for this dive. Feeds every replay-engine call so SurfGF / GF99 match
  /// what Subsurface computes for the same data — without this the engine
  /// falls back to a hard-coded 1.013 bar and the resulting GF inflates
  /// by a few points on weather days, more at altitude. If the column is
  /// missing or implausibly low (legacy data, parser miss) we revert to
  /// the 1013-mbar default rather than swing the result wildly.
  double get _surfacePressureBar {
    final mbar = widget.dive.atmosphericPressureMbar;
    if (mbar < 500) return 1.013;
    return mbar / 1000.0;
  }

  @override
  void initState() {
    super.initState();
    _notifier = DiveDetailNotifier(
      dive: widget.dive,
      dao: widget.dao,
      equipmentDao: widget.equipmentDao,
      preloadedSamples: widget.preloadedSamples,
    );
    _notifier.addListener(_onChanged);
    _notifier.loadSamples();

    _ownsAnnotations = widget.annotationsNotifier == null;
    if (_ownsAnnotations) {
      _annotationsNotifier = DiveAnnotationsNotifier(
        widget.annotationsDao,
        widget.equipmentDao,
      );
      // For a merged dive, [dive].id is a synthetic group id (no annotation
      // row of its own). Anchor annotations to the earliest member's real
      // dive id so edits persist and a pre-merge annotation on that dive
      // shows through. Solo dives leave annotationsDiveId null → dive.id.
      _annotationsNotifier.load(widget.annotationsDiveId ?? widget.dive.id);
    } else {
      _annotationsNotifier = widget.annotationsNotifier!;
    }
    _annotationsNotifier.addListener(_onAnnotationsChanged);
    _loadOverheadDefault();
  }

  Future<void> _loadOverheadDefault() async {
    try {
      final v = await widget.annotationsDao
          .effectiveOverhead(widget.annotationsDiveId ?? widget.dive.id);
      if (mounted && v != _overheadSiteDefault) {
        setState(() => _overheadSiteDefault = v);
      }
    } catch (_) {
      // The switch then stays off, as with no earlier dive at the site.
    }
  }

  /// The switch in force: this dive's own value, else the site default.
  bool get _effectiveOverhead =>
      _annotationsNotifier.overhead ?? _overheadSiteDefault;

  /// No loop to bail out from: the bailout check and the carry rows stay
  /// hidden (saved carry rows stay stored). A merged dive has a rebreather
  /// mode when any of its members does.
  bool get _isOpenCircuit => isOpenCircuitDiveMode(widget.dive.diveMode);

  bool get _isCcrOverhead =>
      isCcrDiveMode(widget.dive.diveMode) && _effectiveOverhead;

  OverheadTurn? _turnOf(SampleSet samples) {
    if (!identical(_turnSamples, samples)) {
      _turnSamples = samples;
      _turn = findOverheadTurn(
        depthMeters: samples.depthMeters,
        setpointBar: samples.setpointBar,
        sampleIntervalMs: samples.sampleIntervalMs,
      );
    }
    return _turn;
  }

  @override
  void dispose() {
    _notifier.removeListener(_onChanged);
    _notifier.dispose();
    _annotationsNotifier.removeListener(_onAnnotationsChanged);
    if (_ownsAnnotations) {
      _annotationsNotifier.dispose();
    }
    super.dispose();
  }

  void _onChanged() => setState(() {});

  void _onAnnotationsChanged() {
    setState(() {});
    // The default goes by the stored site, so follow it after each save
    // (#435).
    final site = _annotationsNotifier.siteName;
    if (_annotationsNotifier.dirty || site == _overheadSite) return;
    _overheadSite = site;
    _loadOverheadDefault();
  }

  /// Opens a dive the banner links to, as its own screen.
  void _openCandidate(Dive dive) {
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => DiveDetailScreen(
        dive: dive,
        dao: widget.dao,
        annotationsDao: widget.annotationsDao,
        equipmentDao: widget.equipmentDao,
        settingsNotifier: widget.settingsNotifier,
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final dive = widget.dive;
    final theme = Theme.of(context);

    if (widget.wrappedInPager) {
      // Parent owns Scaffold/AppBar/DefaultTabController/TabBar/PopScope
      // so the top chrome stays fixed while only the body slides between
      // dives.
      return _buildPagerBody(theme);
    }

    // In pager mode the parent owns the unsaved-changes guard — it sees
    // every cached page's dirty state, not just the visible one. Solo
    // callers still get the per-screen PopScope.
    final guardPop = _ownsAnnotations;
    return PopScope(
      canPop: !guardPop || !_annotationsNotifier.dirty,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop || !guardPop) return;
        final shouldDiscard = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Unsaved changes'),
            content: const Text(
                'You have unsaved annotation edits. Discard them and leave?'),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: const Text('Stay'),
              ),
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(true),
                child: const Text('Discard'),
              ),
            ],
          ),
        );
        if (shouldDiscard == true && context.mounted) {
          Navigator.of(context).pop();
        }
      },
      child: Scaffold(
      appBar: AppBar(
        title: Builder(builder: (context) {
          final siteName = _annotationsNotifier.siteName;
          final subtitle = [
            if (siteName != null && siteName.isNotEmpty) siteName,
            formatDateTime(dive.startTime),
          ].join(' · ');
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Dive #${widget.sequenceNumber ?? dive.dcDiveNumber}',
                style: AppTypography.headline.copyWith(
                  color: Theme.of(context).colorScheme.onSurface,
                ),
              ),
              Text(
                subtitle,
                style: AppTypography.caption.copyWith(
                  color: Theme.of(context).colorScheme.outlineVariant,
                ),
              ),
            ],
          );
        }),
        actions: [
          IconButton(
            tooltip: 'Previous dive',
            icon: const Icon(Icons.chevron_left),
            onPressed: widget.onPrev,
          ),
          IconButton(
            tooltip: 'Next dive',
            icon: const Icon(Icons.chevron_right),
            onPressed: widget.onNext,
          ),
          AnimatedBuilder(
            animation: _annotationsNotifier,
            builder: (context, _) {
              final dirty = _annotationsNotifier.dirty;
              return IconButton(
                tooltip: dirty ? 'Save (unsaved changes)' : 'Save',
                icon: Icon(
                  dirty ? Icons.save : Icons.save_outlined,
                  color: dirty
                      ? Theme.of(context).colorScheme.primary
                      : null,
                ),
                onPressed: dirty
                    ? () async {
                        await _annotationsNotifier.save();
                      }
                    : null,
              );
            },
          ),
        ],
      ),
      body: _notifier.loading && _notifier.samples == null
          ? const Center(child: CircularProgressIndicator())
          : DefaultTabController(
              length: 4,
              child: Column(
                children: [
                  Builder(builder: (context) {
                    // Hide tab labels on narrow viewports — icons alone keep
                    // the bar from overflowing on phones in portrait.
                    final compact = MediaQuery.of(context).size.width < 480;
                    Widget tab(IconData icon, String label) => Tab(
                          icon: Icon(icon),
                          text: compact ? null : label,
                        );
                    return TabBar(
                      tabs: [
                        tab(Icons.info_outline, 'Details'),
                        tab(Icons.thermostat_outlined, 'Information'),
                        tab(Icons.photo_library_outlined, 'Media'),
                        tab(Icons.scuba_diving_outlined, 'Equipment'),
                      ],
                    );
                  }),
                  Expanded(
                    child: TabBarView(
                      children: [
                        _buildDetailsTab(theme),
                        _buildInformationTab(),
                        _buildMediaTab(),
                        _buildEquipmentTab(),
                      ],
                    ),
                  ),
                ],
              ),
            ),
      ),
    );
  }

  /// Body used when the screen is wrapped by [DiveDetailPager]. The
  /// pager provides Scaffold + AppBar + DefaultTabController + TabBar
  /// above us; we return just the per-tab content so only this slides
  /// between dives.
  Widget _buildPagerBody(ThemeData theme) {
    if (_notifier.loading && _notifier.samples == null) {
      return const Center(child: CircularProgressIndicator());
    }
    return TabBarView(
      children: [
        _buildDetailsTab(theme),
        _buildInformationTab(),
        _buildMediaTab(),
        _buildEquipmentTab(),
      ],
    );
  }

  /// Tab 1 — every per-dive thing except cylinders/gasses, which moved
  /// to the Equipment tab. Returns a SingleChildScrollView so the body
  /// scrolls independently of the tab bar above it.
  Widget _buildDetailsTab(ThemeData theme) {
    final dive = widget.dive;
    final modeColor = diveModeColor(dive.diveMode);
    final modelName = diveComputerBadgeName(dive);
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DivePossibleDuplicatesBanner(
            // A merged dive is flagged if any member is.
            diveId: widget.dive.id,
            merged: widget.annotationsDiveId != null,
            dao: widget.dao,
            onOpen: _openCandidate,
          ),
                  // Header — dive summary readout
                  Builder(builder: (context) {
                    final palette = context.palette;
                    final siteName = _annotationsNotifier.siteName;
                    final hasSite =
                        siteName != null && siteName.isNotEmpty;
                    final lat = _annotationsNotifier.siteLatitude;
                    final lon = _annotationsNotifier.siteLongitude;
                    final hasCoords = lat != null && lon != null;
                    final buddies = _annotationsNotifier.buddies;
                    final rating = _annotationsNotifier.rating;
                    // Avg depth from the loaded profile (metric, like max
                    // depth). Null until samples load / for a sample-less
                    // dive — shown as an em dash then.
                    final s = _notifier.samples;
                    final avgDepthM = s != null
                        ? minAvgMax(s.depthMeters, s.sampleCount)?.avg
                        : null;
                    // On phones the hero readout reads better centered;
                    // wider (tablet / desktop) layouts keep it left-aligned.
                    final centerStats =
                        MediaQuery.sizeOf(context).width < 600;
                    // Demoted detail line: GF setting · buddies. (DC model
                    // now lives in the mode badge on the right.)
                    final gf = formatGf(dive.gfLow, dive.gfHigh);
                    final metaParts = <String>[
                      if (gf.isNotEmpty) gf,
                      if (buddies.isNotEmpty) buddies.join(', '),
                    ];
                    // Tap-to-map: preserved from the old thumbnail. Same
                    // target (SitesMapScreen) the bigger map on the
                    // Information tab uses, so both entry points stay
                    // consistent.
                    void openMap() =>
                        Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => SitesMapScreen(
                        dao: widget.annotationsDao,
                        currentLat: lat!,
                        currentLon: lon!,
                        settingsNotifier: widget.settingsNotifier,
                      ),
                    ));
                    return Container(
                      color: palette.surfaceRaised,
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // Site (prominent, left) + rating & mode badge
                          // stacked on the right.
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: Column(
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
                                        onTap: hasCoords ? openMap : null,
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
                                ),
                              ),
                              const SizedBox(width: 12),
                              Column(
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
                                      model: modelName,
                                      color: modeColor),
                                ],
                              ),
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
                  }),

                  // Profile chart
                  if (_notifier.samples != null) ...[
                    ListenableBuilder(
                      listenable: widget.settingsNotifier,
                      builder: (context, _) {
                        var visibleTraces =
                            widget.settingsNotifier.visibleTraces;
                        // Another brand's dive has no cell millivolts: its
                        // mV channels are zero-filled, so the Cells trace
                        // and its tooltip rows would show flat zeros.
                        if (!isShearwaterDive(widget.dive) &&
                            !_hasCellMv(_notifier.samples!)) {
                          visibleTraces = {
                            for (final t in visibleTraces)
                              if (t != TraceType.cells) t,
                          };
                        }
                        final useSpeedColored =
                            widget.settingsNotifier.useSpeedColoredGraph;
                        // In PHONE landscape the user is here to study the
                        // graph — let the chart fill most of the viewport
                        // height instead of being clipped to 250 dp.
                        // 250 dp keeps room for the cards below. Guard on
                        // phone: desktop/tablet windows also report
                        // Orientation.landscape (width > height), and there the
                        // fill-height branch made the chart absurdly tall and
                        // pushed the trace toggles + cards off-screen.
                        final mq = MediaQuery.of(context);
                        final isMobile =
                            defaultTargetPlatform == TargetPlatform.iOS ||
                                defaultTargetPlatform == TargetPlatform.android;
                        final isPhone =
                            isMobile && mq.size.shortestSide < 600;
                        final isPhoneLandscape = isPhone &&
                            mq.orientation == Orientation.landscape;
                        final chartHeight = isPhoneLandscape
                            ? (mq.size.height - 160).clamp(240.0, 600.0)
                            : 250.0;
                        return Column(
                          children: [
                            SizedBox(
                              height: chartHeight,
                              child: LayoutBuilder(
                                  builder: (context, constraints) {
                                final samples = _notifier.samples!;
                                final gasMixes = _decodeGasMixes();
                                final algo = _annotationsNotifier
                                            .displayDecoAlgorithm ==
                                        'vpmb'
                                    ? DecoAlgorithm.vpmb
                                    : DecoAlgorithm.zhl16c;
                                final decoReplay = _decoEngine.replay(
                                  diveId: widget.dive.id,
                                  samples: _replayStream(samples),
                                  gasMixes: gasMixes,
                                  algorithm: algo,
                                  vpmbConservatism:
                                      widget.settingsNotifier.vpmbConservatism,
                                  gfLow: widget.dive.gfLow,
                                  gfHigh: widget.dive.gfHigh,
                                  surfacePressureBar: _surfacePressureBar,
                                );
                                return CrosshairOverlay(
                                  sampleCount: samples.sampleCount,
                                  chartLeftPad: 40,
                                  chartRightPad: 44,
                                  onIndexChanged: _notifier.setCrosshairIndex,
                                  onRelease: _notifier.clearCrosshair,
                                  child: Stack(children: [
                                    ProfileChart(
                                        samples: samples,
                                        visibleTraces: visibleTraces,
                                        crosshairIndex:
                                            _notifier.crosshairIndex,
                                        cellsBySlot: _notifier.activeCells,
                                        tanks: _decodeTanks(),
                                        mappedCylinders:
                                            _notifier.mappedCylinders,
                                        gasMixes: gasMixes,
                                        useSpeedColoredGraph: useSpeedColored,
                                        endCountsOxygen: widget
                                            .settingsNotifier.endCountsOxygen,
                                        isCcr: isCcrDiveMode(widget.dive.diveMode),
                                        decoReplay: decoReplay,
                                        turnIndex: _isCcrOverhead
                                            ? _turnOf(samples)?.sampleIndex
                                            : null),
                                    // Fullscreen affordance — zoom/pan
                                    // live in the dedicated fullscreen
                                    // route (no TabBarView gesture
                                    // conflict). See #24.
                                    Positioned(
                                      top: 2,
                                      right: 48,
                                      child: Material(
                                        color: Colors.transparent,
                                        child: IconButton(
                                          tooltip: 'Fullscreen',
                                          visualDensity: VisualDensity.compact,
                                          iconSize: 18,
                                          icon: Icon(Icons.fullscreen,
                                              color: context
                                                  .palette.textSecondary),
                                          onPressed: () =>
                                              _openFullscreenChart(
                                            samples: samples,
                                            visibleTraces: visibleTraces,
                                            gasMixes: gasMixes,
                                            useSpeedColored: useSpeedColored,
                                            decoReplay: decoReplay,
                                          ),
                                        ),
                                      ),
                                    ),
                                    if (_notifier.crosshairIndex != null)
                                      CrosshairTooltip(
                                        samples: _notifier.samples!,
                                        sampleIndex: _notifier.crosshairIndex!,
                                        visibleTraces: visibleTraces,
                                        chartX: 40 +
                                            (_notifier.crosshairIndex! /
                                                    (_notifier.samples!
                                                            .sampleCount -
                                                        1)) *
                                                (constraints.maxWidth - 84),
                                        chartWidth: constraints.maxWidth,
                                        cellsBySlot: _notifier.activeCells,
                                        tanks: _decodeTanks(),
                                        mappedCylinders:
                                            _notifier.mappedCylinders,
                                        gasMixes: _decodeGasMixes(),
                                        decoReplay: decoReplay,
                                        gfHigh: _effectiveGfHigh,
                                      ),
                                  ]),
                                );
                              }),
                            ),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 12, vertical: 4),
                              child: Row(
                                children: [
                                  Text(
                                    'Algorithm:',
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: Theme.of(context)
                                          .colorScheme
                                          .outlineVariant,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  AnimatedBuilder(
                                    animation: _annotationsNotifier,
                                    builder: (context, _) {
                                      return DropdownButton<String>(
                                        value: _annotationsNotifier
                                            .displayDecoAlgorithm,
                                        isDense: true,
                                        underline: const SizedBox.shrink(),
                                        items: const [
                                          DropdownMenuItem(
                                              value: 'zhl16c',
                                              child: Text('ZHL-16C')),
                                          DropdownMenuItem(
                                              value: 'vpmb',
                                              child: Text('VPM-B')),
                                        ],
                                        onChanged: (v) {
                                          if (v != null) {
                                            _annotationsNotifier
                                                .setDisplayDecoAlgorithm(v);
                                          }
                                        },
                                      );
                                    },
                                  ),
                                ],
                              ),
                            ),
                            TraceSegmentedBar(
                                visibleTraces: visibleTraces,
                                onToggle: widget.settingsNotifier.toggleTrace),
                          ],
                        );
                      },
                    ),
                    _buildStatsRow(theme),
                    _buildCellDataGraphSection(),
                    _buildTissueHeatmapSection(),
                    _buildAnnotationsSection(),
                    if (!_isOpenCircuit) _buildBailoutSection(),
                  ],
        ],
      ),
    );
  }

  /// Tab 2 — Subsurface-style structured conditions + environment.
  /// Weights live on the Equipment tab. Persists via the same notifier
  /// as the Details tab (single save button at the screen level).
  Widget _buildInformationTab() {
    final samples = _notifier.samples;
    double? avgWaterTemp;
    if (samples != null && samples.sampleCount > 0) {
      final stats =
          minAvgMax(samples.temperatureCelsius, samples.sampleCount);
      avgWaterTemp = stats?.avg;
    }
    return DiveInformationSection(
      notifier: _annotationsNotifier,
      dive: widget.dive,
      defaultWaterTempC: avgWaterTemp,
    );
  }

  /// Tab 3 — media (files + links). For the Phase-3 polish this is a
  /// dedicated tab; the actual grid + image viewer enhancements arrive
  /// via the parallel media-tab agent. For now we slot the existing
  /// section unchanged so the tabs ship working.
  ///
  /// Wrapped in [SuppressWatermark] (#70): the app shell composites the
  /// brand watermark over the whole Dives tab, which reads as a visible
  /// tint over bright photo thumbnails. TabBarView disposes hidden
  /// tabs, so suppression tracks this tab's actual visibility.
  Widget _buildMediaTab() {
    if (widget.attachmentsNotifier == null) {
      return const SuppressWatermark(
        child: Center(
          child: Padding(
            padding: EdgeInsets.all(32),
            child: Text('Attachments unavailable on this screen.'),
          ),
        ),
      );
    }
    return SuppressWatermark(
      child: SingleChildScrollView(
        child: DiveMediaTab(
          notifier: widget.attachmentsNotifier!,
          pickFiles: pickAttachments,
          onOpen: _openAttachment,
          loadFile:
              widget.attachmentDownloader != null ? _loadAttachmentFile : null,
        ),
      ),
    );
  }

  /// Tab 3 — equipment used: gas-mix → cylinder mapping (relocated
  /// from the annotations section) + the five Phase-3 freeform fields
  /// (suit / undersuit / weight system / DPV / camera). The fields
  /// themselves are filled in by the parallel equipment-tab agent.
  Widget _buildEquipmentTab() {
    final samples = _notifier.samples;
    final gasMixes = _decodeGasMixes();
    final activeByMix = samples == null
        ? <int, int>{}
        : activeSecondsPerMix(
            gasMixIndexes: samples.gasMixIndex,
            sampleCount: samples.sampleCount,
            sampleIntervalMs: samples.sampleIntervalMs,
          );
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DiveCylindersSection(
            notifier: _annotationsNotifier,
            gasMixes: gasMixes,
            activeSecondsByMix: activeByMix,
            equipmentDao: widget.equipmentDao,
          ),
          if (!_isOpenCircuit)
          DiveBailoutCarrySection(
            // For a merged dive, [dive].id is a synthetic group id with no
            // `dives` row — a bailout row written against it is an FK-orphan
            // that the sync connector drops, so PowerSync GCs it locally and
            // the row "appears then disappears" (#54). Anchor to the earliest
            // member's real dive id, exactly like annotations above.
            diveId: widget.annotationsDiveId ?? widget.dive.id,
            dao: widget.equipmentDao,
            notifier: _annotationsNotifier,
            diveMode: widget.dive.diveMode,
            gasMixes: gasMixes,
            tanks: _decodeTanks(),
            mappedCylinders: _notifier.mappedCylinders,
            reserveBar: widget.settingsNotifier.bailoutReserveBar,
          ),
          DiveEquipmentSection(
            notifier: _annotationsNotifier,
            annotationsDao: widget.annotationsDao,
          ),
        ],
      ),
    );
  }

  /// Loads the local file for an attachment via [AttachmentDownloader].
  /// Returns null when the downloader isn't wired (solo callers).
  Future<File> _loadAttachmentFile(String storageKey) async {
    final downloader = widget.attachmentDownloader;
    if (downloader == null) {
      throw StateError('attachmentDownloader not wired');
    }
    return downloader.fetch(storageKey: storageKey);
  }

  bool get _isDesktop {
    if (kIsWeb) return false;
    return defaultTargetPlatform == TargetPlatform.macOS ||
        defaultTargetPlatform == TargetPlatform.linux ||
        defaultTargetPlatform == TargetPlatform.windows;
  }

  /// Resolves an attachment open action.
  ///
  /// * Image files → in-app full-screen viewer.
  /// * PDF files → in-app PDF viewer (same shape as the image viewer).
  ///   Native PDFKit on iOS/macOS, PdfRenderer on Android. Keeps the
  ///   workflow consistent with images instead of dumping the user
  ///   into a share sheet.
  /// * Other files on desktop → `launchUrl(Uri.file(...))` so the OS
  ///   opens it in the user's default app for that MIME.
  /// * Other files on mobile → `Share.shareXFiles` (iOS sandbox makes
  ///   `file://` URLs basically useless for cross-app open; the share
  ///   sheet is the canonical "open in" path on iOS, until/unless we
  ///   add QuickLook integration for DOC/XLSX previews later).
  /// * Links → `launchUrl` with externalApplication.
  ///
  /// Failures surface as a SnackBar; a single open failure shouldn't
  /// tear down the screen.
  Future<void> _openAttachment(DiveAttachment attachment) async {
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    // share_plus on iOS rejects a null/zero `sharePositionOrigin`;
    // we pass the screen's bounding rect as a sensible default anchor.
    final box = context.findRenderObject() as RenderBox?;
    final origin =
        box != null ? box.localToGlobal(Offset.zero) & box.size : null;
    try {
      switch (attachment) {
        case FileAttachment file:
          final cached = await _loadAttachmentFile(file.storageKey);
          if (!mounted) return;
          final mime = file.mimeType.toLowerCase();
          final isImage = mime.startsWith('image/');
          final isPdf = mime == 'application/pdf';
          final viewerTitle = file.title?.trim().isNotEmpty == true
              ? file.title!.trim()
              : (file.originalFilename ?? (isPdf ? 'PDF' : 'Image'));
          // Same delete callback shape for both viewers — pop first so
          // the user is back on the dive screen immediately, then let
          // the soft-delete settle. The grid re-renders via the
          // notifier's listener once the DAO completes.
          Future<void> Function() onViewerDelete(BuildContext viewerCtx) =>
              () async {
                Navigator.of(viewerCtx).pop();
                await widget.attachmentsNotifier?.softDelete(file.id);
              };
          if (isImage) {
            await navigator.push(MaterialPageRoute(
              builder: (viewerCtx) => ImageViewerScreen(
                file: cached,
                title: viewerTitle,
                attachment: file,
                onDelete: () => onViewerDelete(viewerCtx)(),
              ),
            ));
          } else if (isPdf) {
            await navigator.push(MaterialPageRoute(
              builder: (viewerCtx) => PdfViewerScreen(
                file: cached,
                title: viewerTitle,
                attachment: file,
                onDelete: () => onViewerDelete(viewerCtx)(),
              ),
            ));
          } else if (_isDesktop) {
            await launchUrl(Uri.file(cached.path));
          } else {
            await Share.shareXFiles(
              [XFile(cached.path)],
              sharePositionOrigin: origin,
            );
          }
        case LinkAttachment link:
          final uri = Uri.parse(link.url);
          await launchUrl(uri, mode: LaunchMode.externalApplication);
      }
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text('Could not open: $e')),
      );
    }
  }

  Widget _buildCellDataGraphSection() {
    final samples = _notifier.samples;
    return ListenableBuilder(
      listenable: widget.settingsNotifier,
      builder: (context, _) {
        final expanded = widget.settingsNotifier.cellDataGraphExpanded;
        return Column(
          children: [
            InkWell(
              onTap: () => widget.settingsNotifier
                  .setCellDataGraphExpanded(!expanded),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                    horizontal: 16, vertical: 10),
                child: Row(
                  children: [
                    Text(
                      'Cell data',
                      style: TextStyle(
                        fontSize: 13,
                        color: Theme.of(context).colorScheme.onSurface,
                      ),
                    ),
                    const Spacer(),
                    Icon(
                      expanded ? Icons.expand_less : Icons.expand_more,
                      color: Theme.of(context).colorScheme.outlineVariant,
                    ),
                  ],
                ),
              ),
            ),
            if (expanded && samples != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: CellDataChart(
                  samples: samples,
                  cellLabels: {
                    for (final e in _notifier.activeCells.entries)
                      if (e.value.label != null &&
                          e.value.label!.isNotEmpty)
                        e.key: e.value.label!,
                  },
                  height: 220,
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _buildTissueHeatmapSection() {
    final samples = _notifier.samples;
    return ListenableBuilder(
      listenable: widget.settingsNotifier,
      builder: (context, _) {
        final expanded = widget.settingsNotifier.tissueHeatmapExpanded;
        final algoLabel =
            _annotationsNotifier.displayDecoAlgorithm == 'vpmb'
                ? 'VPM-B'
                : 'ZHL-16C';
        return Column(
          children: [
            InkWell(
              onTap: () => widget.settingsNotifier
                  .setTissueHeatmapExpanded(!expanded),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                    horizontal: 16, vertical: 10),
                child: Row(
                  children: [
                    Text(
                      'Tissue saturation [$algoLabel]',
                      style: TextStyle(
                        fontSize: 13,
                        color: Theme.of(context).colorScheme.onSurface,
                      ),
                    ),
                    const Spacer(),
                    Icon(
                      expanded ? Icons.expand_less : Icons.expand_more,
                      color: Theme.of(context).colorScheme.outlineVariant,
                    ),
                  ],
                ),
              ),
            ),
            if (expanded && samples != null)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: TissueSaturationHeatmap(
                  replay: _decoEngine.replay(
                    diveId: widget.dive.id,
                    samples: _replayStream(samples),
                    gasMixes: _decodeGasMixes(),
                    algorithm:
                        _annotationsNotifier.displayDecoAlgorithm == 'vpmb'
                            ? DecoAlgorithm.vpmb
                            : DecoAlgorithm.zhl16c,
                    vpmbConservatism:
                        widget.settingsNotifier.vpmbConservatism,
                    gfLow: widget.dive.gfLow,
                    gfHigh: widget.dive.gfHigh,
                    surfacePressureBar: _surfacePressureBar,
                  ),
                  totalDuration:
                      Duration(seconds: widget.dive.durationSeconds),
                  height: 320,
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _buildBailoutSection() {
    // Subscribe to dive_bailout_carry and cylinders changes so adding/editing
    // a carry row or a cylinder role re-plans automatically. Combined with settingsNotifier for SAC /
    // ascent-rate / bailout-capable diluent changes.
    return StreamBuilder<void>(
      stream: widget.equipmentDao.watchDiveBailoutCarry(),
      builder: (context, _) => FutureBuilder<DiveCarryRows>(
        // Written against annotationsDiveId (principle 5), so read it
        // there too, or a merged dive falls back to standard gases (#298).
        future: loadDiveCarryRows(widget.equipmentDao,
            widget.annotationsDiveId ?? widget.dive.id),
        builder: (context, snap) {
          return _bailoutSectionBody(snap.data ?? const DiveCarryRows());
        },
      ),
    );
  }

  Widget _bailoutSectionBody(DiveCarryRows carryRows) {
    return ListenableBuilder(
      listenable: widget.settingsNotifier,
      builder: (context, _) {
        final samples = _notifier.samples;
        if (samples == null) return const SizedBox.shrink();

        final gasMixes = _decodeGasMixes();

        // Bailout trigger = the LATEST sample within 5 m of max depth.
        // This captures end-of-bottom-time on both square and multi-level
        // profiles: the diver can't pass through the "within 5 m of max"
        // band on ascent without actually having been there, so the band
        // always lies inside bottom time. A wider band (e.g. ≥ 50 % of
        // max) gets fooled by a deep ascent — the loop locks onto the
        // last sample mid-ascent, well above bottom, and the planner
        // then under-counts bottom-mix gas by 5×. The bailout planner
        // walks the OC ascent from this point; tissue state at the
        // trigger comes from the replay engine (triggerSampleIdx capture).
        //
        // With the overhead switch on (CCR dives only) the bailout point is
        // the turn of the dive instead, and the ascent follows the route
        // back out (#417). A dive too short for a turn falls back to the
        // open-water check.
        final overheadOn = _isCcrOverhead;
        final turn = overheadOn ? _turnOf(samples) : null;
        final triggerIdx =
            turn?.sampleIndex ?? bailoutTriggerIndex(samples.depthMeters);
        double maxDepth = 0;
        for (final d in samples.depthMeters) {
          if (d > maxDepth) maxDepth = d;
        }
        final triggerDepth = samples.depthMeters[triggerIdx].toDouble();
        final bottomTimeBeforeTrigger = Duration(
          milliseconds: triggerIdx * samples.sampleIntervalMs,
        );

        // Recorded diluent = the gas actually breathed on the CCR loop at
        // the trigger sample (deepest moment of the dive). Petrels log all
        // configured gases; a diver may have several diluents enabled from
        // past tech dives even though only one was active here. Picking the
        // first-flagged isDiluent gas — the previous approach — could grab
        // 21/35 from a stale configuration even when this dive ran on 21/0
        // air. The active-gas index at trigger always identifies the
        // diluent that was on the loop at depth.
        DiveGasMix? recordedDiluent;
        if (triggerIdx < samples.gasMixIndex.length) {
          final activeIdx = samples.gasMixIndex[triggerIdx];
          if (activeIdx >= 0 && activeIdx < gasMixes.length) {
            final active = gasMixes[activeIdx];
            if (active.isDiluent) recordedDiluent = active;
          }
        }
        // Fallback: if the active gas isn't flagged as diluent (mis-flagged
        // import, or an OC dive in CC-mode logging), fall back to the
        // first-flagged diluent in the list.
        if (recordedDiluent == null) {
          for (final m in gasMixes) {
            if (m.isDiluent) {
              recordedDiluent = m;
              break;
            }
          }
        }

        final replay = _decoEngine.replay(
          diveId: widget.dive.id,
          samples: _replayStream(samples),
          gasMixes: gasMixes,
          algorithm: _annotationsNotifier.displayDecoAlgorithm == 'vpmb'
              ? DecoAlgorithm.vpmb
              : DecoAlgorithm.zhl16c,
          vpmbConservatism: widget.settingsNotifier.vpmbConservatism,
          gfLow: widget.dive.gfLow,
          gfHigh: widget.dive.gfHigh,
          triggerSampleIdx: triggerIdx,
          surfacePressureBar: _surfacePressureBar,
        );
        // Trigger-sample tissue state if the engine captured it; fall back
        // to peak-depth state for safety.
        final tissueN2Bar = replay.triggerN2Bar.isNotEmpty
            ? replay.triggerN2Bar
            : replay.peakDepthN2Bar;
        final tissueHeBar = replay.triggerHeBar.isNotEmpty
            ? replay.triggerHeBar
            : replay.peakDepthHeBar;

        // Tank catalogue — always-present aluminium stages plus the
        // user-toggleable European steel tanks.
        final tankCatalogue = [
          ...aluminiumTanks(
              maxFillBar: widget.settingsNotifier.aluminiumMaxFillBar),
          if (widget.settingsNotifier.tank68L300Available) kTank68L300,
          if (widget.settingsNotifier.tank12L300Available) kTank12L300,
        ];

        // Build Scenario A inputs from the same resolved carry rows the
        // Equipment tab shows (linked mixes plus manual rows), with the live
        // unsaved links. Empty list → planBailout treats it as Scenario B
        // (standard gases).
        final carry = resolveDiveCarry(
          diveMode: widget.dive.diveMode,
          gasMixes: gasMixes,
          cylinderByMix: _annotationsNotifier.cylinderByMix,
          data: carryRows,
          tanks: _decodeTanks(),
          mappedCylinders: _notifier.mappedCylinders,
        );
        final reserveBar = widget.settingsNotifier.bailoutReserveBar;
        final userBailoutTanks = <DiveGasMix>[];
        final userTankVolumesL = <DiveGasMix, double>{};
        // Which of its two mixes is in the cylinder isn't known, so neither
        // counts as bailout gas (#434).
        final conflicts = [
          for (final row in carry.rows)
            if (row.mixConflict) row.cylinderLabel,
        ];
        for (final row in carry.rows) {
          if (row.mixConflict) continue;
          final mix = parseCarryGasMix(row.gasMix);
          final cylinder = carry.cylinderById[row.cylinderId];
          final fillBar = row.fillBar;
          if (mix == null || cylinder == null || fillBar == null) continue;
          userBailoutTanks.add(mix);
          userTankVolumesL[mix] = (userTankVolumesL[mix] ?? 0.0) +
              usableGasLitres(
                waterCapacityL: cylinder.volumeLiters,
                fillBar: fillBar,
                reserveBar: reserveBar,
              );
        }

        // The way back out, with the stage switch depths kept so smoothing
        // can't erase a stage drop. Null without a turn: open-water ascent.
        final decoPpo2Max = widget.settingsNotifier.plannerDecoPpo2Max;
        final route = turn == null
            ? null
            : routeFromSamples(
                samples.depthMeters,
                samples.setpointBar,
                samples.sampleIntervalMs,
                turn.sampleIndex,
                keepDepths: stageSwitchDepths(
                  userBailoutTanks: userBailoutTanks,
                  maxDepthMeters: maxDepth,
                  decoPpo2Max: decoPpo2Max,
                ),
              );

        // One planner call, with the gases the caller allows. The team tab
        // plans each diver again on that diver's own gases.
        BailoutResult plan({
          List<DiveGasMix>? onlyGases,
          Map<DiveGasMix, double>? tankVolumesL,
        }) =>
            planBailout(
              diveId: widget.dive.id,
              // Bottom-mix selection + staging tier use TRUE max depth so the
              // mix is breathable at the deepest moment the diver actually
              // visited. The OC ascent itself starts from the (potentially
              // shallower) trigger depth — see triggerDepthMeters below.
              maxDepthMeters: maxDepth,
              triggerDepthMeters: triggerDepth,
              recordedDiluent: recordedDiluent,
              tissueN2Bar: tissueN2Bar,
              tissueHeBar: tissueHeBar,
              userBailoutTanks: onlyGases ?? userBailoutTanks,
              userTankVolumesL: tankVolumesL ?? userTankVolumesL,
              bailoutCapableDiluent:
                  widget.settingsNotifier.bailoutCapableDiluent,
              gfLow: widget.dive.gfLow ?? 30,
              gfHigh: widget.dive.gfHigh ?? 85,
              sacBottom: widget.settingsNotifier.bailoutSacBottom,
              sacDeco: widget.settingsNotifier.bailoutSacDeco,
              ascentRateFast: widget.settingsNotifier.bailoutAscentRateFast,
              ascentRateSlow: widget.settingsNotifier.bailoutAscentRateSlow,
              availableTanks: tankCatalogue,
              decoPpo2Max: decoPpo2Max,
              reserveBar: reserveBar,
              route: route,
            );
        final result = plan();

        // Team bailout = self + buddies. The Team tab is hidden when
        // teamSize == 1 (no buddies on the dive).
        final teamSize = 1 + _annotationsNotifier.buddies.length;
        final teamCarry = distributeForTeam(
          solo: result,
          teamSize: teamSize,
          availableTanks: tankCatalogue,
          reserveBar: reserveBar,
          planOwnAscent: (gases) =>
              plan(onlyGases: gases, tankVolumesL: const {}),
        );

        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: BailoutSection(
            result: result,
            triggerDepthMeters: triggerDepth,
            sacBottom: widget.settingsNotifier.bailoutSacBottom,
            sacDeco: widget.settingsNotifier.bailoutSacDeco,
            bailoutCapableDiluent: widget.settingsNotifier.bailoutCapableDiluent,
            bottomTimeBeforeTrigger: bottomTimeBeforeTrigger,
            teamCarry: teamCarry,
            decoPpo2Max: decoPpo2Max,
            overhead: isCcrDiveMode(widget.dive.diveMode)
                ? _effectiveOverhead
                : null,
            onOverheadChanged: _annotationsNotifier.setOverhead,
            mixConflictCylinders: conflicts,
            overheadNoTurn: overheadOn && turn == null,
            overheadTurnIsEstimate: turn?.isEstimate ?? false,
          ),
        );
      },
    );
  }

  Widget _buildAnnotationsSection() {
    final samples = _notifier.samples;
    if (samples == null) return const SizedBox.shrink();

    final gasMixes = _decodeGasMixes();
    final activeByMix = activeSecondsPerMix(
      gasMixIndexes: samples.gasMixIndex,
      sampleCount: samples.sampleCount,
      sampleIntervalMs: samples.sampleIntervalMs,
    );

    return DiveAnnotationsSection(
      notifier: _annotationsNotifier,
      gasMixes: gasMixes,
      activeSecondsByMix: activeByMix,
      annotationsDao: widget.annotationsDao,
      equipmentDao: widget.equipmentDao,
      settingsNotifier: widget.settingsNotifier,
      // Phase 3: gas-mix → cylinder mapping moved to the Equipment tab
      // (see DiveCylindersSection). Showing it here would duplicate.
      showGasMixes: false,
    );
  }

  /// Decode gas mixes from the dive's JSON column.
  List<DiveGasMix> _decodeGasMixes() {
    return (jsonDecode(widget.dive.gasMixesJson) as List)
        .map((e) => DiveGasMix.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// Decode tanks from the dive's JSON column. Returns `[]` when null.
  List<DiveTank> _decodeTanks() {
    final raw = widget.dive.tanksJson;
    if (raw == null || raw.isEmpty) return const [];
    return (jsonDecode(raw) as List)
        .map((e) => DiveTank.fromJson(e as Map<String, dynamic>))
        .toList();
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

  Widget _buildStatsRow(ThemeData theme) {
    final samples = _notifier.samples!;
    final n = samples.sampleCount;
    final ppo2Stats = minAvgMax(samples.ppo2Bar, n);
    final tempStats = minAvgMax(samples.temperatureCelsius, n);
    var maxCns = 0.0;
    for (var i = 0; i < n; i++) {
      if (samples.cns[i] > maxCns) maxCns = samples.cns[i];
    }
    final gasMixes = _decodeGasMixes();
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

    // For CCR dives, pass the voted/measured PPO2 trace so density and
    // END are computed against the live LOOP gas (diluent inert +
    // PPO2-derived O2) instead of whichever static mix the parser
    // happened to assign per-sample. Skip for OC — passing null falls
    // back to the static-mix path.
    // Dive.diveMode is the raw int (per DiveMode enum values in
    // shearwater/parser/constants.dart): 0=cc, 4=sc, 5=cc2 — all CCR.
    // Avoiding the import here keeps this file's imports terse; full
    // DiveMode handling lives in dive_mode_color.dart.
    final isCcrDive = isCcrDiveMode(widget.dive.diveMode);
    final ppo2Trace = isCcrDive ? samples.ppo2Bar : null;
    final densitySeries = computeDensitySeries(
      depthMeters: samples.depthMeters,
      gasMixIndex: samples.gasMixIndex,
      gasMixes: gasMixes,
      atmosphericPressureMbar: kStandardAtmosphericPressureMbar,
      ppo2Bar: ppo2Trace,
    );
    final endSeries = computeEndSeries(
      depthMeters: samples.depthMeters,
      gasMixIndex: samples.gasMixIndex,
      gasMixes: gasMixes,
      countsOxygen: widget.settingsNotifier.endCountsOxygen,
      ppo2Bar: ppo2Trace,
    );
    var maxDensity = 0.0;
    for (final d in densitySeries) {
      if (!d.isNaN && d > maxDensity) maxDensity = d;
    }
    var maxEnd = 0.0;
    for (final e in endSeries) {
      if (!e.isNaN && e > maxEnd) maxEnd = e;
    }

    // Run replay to get Surface GF + Max GF. Uses the same cached engine
    // instance as the chart (_decoEngine), so no redundant computation when
    // the chart has already run the replay for the same key.
    final decoAlgo = _annotationsNotifier.displayDecoAlgorithm == 'vpmb'
        ? DecoAlgorithm.vpmb
        : DecoAlgorithm.zhl16c;
    final decoReplay = _decoEngine.replay(
      diveId: widget.dive.id,
      samples: _replayStream(samples),
      gasMixes: gasMixes,
      algorithm: decoAlgo,
      vpmbConservatism: widget.settingsNotifier.vpmbConservatism,
      gfLow: widget.dive.gfLow,
      gfHigh: widget.dive.gfHigh,
      surfacePressureBar: _surfacePressureBar,
    );
    final surfaceGf = decoReplay.surfaceGfFinal;
    final maxGf = decoReplay.maxGf99;

    // Amber above the effective GF high, red above the M-value. Peak GF99
    // is the number to judge against GF high; SurfGF is the end-of-dive
    // value.
    Color colourForGf(double gf) =>
        gfBandColor(gf, gfHigh: _effectiveGfHigh);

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

    final dive = widget.dive;
    final stackEnd = dive.stackRemainingAtEndSeconds;
    final stackStart = dive.stackRemainingAtStartSeconds;
    final stackCfg = dive.configuredStackSeconds;
    final stackLabel = stackEnd == null ? '—' : formatStackHm(stackEnd);
    final stackUsed = (stackEnd != null && stackStart != null)
        ? formatStackUsedMs(stackStart - stackEnd)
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
      // Width per cell at ~80px lands at 4 columns on iPhone-portrait (374
      // available / 80 ≈ 4.7 → 4 cells fit with spacing). Below that, wrap
      // to a second line. Tablets / desktop windows stay single-row.
      const minCellWidth = 80.0;
      final cellWidth =
          (constraints.maxWidth - 16) / cells.length; // 16 = horizontal padding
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
    });
  }

  /// Active tanks (those with non-zero start or end pressure), sorted
  /// diluent → oxygen → other.
  List<DiveTank> _activeTanks() {
    final list = _decodeTanks()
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
            '${labelForTank(t, _notifier.mappedCylinders)} '
            '${t.beginPressureBar.round()}→${t.endPressureBar.round()}',
            style: AppTypography.readoutSm.copyWith(color: scheme.onSurface),
          ),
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
/// Whether any of the three raw cell-millivolt channels carries a reading.
bool _hasCellMv(SampleSet s) {
  for (final ch in [s.cellMv0, s.cellMv1, s.cellMv2]) {
    for (final v in ch) {
      if (v != 0) return true;
    }
  }
  return false;
}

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
