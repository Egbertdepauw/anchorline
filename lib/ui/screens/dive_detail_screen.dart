import 'dart:io';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../data/db/database.dart';
import '../../data/db/dive_annotations_dao.dart';
import '../../data/db/dive_dao.dart';
import '../../data/db/equipment_dao.dart';
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;
import 'package:subsurface_core/data/models/sample_set.dart';
import '../../data/models/dive_attachment.dart';
import 'package:subsurface_core/data/sample_codec/active_per_mix.dart';
import 'package:subsurface_core/data/sample_codec/dive_stats.dart';
import '../../sync/attachments/attachment_downloader.dart';
import '../notifiers/dive_annotations_notifier.dart';
import '../notifiers/dive_attachments_notifier.dart';
import '../notifiers/dive_detail_notifier.dart';
import '../notifiers/settings_notifier.dart';
import '../util/attachment_picker.dart';
import '../util/format.dart';
import '../widgets/background_watermark.dart' show SuppressWatermark;
import '../widgets/dive_annotations_section.dart';
import '../widgets/dive_bailout_carry_section.dart';
import '../widgets/dive_cylinders_section.dart';
import '../widgets/dive_detail_tabs.dart';
import '../widgets/dive_possible_duplicates_banner.dart';
import '../widgets/dive_information_section.dart';
import '../widgets/dive_media_tab.dart';
import '../widgets/dive_equipment_section.dart';
import '../widgets/cell_data_chart.dart';
import 'dive_detail/bailout_panel.dart';
import 'dive_detail/dive_detail_inputs.dart';
import 'dive_detail/profile_panel.dart';
import 'dive_detail/stats_panel.dart';
import 'dive_detail/summary_header.dart';
import 'fullscreen_chart_screen.dart';
import 'image_viewer_screen.dart';
import 'pdf_viewer_screen.dart';
import 'sites_map_screen.dart';
import '../widgets/tissue_saturation_heatmap.dart';
import '../widgets/trace_segmented_bar.dart';
import '../theme/tokens.dart';
import '../../analysis/breathed_gas_series.dart';
import '../../analysis/bailout/bailout_carry_resolver.dart'
    show isCcrDiveMode, isOpenCircuitDiveMode;
import '../../analysis/deco/replay_engine.dart';
import '../../analysis/deco/replay_result.dart';
import '../../analysis/deco/sample_set_stream.dart';
import '../../analysis/bailout/overhead_turn.dart';

class DiveDetailScreen extends StatefulWidget {
  final Dive dive;
  final DiveDao dao;
  final DiveAnnotationsDao annotationsDao;
  final EquipmentDao equipmentDao;
  final SettingsNotifier settingsNotifier;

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

  /// Anchorline-internal sequence number used for the `#N` label. See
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

  /// The replay of this dive under the algorithm and settings on screen.
  /// Every deco readout goes through here, so they can't disagree on the
  /// inputs and share the engine's cached result. [triggerSampleIdx] also
  /// captures the tissue state at that sample, for the bailout check.
  DecoReplayResult _replayDeco(
    SampleSet samples,
    List<DiveGasMix> gasMixes, {
    int? triggerSampleIdx,
  }) =>
      _decoEngine.replay(
        diveId: widget.dive.id,
        samples: _replayStream(samples),
        gasMixes: gasMixes,
        algorithm: _annotationsNotifier.displayDecoAlgorithm == 'vpmb'
            ? DecoAlgorithm.vpmb
            : DecoAlgorithm.zhl16c,
        vpmbConservatism: widget.settingsNotifier.vpmbConservatism,
        gfLow: widget.dive.gfLow,
        gfHigh: widget.dive.gfHigh,
        triggerSampleIdx: triggerSampleIdx,
        surfacePressureBar: _surfacePressureBar,
      );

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
        tanks: decodeDiveTanks(widget.dive),
        mappedCylinders: _notifier.mappedCylinders,
        gasMixes: gasMixes,
        useSpeedColoredGraph: useSpeedColored,
        endCountsOxygen: widget.settingsNotifier.endCountsOxygen,
        isCcr: isCcrDiveMode(widget.dive.diveMode),
        surfacePressureMbar: _surfacePressureMbar,
        decoReplay: decoReplay,
        gfHigh: effectiveGfHigh(widget.dive, widget.settingsNotifier),
      ),
    ));
  }

  /// The surface atmospheric pressure the dive computer recorded for this
  /// dive. Feeds the density and END series and every replay-engine call, so
  /// the overlays agree with the replay and SurfGF / GF99 match what
  /// Subsurface computes for the same data — without this the engine
  /// falls back to a hard-coded 1.013 bar and the resulting GF inflates
  /// by a few points on weather days, more at altitude.
  int get _surfacePressureMbar =>
      effectiveSurfacePressureMbar(widget.dive.atmosphericPressureMbar);

  double get _surfacePressureBar => _surfacePressureMbar / 1000.0;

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

  /// Opens the dive's site on the map. Same target the bigger map on the
  /// Information tab uses, so both entry points stay consistent.
  void _openSiteMap(double lat, double lon) {
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => SitesMapScreen(
        dao: widget.annotationsDao,
        currentLat: lat,
        currentLon: lon,
        settingsNotifier: widget.settingsNotifier,
      ),
    ));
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

    if (widget.wrappedInPager) {
      // Parent owns Scaffold/AppBar/DefaultTabController/TabBar/PopScope
      // so the top chrome stays fixed while only the body slides between
      // dives.
      return _buildPagerBody();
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
          // A solo screen has no siblings to step to; [DiveDetailPager]
          // draws its own app bar with working buttons.
          const IconButton(
            tooltip: 'Previous dive',
            icon: Icon(Icons.chevron_left),
            onPressed: null,
          ),
          const IconButton(
            tooltip: 'Next dive',
            icon: Icon(Icons.chevron_right),
            onPressed: null,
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
              length: DiveDetailTab.values.length,
              child: Column(
                children: [
                  const DiveDetailTabBar(),
                  Expanded(
                    child: TabBarView(
                      children: _buildTabBodies(),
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
  Widget _buildPagerBody() {
    if (_notifier.loading && _notifier.samples == null) {
      return const Center(child: CircularProgressIndicator());
    }
    return TabBarView(children: _buildTabBodies());
  }

  List<Widget> _buildTabBodies() => [
        for (final tab in DiveDetailTab.values)
          switch (tab) {
            DiveDetailTab.details => _buildDetailsTab(),
            DiveDetailTab.information => _buildInformationTab(),
            DiveDetailTab.media => _buildMediaTab(),
            DiveDetailTab.equipment => _buildEquipmentTab(),
          },
      ];

  /// Tab 1 — every per-dive thing except cylinders/gasses, which moved
  /// to the Equipment tab. Returns a SingleChildScrollView so the body
  /// scrolls independently of the tab bar above it.
  Widget _buildDetailsTab() {
    final dive = widget.dive;
    final samples = _notifier.samples;
    final lat = _annotationsNotifier.siteLatitude;
    final lon = _annotationsNotifier.siteLongitude;
    final turn =
        samples != null && _isCcrOverhead ? _turnOf(samples) : null;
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
          DiveSummaryHeader(
            dive: dive,
            samples: samples,
            siteName: _annotationsNotifier.siteName,
            buddies: _annotationsNotifier.buddies,
            rating: _annotationsNotifier.rating,
            onOpenMap: lat != null && lon != null
                ? () => _openSiteMap(lat, lon)
                : null,
          ),
          if (samples != null) ...[
            DiveProfilePanel(
              dive: dive,
              samples: samples,
              crosshairIndex: _notifier.crosshairIndex,
              cellsBySlot: _notifier.activeCells,
              mappedCylinders: _notifier.mappedCylinders,
              turnIndex: turn?.sampleIndex,
              annotationsNotifier: _annotationsNotifier,
              settingsNotifier: widget.settingsNotifier,
              replayDeco: _replayDeco,
              onCrosshairChanged: _notifier.setCrosshairIndex,
              onCrosshairReleased: _notifier.clearCrosshair,
              onOpenFullscreen: _openFullscreenChart,
            ),
            DiveStatsPanel(
              dive: dive,
              samples: samples,
              mappedCylinders: _notifier.mappedCylinders,
              settingsNotifier: widget.settingsNotifier,
              replayDeco: _replayDeco,
            ),
            _buildCellDataGraphSection(),
            _buildTissueHeatmapSection(),
            _buildAnnotationsSection(),
            if (!_isOpenCircuit)
              DiveBailoutPanel(
                dive: dive,
                // Carry rows are written against annotationsDiveId
                // (principle 5), so read them there too, or a merged dive
                // falls back to standard gases (#298).
                carryDiveId: widget.annotationsDiveId ?? widget.dive.id,
                samples: samples,
                mappedCylinders: _notifier.mappedCylinders,
                overhead:
                    isCcrDiveMode(dive.diveMode) ? _effectiveOverhead : null,
                turn: turn,
                equipmentDao: widget.equipmentDao,
                annotationsNotifier: _annotationsNotifier,
                settingsNotifier: widget.settingsNotifier,
                replayDeco: _replayDeco,
              ),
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

  /// The media tab (files + links).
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

  /// The equipment tab: gas-mix → cylinder mapping + the freeform fields
  /// (suit / undersuit / weight system / DPV / camera).
  Widget _buildEquipmentTab() {
    final samples = _notifier.samples;
    final gasMixes = decodeDiveGasMixes(widget.dive);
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
            tanks: decodeDiveTanks(widget.dive),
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
  /// * Other files on mobile → `SharePlus.share` (iOS sandbox makes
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
            await SharePlus.instance.share(ShareParams(
              files: [XFile(cached.path)],
              sharePositionOrigin: origin,
            ));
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
                  replay: _replayDeco(samples, decodeDiveGasMixes(widget.dive)),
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

  Widget _buildAnnotationsSection() {
    final samples = _notifier.samples;
    if (samples == null) return const SizedBox.shrink();

    final gasMixes = decodeDiveGasMixes(widget.dive);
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
      // The Equipment tab shows the gas-mix → cylinder mapping
      // (see DiveCylindersSection).
      showGasMixes: false,
    );
  }
}
