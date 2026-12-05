/// Phase D — pure-Dart sync planner.
///
/// The planner walks CCRLog state plus a parsed snapshot of the cloned
/// Subsurface repo and emits a [SyncPlan] describing every file write
/// the orchestrator should perform. This file does no I/O and knows
/// nothing about git — it's deliberately easy to unit-test.
///
/// Why pure-Dart: Phase A (parser/serializer) and Phase B (mapper) are
/// already pure-Dart, so layering the *planning* on top of them lets us
/// drive the whole CCRLog → Subsurface transformation in tests without
/// booting PowerSync, libgit2, or the filesystem. The orchestrator
/// (Phase D, [SubsurfaceSyncOrchestrator]) handles the impure half:
/// reading DAOs, calling [RemoteSnapshot], writing files, and pushing.
///
/// Three non-obvious behaviours, the first two lifted from
/// `docs/subsurface_format_notes.md`:
///
/// 1. **Top-level `divecomputerid` dedup is keyed on `serial`, not on
///    `deviceid`.** Subsurface computes `deviceid` via a libdc-side
///    hash of (model + serial); we don't have that hash, so we emit a
///    stable derivative. If we deduped on our `deviceid` we'd happily
///    let two `divecomputerid` lines coexist for the same physical
///    computer — one libdc-imported, one CCRLog-emitted. We dedup on
///    `serial`, the field that actually identifies the hardware, and
///    keep whichever line is already in the file (so we don't blow
///    away a Subsurface-imported entry that has the "right" deviceid).
///
/// 2. **Which remote dive a CCRLog dive is, [matchRemoteDives] decides**,
///    over every recording of every remote dive. A match is written to the
///    folder and Dive file it was found in, rather than allocating a fresh
///    NNN. This avoids double-emitting the same dive after the user pushes
///    once from CCRLog and once via Subsurface itself. When it is ambiguous,
///    nothing is written for the dive and it is listed.
///
/// 3. **Dives from other brands are merged, never created.** The mapper
///    writes Shearwater dives: model names, three cells from millivolts,
///    its own deviceid/diveid. A dive with `dc_family` set, or with a
///    vendor that is set and isn't Shearwater
///    ([SubsurfaceDiveInput.isOtherBrand]), that matches a remote dive
///    gets the merge of the Dive-NNN lines CCRLog owns and holds a value
///    for, and its site, and nothing else: its Divecomputer file and
///    00-Subsurface are left alone.
///    One that matches no remote dive is left out, unnumbered, and counted
///    in [SyncPlanStats.otherBrandDives]. Keeps the user's notes on dives
///    already on Subsurface Cloud flowing after a download refreshes them.
library;

import 'format/subsurface_format.dart';
import 'format/subsurface_serializer.dart';
import 'mapper.dart';
import 'remote_dive_matcher.dart';
import 'repo_layout.dart';

import 'sync_inputs.dart';
import 'package:subsurface_core/data/models/annotation.dart';
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix, DiveTank;
import 'package:subsurface_core/data/models/sample_set.dart';

/// Bundles one CCRLog dive with everything the mapper needs to emit it.
///
/// The orchestrator builds these from its DAO calls and hands the list
/// to the planner. The planner doesn't talk to DAOs itself — that keeps
/// it pure.
class CcrlogDiveBundle {
  CcrlogDiveBundle({
    required this.dive,
    required this.samples,
    required this.annotation,
    required this.gasMixes,
    required this.tanks,
    required this.cylindersByMixIndex,
    required this.userDiveComputers,
  });

  final SubsurfaceDiveInput dive;
  final SampleSet samples;
  final DiveAnnotation? annotation;
  final List<DiveGasMix> gasMixes;
  final List<DiveTank> tanks;
  final Map<int, SubsurfaceCylinderInput> cylindersByMixIndex;

  /// All known CCRLog dive computers — the mapper uses these to build
  /// the top-level `divecomputerid` lines. The same list is passed for
  /// every bundle (it's a property of the user's setup, not the dive).
  /// We carry it on the bundle for symmetry with the rest of the state.
  final List<SubsurfaceDiveComputerInput> userDiveComputers;
}

/// One existing dive, recovered from the remote-repo snapshot.
class ExistingRemoteDive {
  ExistingRemoteDive({
    required this.folderSegments,
    required this.diveNumber,
    required this.diveFileName,
    required this.serial,
    required this.startTime,
    required this.recordings,
    required this.diveLines,
    this.hasUnusableRecording = false,
    this.divecomputerLines = const [],
    this.diveFiles = const [],
  });

  /// Folder path components as they are on disk, e.g.
  /// `['2026', '04', '04-Sat-13=30=15']`, or four of them in a trip.
  final List<String> folderSegments;

  /// The number in [diveFileName]; 0 for an unnumbered dive (`Dive`).
  final int diveNumber;

  /// The name of the Dive file as it is on disk (`Dive-42`, `Dive-042`,
  /// `Dive`). A change to the dive is written there.
  final String diveFileName;

  /// Every recording in the folder that could be read, each with its own
  /// vendor and serial. This is what matching looks at.
  final List<RemoteRecording> recordings;

  /// True when the folder also has a Divecomputer file that could not be
  /// read, so which computers recorded the dive is not fully known.
  final bool hasUnusableRecording;

  /// The serial of the first Divecomputer file (the bare one when there is
  /// one), read per brand (hex for Shearwater, decimal for most others).
  /// 0 when it parsed but had no usable `Serial` line (manually added dives,
  /// computers Subsurface logged no serial for): the bootstrap stores those
  /// dives with `dcSerial` 0, so they match. Null when that file could not
  /// be read.
  final int? serial;

  /// Epoch seconds, from the folder name read as UTC.
  final int startTime;

  /// The parsed lines of `<folder>/<diveFileName>` at scan time. The merge
  /// in the planner fills CCRLog-owned lines into these. Empty when the file
  /// has no content or could not be read; such a dive is never written.
  final List<SsLine> diveLines;

  /// Parsed lines of the first Divecomputer file, empty when it could not
  /// be read. No Divecomputer file of an existing dive is ever written.
  final List<SsLine> divecomputerLines;

  /// Names of the folder's Dive files as written (`Dive-042` and `Dive-42`
  /// both, and an unnumbered `Dive`), when there is more than one. Subsurface writes one
  /// per folder; an early CCRLog build added a second to 434 folders of
  /// one logbook (#384). Which of them Subsurface shows can't be told from
  /// here, so the planner writes to none. Empty for the usual single file.
  final List<String> diveFiles;

  bool get hasSeveralDiveFiles => diveFiles.length > 1;
}

/// Diagnostic counters the orchestrator surfaces in its result.
class SyncPlanStats {
  SyncPlanStats({
    required this.newDives,
    required this.updatedDives,
    required this.skippedDives,
    required this.abortedDives,
    required this.otherBrandDives,
  });

  final int newDives;
  final int updatedDives;

  /// CCRLog dives that already match the remote byte-for-byte — no
  /// rewrite needed. These don't appear in [SyncPlan.diveIdsPlanned]
  /// because the orchestrator should not stamp `subsurface_uploaded_at`
  /// on a dive that didn't actually end up in this commit.
  final int skippedDives;

  /// The number of [SyncPlan.abortedDives].
  final int abortedDives;

  /// Dives from other brands ([SubsurfaceDiveInput.isOtherBrand]) that
  /// match no dive on the remote. The writer only writes Shearwater dives,
  /// so nothing is written for these and they get no `Dive-NNN` number.
  final int otherBrandDives;
}

/// Why the planner left something on Subsurface as it was. Surfaced to the
/// user in the UI's status block; not an error condition.
enum AbortReason {
  /// A new dive whose folder or start time the remote already has (or whose
  /// folder another dive in this plan takes), or that starts close to a
  /// remote dive whose recordings can't all be read and so may be this one.
  /// Writing it could replace that folder's Divecomputer file, which belongs
  /// to the dive computer that recorded it, or add the dive twice.
  divecomputerProtected,

  /// The existing Dive-NNN can't be read, so there is nothing to merge into.
  foreignEditConflict,

  /// Subsurface holds a different value for fields CCRLog has too. Its
  /// values stay (#359). The dive's other fields may still be written.
  keptSubsurfaceValue,

  /// The dive's folder holds more than one `Dive-NNN` file (#384). Which
  /// one Subsurface shows isn't known, so neither is written to.
  multipleDiveFiles,

  /// More than one dive, here or in Subsurface, could be this one. Nothing
  /// is written for it, as it can't be told which dive it would change.
  ambiguousMatch,
}

/// A dive the planner declined to write, in whole or in part (see
/// [AbortReason]). Not an exception: sync still succeeds for the rest.
class AbortedDive {
  AbortedDive({
    required this.dive,
    required this.reason,
    required this.conflictingLines,
  });

  final SubsurfaceDiveInput dive;
  final AbortReason reason;

  /// The fields concerned (e.g. `notes`, `site name`), shown to the user
  /// so they can find them. Empty for [AbortReason.divecomputerProtected]
  /// and [AbortReason.ambiguousMatch].
  final List<String> conflictingLines;
}

class SyncPlan {
  SyncPlan({
    required this.filesToWrite,
    required this.diveIdsPlanned,
    required this.stats,
    required this.abortedDives,
  });

  /// Files to (re)write. Keys are POSIX paths relative to the repo
  /// root. Includes Dive-NNN, Divecomputer, Site-XXXX, and the merged
  /// 00-Subsurface (when the merge produced a different output than the
  /// existing file).
  final Map<String, String> filesToWrite;

  /// CCRLog dive ids that the planner included in this plan, in the
  /// order they were planned. Used by the orchestrator to mark them
  /// uploaded after a successful push.
  final List<String> diveIdsPlanned;

  final SyncPlanStats stats;

  /// Dives the planner declined to write, in whole or in part. A
  /// [AbortReason.keptSubsurfaceValue] dive can also be in [diveIdsPlanned].
  final List<AbortedDive> abortedDives;
}

class SyncPlanner {
  SyncPlanner({CcrlogToSubsurfaceMapper? mapper})
      : _mapper = mapper ?? CcrlogToSubsurfaceMapper();

  final CcrlogToSubsurfaceMapper _mapper;

  /// Dive-NNN line keys CCRLog writes. For existing dives the merge only
  /// fills in these, where Subsurface has no value (#359); everything else
  /// is left verbatim. Spec:
  /// docs/superpowers/specs/2026-05-11-subsurface-write-direction-phase-1-design.md
  static const _ownedDiveLineKeys = {
    'rating',
    'visibility',
    'wavesize',
    'current',
    'surge',
    'chill',
    'airtemp',
    'watertemp',
    'tags',
    'buddy',
    'suit',
    'notes',
    'weightsystem',
    // divemaster is always emitted by the mapper as empty; treat as
    // owned so we don't trip a foreign-edit conflict on Subsurface's
    // identical empty line.
    'divemaster',
    // divesiteid is NOT owned. CCRLog's _siteIdFor() is a SHA-256 of
    // (lat,lon); Subsurface's UUIDs are random-at-site-creation. The
    // two never agree, so substituting CCRLog's hash here rewrites the
    // line on every existing dive that has a site (2026-05-11 smoke:
    // 273 dives flagged as "updated" purely due to this mismatch).
    // Preserving existing's hash keeps Dive-NNN ↔ Site-XXX pointers
    // stable across CCRLog→Subsurface pushes. The site-mapping step
    // below writes an existing dive's site into the Site file its
    // divesiteid points to, and points a new dive at an existing Site
    // file with the same coords and name, so we don't create orphan
    // Site-CCRLOGHASH duplicates (see _resolveSiteHex).
  };

  /// Build a plan from CCRLog state + the parsed remote-repo snapshot.
  ///
  /// See the type docs above for what each input means; in particular:
  /// - [remoteDives] are matched against [ccrlogDives] ([matchRemoteDives])
  ///   to reuse folder / Dive file assignments.
  /// - [otherLocalDives] is every local dive that is not in [ccrlogDives] but
  ///   still claims a remote dive: soft-deleted ones, and live ones that
  ///   can't be planned yet (no samples). They take part in the matching and
  ///   are never written or listed.
  /// - [existingMaxDiveNumber] is the highest `Dive-NNN` seen on the
  ///   remote. Not used for numbering any more: a new dive follows the
  ///   remote dive before it by date (#384).
  /// - [existingTopLevel] is merged into so we don't blow away
  ///   Subsurface- or libdc-imported state.
  /// - [existingSites] is merged into so user-typed
  ///   description/notes/geo lines on existing Site files are preserved
  ///   (CCRLog only fills in `name` + `gps`).
  /// - [existingPaths] is every file the remote has, readable or not, so a
  ///   file that couldn't be parsed is not taken for an absent one, and a
  ///   folder that couldn't be read not for a free start time.
  SyncPlan plan({
    required List<CcrlogDiveBundle> ccrlogDives,
    required List<ExistingRemoteDive> remoteDives,
    required int existingMaxDiveNumber,
    required List<SsLine> existingTopLevel,
    required Map<String, List<SsLine>> existingSites,
    Set<String> existingPaths = const {},
    List<LocalDiveKey> otherLocalDives = const [],
  }) {
    final filesToWrite = <String, String>{};
    final diveIdsPlanned = <String>[];
    final newDives = <SubsurfaceDiveInput>[];
    final updatedDives = <SubsurfaceDiveInput>[];
    final abortedDives = <AbortedDive>[];
    var skipped = 0;
    var otherBrand = 0;

    // Whether the remote had any parseable Dive-NNN at the start of this
    // plan. Drives the dc-counter preference below: we only honour the
    // dive computer's own dive number when seeding a fresh Subsurface
    // repo. Once any live dive exists in Subsurface, we switch to
    // sequential numbering — the dive computer's counter may be far
    // ahead of the user's Subsurface logbook (Petrel reset, second-hand
    // DC, dives logged in another tool first) and continuing in lockstep
    // produces giant gaps like Dive-1146 sitting next to Dive-713.
    final remoteHadDives = remoteDives.isNotEmpty;

    // The numbered dives a new dive is numbered after, as Subsurface does
    // it: the latest by start time at or before the new dive, plus one
    // (#384). The highest number anywhere is no guide: one stray high
    // number (an orphan Dive-1145, or the copies an early build put beside
    // 434 old dives) put every later dive past it. A folder with more than
    // one Dive-NNN is no anchor, as which number goes with its date isn't
    // known. Folders without a recording that can be read aren't in
    // [remoteDives] and so aren't anchors either. Dives in a trip are, and
    // so is an unnumbered `Dive` (number 0), as in Subsurface.
    final numberedDives = <({int startTime, int diveNumber})>[
      for (final d in remoteDives)
        if (!d.hasSeveralDiveFiles)
          (startTime: d.startTime, diveNumber: d.diveNumber),
    ];
    // Every number the remote uses, in any folder and spelling, is walked
    // past, so a new dive never repeats one; the plan's own are added as
    // they are given.
    final remoteDiveNumbers = <int>{
      for (final d in remoteDives) ...[
        d.diveNumber,
        for (final name in d.diveFiles) ?diveFileNumber(name),
      ],
      for (final path in existingPaths) ?diveFileNumber(path.split('/').last),
    };

    // Process bundles oldest-first so sequential allocations land in
    // chronological order in Subsurface. Without this, callers passing
    // newest-first lists (DiveDao.getAllDives is DESC by start_time)
    // would assign higher dive numbers to earlier dates — the user-
    // visible inversion that prompted this sort.
    final sortedDives = [...ccrlogDives]
      ..sort((a, b) => a.dive.startTime.compareTo(b.dive.startTime));

    // Build coords → existing hexIds map from Subsurface's Site files.
    // Subsurface's UUIDs are random-at-creation; CCRLog's _siteIdFor is
    // SHA-256(lat,lon). They never agree, so when we map a CCRLog site
    // we must look up Subsurface's hex instead of trusting the mapper's
    // hash — otherwise every site becomes an orphan duplicate under
    // CCRLog's hash. Distinct sites can share the exact same coords.
    final existingHexesByCoords = _indexSitesByCoords(existingSites);

    // Mapped sites accumulate keyed by hexId so two CCRLog dives at the
    // same site collapse to one Site write. Last writer wins on
    // collision.
    final mappedSitesByHexId = <String, MappedSite>{};

    // Track the userDiveComputers we encountered (for the top-level
    // delta). The bundles all carry the same list, but we don't want to
    // assume that — gather seen ones and dedup by serial.
    final dcsBySerial = <int, SubsurfaceDiveComputerInput>{};

    final matches = matchRemoteDives(
      locals: [
        ...otherLocalDives,
        for (final b in ccrlogDives) _localKey(b.dive),
      ],
      remotes: [
        for (final d in remoteDives)
          (startTime: d.startTime, recordings: d.recordings),
      ],
    );
    final occupied = _occupiedTimes(remoteDives, existingPaths);

    for (final bundle in sortedDives) {
      final dive = bundle.dive;
      final ExistingRemoteDive? existing;
      switch (matches[dive.id]!) {
        case Ambiguous():
          abortedDives.add(AbortedDive(
            dive: dive,
            reason: AbortReason.ambiguousMatch,
            conflictingLines: const [],
          ));
          continue;
        case Matched(:final index):
          final found = remoteDives[index];
          // A match a few seconds off is only as good as the folders around
          // it: one whose recordings can't all be read may be this very
          // dive, at this very second. Writing then could fill another
          // dive with this one's values.
          final foundFolder = found.folderSegments.join('/');
          if (found.startTime != dive.startTime &&
              occupied.unusable.entries.any((u) =>
                  u.key != foundFolder &&
                  (u.value - dive.startTime).abs() <=
                      kSameDiveWindowSeconds)) {
            abortedDives.add(AbortedDive(
              dive: dive,
              reason: AbortReason.ambiguousMatch,
              conflictingLines: const [],
            ));
            continue;
          }
          existing = found;
        case NoMatch():
          existing = null;
      }

      // A dive from another brand that the remote doesn't have is left out
      // before anything is mapped or numbered: the mapper would write it
      // as a Shearwater dive. One the remote has is merged below.
      if (existing == null && dive.isOtherBrand) {
        otherBrand += 1;
        continue;
      }

      // The dive's site as CCRLog would write it, and the Site file it
      // goes into (set in the branches below).
      final mappedSite = bundle.annotation == null
          ? null
          : _mapper.mapSite(bundle.annotation!);
      String? siteHex;
      final kept = <String>[];

      final int diveNumber;
      final List<String> folderSegments;

      if (existing != null) {
        // ── Existing dive: merge CCRLog-owned lines, never touch Divecomputer
        diveNumber = existing.diveNumber;
        folderSegments = existing.folderSegments;

        // Filling in one of two Dive-NNN files can land in the one
        // Subsurface doesn't show, as it did in #384. Leave it to the user.
        if (existing.hasSeveralDiveFiles) {
          abortedDives.add(AbortedDive(
            dive: dive,
            reason: AbortReason.multipleDiveFiles,
            conflictingLines: existing.diveFiles,
          ));
          continue;
        }

        // If the scan failed to parse the on-disk Dive file (corrupt or
        // unreadable file but a sibling Divecomputer parsed and gave us the
        // match), diveLines is empty. Merging against an empty baseline
        // would write the full CCRLog emission as if it were a brand-new
        // dive — exactly the silent-overwrite class of bug Phase 1 exists
        // to prevent. Abort instead.
        if (existing.diveLines.isEmpty) {
          abortedDives.add(AbortedDive(
            dive: dive,
            reason: AbortReason.foreignEditConflict,
            conflictingLines: const ['<unreadable Dive-NNN>'],
          ));
          continue;
        }

        if (mappedSite != null) {
          siteHex = _resolveSiteHex(
            mappedSite,
            pointedHex: _divesiteIdOf(existing.diveLines),
            existingSites: existingSites,
            existingHexesByCoords: existingHexesByCoords,
          );
        }

        // A dive from another brand needs only its Dive-NNN lines: its
        // Divecomputer file is never written (below), so its samples don't
        // go through the Shearwater recording builder, which a throw there
        // would turn into a failed sync.
        //
        // It also brings only the owned lines CCRLog holds a value for. A
        // libdivecomputer download keys onto Subsurface's own copy of the
        // same dive, and the mapper's empty `buddy ""`, `suit ""` and
        // `divemaster ""` would blank Subsurface's values. The cost: a buddy
        // cleared in CCRLog on such a dive is not cleared on Subsurface.
        final ours = dive.isOtherBrand
            ? null
            : _mapper.mapDive(
                dive: dive,
                samples: bundle.samples,
                annotation: bundle.annotation,
                gasMixes: bundle.gasMixes,
                tanks: bundle.tanks,
                cylindersByMixIndex: bundle.cylindersByMixIndex,
                nextSubsurfaceDiveNumber: diveNumber,
              );
        final ourDiveLines = ours?.diveLines ??
            [
              for (final line in _mapper.mapDiveLines(
                dive: dive,
                samples: bundle.samples,
                annotation: bundle.annotation,
                gasMixes: bundle.gasMixes,
                tanks: bundle.tanks,
                cylindersByMixIndex: bundle.cylindersByMixIndex,
              ))
                if (!_isEmptyOwnedLine(line)) line,
            ];

        final mergedLines = _mergeDiveLines(
          existing: existing.diveLines,
          ours: ourDiveLines,
          kept: kept,
        );

        final mergedText = serializeSubsurfaceFile(
          SubsurfaceFile(lines: mergedLines),
        );
        final existingText = serializeSubsurfaceFile(
          SubsurfaceFile(lines: existing.diveLines),
        );

        if (mergedText == existingText) {
          skipped += 1;
          // Fall through so site / 00-Subsurface side-effects still run.
        } else {
          final folderPath = folderSegments.join('/');
          filesToWrite['$folderPath/${existing.diveFileName}'] = mergedText;
          diveIdsPlanned.add(dive.id);
          updatedDives.add(dive);
        }
        // The Divecomputer file of an existing dive is never written, not
        // even one CCRLog wrote itself: it can't be told apart from one
        // edited in Subsurface since (#359).
      } else {
        // ── New dive: full Dive-NNN + Divecomputer write
        //
        // The folder must be free on the remote and in this plan: writing
        // into one that isn't would replace another recording. Nor may the
        // remote have a dive at this very second, under any folder name, or
        // within the matching window one whose recordings can't all be
        // read: that may be this dive, and adding it again would duplicate
        // it.
        folderSegments = _utcFolderSegments(dive.startTime);
        // A folder deeper in the month (`2026/04/<trip>/<dive>`) counts too,
        // even one whose trip name isn't a trip to us.
        final newFolder = '${folderSegments.join('/')}/';
        final month = '${folderSegments[0]}/${folderSegments[1]}/';
        final inTrip = '/${folderSegments[2]}/';
        if (existingPaths.any((path) =>
                path.startsWith(newFolder) ||
                path.startsWith(month) && path.contains(inTrip)) ||
            filesToWrite.keys.any((path) => path.startsWith(newFolder)) ||
            occupied.all.contains(dive.startTime) ||
            occupied.unusable.values.any((t) =>
                (t - dive.startTime).abs() <= kSameDiveWindowSeconds)) {
          abortedDives.add(AbortedDive(
            dive: dive,
            reason: AbortReason.divecomputerProtected,
            conflictingLines: const [],
          ));
          continue;
        }

        // When the remote starts empty (first sync into a fresh
        // Subsurface repo), prefer the dive computer's own number —
        // that lets the user's lifetime Petrel count survive the
        // initial seed. Once any parseable dive exists in the remote,
        // switch to walk-forward: continuing to honour dcDiveNumber
        // creates unbounded gaps when the DC counter is far ahead of
        // the Subsurface logbook (Petrel reset, second-hand unit,
        // dives previously logged in another tool). That's what
        // produced the Dive-1146/1147 vs Dive-713 inversion bug.
        if (!remoteHadDives &&
            dive.dcDiveNumber > 0 &&
            !remoteDiveNumbers.contains(dive.dcDiveNumber)) {
          diveNumber = dive.dcDiveNumber;
          remoteDiveNumbers.add(diveNumber);
        } else {
          // A dive older than every numbered one walks up from 1.
          var next = _numberBefore(numberedDives, dive.startTime);
          do {
            next += 1;
          } while (remoteDiveNumbers.contains(next));
          diveNumber = next;
          remoteDiveNumbers.add(diveNumber);
        }
        // The next new dive in this plan, later by the sort above, follows
        // this one.
        numberedDives.add((startTime: dive.startTime, diveNumber: diveNumber));

        final mapped = _mapper.mapDive(
          dive: dive,
          samples: bundle.samples,
          annotation: bundle.annotation,
          gasMixes: bundle.gasMixes,
          tanks: bundle.tanks,
          cylindersByMixIndex: bundle.cylindersByMixIndex,
          nextSubsurfaceDiveNumber: diveNumber,
        );

        // The mapper points the dive at CCRLog's hash; point it at the
        // Site file its site is written into instead.
        if (mappedSite != null) {
          siteHex = _resolveSiteHex(
            mappedSite,
            pointedHex: null,
            existingSites: existingSites,
            existingHexesByCoords: existingHexesByCoords,
          );
        }
        final diveLines = siteHex == null || siteHex == mapped.siteHexId
            ? mapped.diveLines
            : _withDivesiteId(mapped.diveLines, siteHex);

        final folderPath = folderSegments.join('/');
        filesToWrite['$folderPath/Dive-$diveNumber'] = serializeSubsurfaceFile(
          SubsurfaceFile(lines: diveLines),
        );
        filesToWrite['$folderPath/Divecomputer'] = serializeSubsurfaceFile(
          SubsurfaceFile(lines: mapped.divecomputerLines),
        );
        diveIdsPlanned.add(dive.id);
        newDives.add(dive);
      }

      // Site: stage it under the resolved hex; merged with the existing
      // file below.
      if (mappedSite != null && siteHex != null) {
        mappedSitesByHexId[siteHex] =
            MappedSite(hexId: siteHex, lines: mappedSite.lines);
        // The site the remote dive keeps pointing to, which isn't always
        // the one CCRLog's site is written into.
        final pointedHex =
            existing == null ? null : _divesiteIdOf(existing.diveLines);
        final existingSite = existingSites[pointedHex ?? siteHex];
        if (existingSite != null) {
          kept.addAll(_keptSiteFields(existingSite, mappedSite.lines));
        }
      }
      if (kept.isNotEmpty) {
        abortedDives.add(AbortedDive(
          dive: dive,
          reason: AbortReason.keptSubsurfaceValue,
          conflictingLines: kept,
        ));
      }

      // The mapper writes every computer as a Shearwater one, so another
      // brand's computer gets no `divecomputerid` line, and a dive from
      // another brand adds none to 00-Subsurface.
      if (!dive.isOtherBrand) {
        for (final dc in bundle.userDiveComputers) {
          if (dc.isOtherBrand) continue;
          dcsBySerial.putIfAbsent(dc.serial, () => dc);
        }
      }
    }

    // Emit Site files (merged with existing user-edited fields).
    for (final entry in mappedSitesByHexId.entries) {
      final hexId = entry.key;
      final mapped = entry.value;
      final existingLines = existingSites[hexId];
      // There, but unreadable: leave it.
      if (existingLines == null &&
          existingPaths.contains('01-Divesites/Site-$hexId')) {
        continue;
      }
      final mergedLines = existingLines == null
          ? mapped.lines
          : _mergeSiteLines(
              existing: existingLines,
              ours: mapped.lines,
            );
      final text = serializeSubsurfaceFile(
        SubsurfaceFile(lines: mergedLines),
      );
      // A Site file the merge leaves as it is is not written.
      if (existingLines != null &&
          text ==
              serializeSubsurfaceFile(SubsurfaceFile(lines: existingLines))) {
        continue;
      }
      filesToWrite['01-Divesites/Site-$hexId'] = text;
    }

    // 00-Subsurface: merge our delta into the existing top-level file.
    // A dive from another brand gets no fingerprint line: the mapper would
    // write Shearwater's model, serial and diveid into it.
    final delta = _mapper.topLevelDelta(
      dives: [
        ...newDives,
        for (final d in updatedDives)
          if (!d.isOtherBrand) d,
      ],
      diveComputers: dcsBySerial.values,
    );
    final mergedTopLevel = _mergeTopLevel(
      existing: existingTopLevel,
      delta: delta,
    );
    final mergedTopLevelText = serializeSubsurfaceFile(
      SubsurfaceFile(lines: mergedTopLevel),
    );
    final existingTopLevelText = serializeSubsurfaceFile(
      SubsurfaceFile(lines: existingTopLevel),
    );
    // An unreadable 00-Subsurface comes in as no lines; writing the delta
    // would replace the whole file.
    final topLevelUnreadable =
        existingTopLevel.isEmpty && existingPaths.contains('00-Subsurface');
    if (mergedTopLevelText != existingTopLevelText && !topLevelUnreadable) {
      filesToWrite['00-Subsurface'] = mergedTopLevelText;
    }

    return SyncPlan(
      filesToWrite: filesToWrite,
      diveIdsPlanned: diveIdsPlanned,
      stats: SyncPlanStats(
        newDives: newDives.length,
        updatedDives: updatedDives.length,
        skippedDives: skipped,
        abortedDives: abortedDives.length,
        otherBrandDives: otherBrand,
      ),
      abortedDives: abortedDives,
    );
  }

  static LocalDiveKey _localKey(SubsurfaceDiveInput dive) {
    final parserVersion = dive.parserVersion;
    return LocalDiveKey(
      id: dive.id,
      vendor: parserVersion == null
          ? dive.dcVendor
          : effectiveVendor(dive.dcVendor, parserVersion),
      serial: dive.dcSerial,
      startTime: dive.startTime,
    );
  }

  /// The start times of every dive folder on the remote, read or not, and
  /// by folder those where it isn't fully known which computers recorded
  /// the dive.
  static ({Set<int> all, Map<String, int> unusable}) _occupiedTimes(
    List<ExistingRemoteDive> remoteDives,
    Set<String> existingPaths,
  ) {
    final all = <int>{};
    final unusable = <String, int>{};
    final usableFolders = <String>{};
    for (final d in remoteDives) {
      all.add(d.startTime);
      if (d.hasUnusableRecording) {
        unusable[d.folderSegments.join('/')] = d.startTime;
      } else {
        usableFolders.add(d.folderSegments.join('/'));
      }
    }
    for (final path in existingPaths) {
      final segments = path.split('/');
      // A file can also sit in a subfolder of the dive's.
      for (final depth in const [3, 4]) {
        if (segments.length <= depth) break;
        final folder = parseDiveFolder(segments.sublist(0, depth));
        if (folder == null) continue;
        all.add(folder.startTime);
        final folderPath = folder.segments.join('/');
        if (!usableFolders.contains(folderPath)) {
          unusable[folderPath] = folder.startTime;
        }
      }
    }
    return (all: all, unusable: unusable);
  }

  // ── Dive-NNN merge ─────────────────────────────────────────────────

  /// Merge our CCRLog-emitted Dive-NNN lines into [existing]. Only a key in
  /// [_ownedDiveLineKeys] that Subsurface has no value for is filled in;
  /// every other line is preserved verbatim. Without the last synced state
  /// there is no telling which side changed, so a value Subsurface has is
  /// never replaced or blanked (#359).
  ///
  /// The keys where CCRLog holds a different value are added to [kept].
  /// Values that read the same ([_ownedReading]) are not different, however
  /// they are formatted (buddy spacing, weight decimals). A `weightsystem`
  /// group counts as one value.
  List<SsLine> _mergeDiveLines({
    required List<SsLine> existing,
    required List<SsLine> ours,
    required List<String> kept,
  }) {
    // Bucket our emission by key.
    final ourSingleByKey = <String, SsLine>{};
    final ourRepeatingByKey = <String, List<SsLine>>{};
    for (final line in ours) {
      final key = _lineKey(line);
      if (key == null) continue;
      if (key == 'weightsystem' || key == 'cylinder') {
        ourRepeatingByKey.putIfAbsent(key, () => []).add(line);
      } else {
        ourSingleByKey[key] = line;
      }
    }

    // Only owned keys are compared. CCRLog's and Subsurface's serializers
    // format the others (`cylinder`, `duration`) differently on every dive,
    // and those are kept verbatim anyway.
    // The keys Subsurface has a value for, on any line of the file.
    final filled = <String>{
      for (final line in existing)
        if (_lineKey(line) case final key? when !_isEmptyOwned(key, line)) key,
    };
    final present = <String>{};
    final merged = <SsLine>[];
    for (final line in existing) {
      final key = _lineKey(line);
      if (key == null || !_ownedDiveLineKeys.contains(key)) {
        merged.add(line);
        continue;
      }
      final ourLine = ourSingleByKey[key];
      if (!filled.contains(key) &&
          _isEmptyOwned(key, line) &&
          ourLine != null &&
          !_isEmptyOwned(key, ourLine)) {
        merged.add(ourLine);
        present.add(key);
        continue;
      }
      merged.add(line);
      if (present.add(key)) {
        final differs = ourRepeatingByKey.containsKey(key)
            ? !_sameGroupReading(
                key,
                existing.where((l) => _lineKey(l) == key),
                ourRepeatingByKey[key]!,
              )
            : ourLine != null &&
                !_isEmptyOwned(key, ourLine) &&
                existing.any((l) =>
                    _lineKey(l) == key &&
                    !_isEmptyOwned(key, l) &&
                    _ownedReading(key, l) != _ownedReading(key, ourLine));
        if (differs) kept.add(key);
      }
    }
    // Append owned lines we have but the existing file didn't. Only owned
    // keys, otherwise non-owned keys we also emit (e.g. `duration`) get
    // duplicated. An empty one adds nothing a reader would see.
    for (final entry in ourSingleByKey.entries) {
      if (!_ownedDiveLineKeys.contains(entry.key)) continue;
      if (present.contains(entry.key)) continue;
      if (_isEmptyOwned(entry.key, entry.value)) continue;
      merged.add(entry.value);
    }
    for (final entry in ourRepeatingByKey.entries) {
      if (!_ownedDiveLineKeys.contains(entry.key)) continue;
      if (present.contains(entry.key)) continue;
      merged.addAll(entry.value);
    }
    return merged;
  }

  /// What the bootstrap's read mapper (`SubsurfaceToCcrlogMapper`) takes
  /// from the owned Dive-NNN line [line], as a string. Two lines with the
  /// same reading give CCRLog the same value, so the merge treats them as
  /// equal:
  /// - `buddy` is the list of names split on `,` and trimmed, so
  ///   `"Adri , Bjorn Hack"` reads as `"Adri, Bjorn Hack"`;
  /// - the 1–5 ratings read as the clamped integer;
  /// - `airtemp` / `watertemp` read as °C to the 0.1 the mapper writes;
  /// - a `weightsystem` reads as its grams and description, so
  ///   `weight=0.0kg` equals `weight=0.0kg description=""`.
  /// Other quoted and scalar lines read as their value, and any other
  /// line as its rendered text.
  static String _ownedReading(String key, SsLine line) {
    switch (line) {
      case TagsLine():
        return line.renderFromFields();
      case WeightsystemLine():
        return _weightReading(line) ?? line.render();
      case QuotedLine(:final value) || ScalarLine(:final value):
        switch (key) {
          case 'buddy':
            return value
                .split(',')
                .map((name) => name.trim())
                .where((name) => name.isNotEmpty)
                .join(', ');
          case 'rating' ||
                'visibility' ||
                'wavesize' ||
                'current' ||
                'surge' ||
                'chill':
            final r = int.tryParse(value);
            if (r == null) return value;
            return (r > 0 ? r.clamp(1, 5) : 0).toString();
          case 'airtemp' || 'watertemp':
            return _celsius(value)?.toStringAsFixed(1) ?? value;
          default:
            return value;
        }
      default:
        return line.render();
    }
  }

  /// `<grams> "<description>"` for a `weightsystem` line, or null when it
  /// has no readable weight (the read mapper skips such lines). A missing
  /// description reads as an empty one, as the read mapper takes it.
  static String? _weightReading(WeightsystemLine line) {
    int? grams;
    var description = '';
    for (final field in line.fields) {
      if (field.key == 'weight' && field.value.endsWith('kg')) {
        final kg = double.tryParse(
            field.value.substring(0, field.value.length - 'kg'.length));
        if (kg != null) grams = (kg * 1000).round();
      } else if (field.key == 'description') {
        final v = field.value;
        description = v.length >= 2 && v.startsWith('"') && v.endsWith('"')
            ? v.substring(1, v.length - 1)
            : v;
      }
    }
    return grams == null ? null : '$grams "$description"';
  }

  /// True when the existing [existing] group and [ours] read the same,
  /// line by line, leaving out lines the read mapper skips.
  static bool _sameGroupReading(
    String key,
    Iterable<SsLine> existing,
    List<SsLine> ours,
  ) {
    List<String> readings(Iterable<SsLine> lines) => [
          for (final l in lines)
            if (l is! WeightsystemLine || _weightReading(l) != null)
              _ownedReading(key, l),
        ];
    final a = readings(existing);
    final b = readings(ours);
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// The 0–5 fields; 0 is "not set".
  static const _ratingKeys = {
    'rating',
    'visibility',
    'wavesize',
    'current',
    'surge',
    'chill',
  };

  /// True for an owned line that holds no value, such as the
  /// `divemaster ""`, `buddy ""` and `suit ""` the mapper always emits.
  /// The read mapper takes nothing from one.
  static bool _isEmptyOwned(String key, SsLine line) => switch (line) {
        QuotedLine() => _ownedReading(key, line).isEmpty,
        TagsLine(:final tags) => tags.isEmpty,
        ScalarLine() when _ratingKeys.contains(key) =>
          _ownedReading(key, line) == '0',
        ScalarLine(:final value) => value.trim().isEmpty,
        _ => false,
      };

  /// [_isEmptyOwned] for any Dive-NNN line: false for a line CCRLog
  /// doesn't own.
  bool _isEmptyOwnedLine(SsLine line) {
    final key = _lineKey(line);
    return key != null &&
        _ownedDiveLineKeys.contains(key) &&
        _isEmptyOwned(key, line);
  }

  /// `24.0°C` / `24.0 C` / `24.0` → 24.0, as the read mapper parses an
  /// environment temperature. Null when it is not a number.
  static double? _celsius(String value) {
    var v = value.trim();
    if (v.endsWith('°C')) {
      v = v.substring(0, v.length - 2);
    } else if (v.endsWith('C')) {
      v = v.substring(0, v.length - 1);
    }
    return double.tryParse(v.trim());
  }

  /// Return the key for any [SsLine] that has one, else null.
  ///
  /// `EventLine` / `SampleLine` live in `divecomputerLines`, not the
  /// `diveLines` this merge runs over — returning null for them (via the
  /// catch-all) is correct. If a future change ever emits them into
  /// `diveLines`, they would be treated as keyless and preserved verbatim;
  /// add explicit cases here if the conflict check should examine them.
  String? _lineKey(SsLine line) => switch (line) {
        ScalarLine l => l.key,
        QuotedLine l => l.key,
        TagsLine _ => 'tags',
        CylinderLine _ => 'cylinder',
        WeightsystemLine _ => 'weightsystem',
        GpsLine _ => 'gps',
        DivecomputerIdLine _ => 'divecomputerid',
        FingerprintLine _ => 'fingerprint',
        KeyvaluePairLine l => l.key,
        FlagLine l => l.key,
        _ => null,
      };

  /// The number of the latest of [dives] that starts at or before
  /// [startTime], the higher one on a tie; 0 when none does.
  static int _numberBefore(
    Iterable<({int startTime, int diveNumber})> dives,
    int startTime,
  ) {
    ({int startTime, int diveNumber})? best;
    for (final d in dives) {
      if (d.startTime > startTime) continue;
      if (best == null ||
          d.startTime > best.startTime ||
          d.startTime == best.startTime && d.diveNumber > best.diveNumber) {
        best = d;
      }
    }
    return best?.diveNumber ?? 0;
  }

  // ── Site merge ─────────────────────────────────────────────────────

  /// Build a coords → existing-hexes index from Subsurface's Site files.
  /// Used to reuse Subsurface's site UUIDs when CCRLog's SHA-256 hash
  /// would otherwise create a duplicate under a different filename.
  /// Distinct sites can share the exact same coords, so each key holds
  /// every hex at those coords, sorted so the pick is stable.
  Map<({int latE5, int lonE5}), List<String>> _indexSitesByCoords(
    Map<String, List<SsLine>> existingSites,
  ) {
    final out = <({int latE5, int lonE5}), List<String>>{};
    for (final entry in existingSites.entries) {
      final coords = _coordsOf(entry.value);
      if (coords != null) out.putIfAbsent(coords, () => []).add(entry.key);
    }
    for (final hexes in out.values) {
      hexes.sort();
    }
    return out;
  }

  /// Resolve the hex of the Site file CCRLog writes [mapped] into.
  /// [pointedHex] is the `divesiteid` of the dive's existing Dive-NNN,
  /// null for a new dive. In order:
  /// 1. An existing Site at the same coords with the same name, the one
  ///    the dive points to first. Distinct Subsurface sites can share the
  ///    exact same GPS, so the coords alone do not say which site it is.
  /// 2. The Site the dive points to, when it is at the same coords: the
  ///    user renamed the site.
  /// 3. Otherwise a Site of its own under CCRLog's hash.
  /// The merge never rewrites an existing dive's `divesiteid`, so writing
  /// into its Site when CCRLog's site is elsewhere, or is another site at
  /// the same GPS, would rename or move a site other dives share.
  String _resolveSiteHex(
    MappedSite mapped, {
    required String? pointedHex,
    required Map<String, List<SsLine>> existingSites,
    required Map<({int latE5, int lonE5}), List<String>>
        existingHexesByCoords,
  }) {
    final coords = _coordsOf(mapped.lines);
    if (coords == null) return mapped.hexId;
    final name = _siteNameOf(mapped.lines);
    final pointed = pointedHex == null ? null : existingSites[pointedHex];
    final pointedHere = pointed != null && _coordsOf(pointed) == coords;
    if (pointedHere && _siteNameOf(pointed) == name) return pointedHex!;
    for (final hex in existingHexesByCoords[coords] ?? const <String>[]) {
      if (_siteNameOf(existingSites[hex]!) == name) return hex;
    }
    if (pointedHere) return pointedHex!;
    return mapped.hexId;
  }

  /// The first `gps` line of a Site file, quantized to the lat-e5/lon-e5
  /// precision the mapper uses so a float-to-string round trip doesn't
  /// cause misses. Null when there is none or it does not parse.
  static ({int latE5, int lonE5})? _coordsOf(List<SsLine> siteLines) {
    for (final line in siteLines) {
      if (line is GpsLine) {
        final lat = double.tryParse(line.lat);
        final lon = double.tryParse(line.lon);
        if (lat == null || lon == null) return null;
        return (latE5: (lat * 1e5).round(), lonE5: (lon * 1e5).round());
      }
    }
    return null;
  }

  /// The `name` of a Site file; a missing one reads as empty, as the
  /// mapper writes an annotation without a site name.
  static String _siteNameOf(List<SsLine> siteLines) {
    for (final line in siteLines) {
      if (line is QuotedLine && line.key == 'name') return line.value;
    }
    return '';
  }

  /// The `divesiteid` of a Dive-NNN file, or null.
  static String? _divesiteIdOf(List<SsLine> diveLines) {
    for (final line in diveLines) {
      if (line is ScalarLine && line.key == 'divesiteid') {
        return line.value.trim();
      }
    }
    return null;
  }

  /// [diveLines] with the `divesiteid` line pointing at [hex].
  static List<SsLine> _withDivesiteId(List<SsLine> diveLines, String hex) => [
        for (final line in diveLines)
          if (line is ScalarLine && line.key == 'divesiteid')
            ScalarLine(key: 'divesiteid', value: hex)
          else
            line,
      ];

  /// Fill in the `name` and `gps` of [existing] from [ours] where it has
  /// none. Everything else, a different name or position included, is
  /// preserved verbatim (#359).
  List<SsLine> _mergeSiteLines({
    required List<SsLine> existing,
    required List<SsLine> ours,
  }) {
    final ourName = _siteNameOf(ours);
    final nameMissing = ourName.isNotEmpty &&
        !existing.any(
            (l) => l is QuotedLine && l.key == 'name' && l.value.isNotEmpty);
    final result = <SsLine>[
      for (final line in existing)
        if (nameMissing && line is QuotedLine && line.key == 'name')
          QuotedLine(key: 'name', value: ourName)
        else
          line,
    ];
    if (nameMissing &&
        !existing.any((l) => l is QuotedLine && l.key == 'name')) {
      result.add(QuotedLine(key: 'name', value: ourName));
    }
    if (!existing.any((l) => l is GpsLine)) {
      result.addAll(ours.whereType<GpsLine>());
    }
    return result;
  }

  /// The fields of [existing] that [_mergeSiteLines] keeps although [ours]
  /// has another value.
  static List<String> _keptSiteFields(
      List<SsLine> existing, List<SsLine> ours) {
    final name = _siteNameOf(existing);
    final ourName = _siteNameOf(ours);
    return [
      if (name.isNotEmpty && ourName.isNotEmpty && name != ourName) 'site name',
      if (existing.any((l) => l is GpsLine) &&
          ours.any((l) => l is GpsLine) &&
          _coordsOf(existing) != _coordsOf(ours))
        'site position',
    ];
  }

  // ── Top-level merge ────────────────────────────────────────────────

  /// Merge our delta into the existing 00-Subsurface lines. Rules:
  /// - `divecomputerid`: dedup on **serial** (not deviceid); keep the
  ///   existing entry when both are present, append new ones at the end
  ///   of the existing dc-id block.
  /// - `fingerprint`: dedup on `(model, serial, deviceid, diveid)`; keep
  ///   the existing entry when both are present, append new ones at the
  ///   end of the existing fingerprint block.
  /// - Everything else (`version`, `units`, `prefs`, raw lines) is left
  ///   in place.
  List<SsLine> _mergeTopLevel({
    required List<SsLine> existing,
    required TopLevelDelta delta,
  }) {
    final existingSerials = <String>{};
    for (final line in existing) {
      if (line is DivecomputerIdLine) {
        final s = _serialOf(line);
        if (s != null) existingSerials.add(s);
      }
    }

    final existingFingerprintKeys = <String>{};
    for (final line in existing) {
      if (line is FingerprintLine) {
        existingFingerprintKeys.add(_fingerprintKey(line));
      }
    }

    // Filter our delta to skip duplicates.
    final newDcIds = <DivecomputerIdLine>[];
    final newDcSerialsSeen = <String>{};
    for (final dc in delta.newDivecomputerIds) {
      final s = _serialOf(dc);
      if (s != null && existingSerials.contains(s)) continue;
      if (s != null && !newDcSerialsSeen.add(s)) continue;
      newDcIds.add(dc);
    }
    final newFps = <FingerprintLine>[];
    final newFpKeysSeen = <String>{};
    for (final fp in delta.newFingerprints) {
      final k = _fingerprintKey(fp);
      if (existingFingerprintKeys.contains(k)) continue;
      if (!newFpKeysSeen.add(k)) continue;
      newFps.add(fp);
    }

    if (newDcIds.isEmpty && newFps.isEmpty) {
      return existing;
    }

    // Find the index after the last existing divecomputerid line; insert
    // new dc-ids there. If there are no existing dc-ids, place them
    // right after the `version` line (if any) or at the start.
    var lastDcIdIdx = -1;
    var lastFingerprintIdx = -1;
    var versionIdx = -1;
    for (var i = 0; i < existing.length; i++) {
      final l = existing[i];
      if (l is DivecomputerIdLine) lastDcIdIdx = i;
      if (l is FingerprintLine) lastFingerprintIdx = i;
      if (l is ScalarLine && l.key == 'version' && versionIdx < 0) {
        versionIdx = i;
      }
    }

    final out = List<SsLine>.from(existing);

    // Insert new fingerprints first (we'll use lastFingerprintIdx that
    // hasn't shifted yet). Pick insertion points relative to the
    // unmodified [existing] list, then apply in reverse so earlier
    // indexes stay valid.
    if (newFps.isNotEmpty) {
      final fpInsertAt = lastFingerprintIdx >= 0
          ? lastFingerprintIdx + 1
          : (lastDcIdIdx >= 0
              ? lastDcIdIdx + 1
              : (versionIdx >= 0 ? versionIdx + 1 : 0));
      out.insertAll(fpInsertAt, newFps);
    }
    if (newDcIds.isNotEmpty) {
      final dcInsertAt = lastDcIdIdx >= 0
          ? lastDcIdIdx + 1
          : (versionIdx >= 0 ? versionIdx + 1 : 0);
      out.insertAll(dcInsertAt, newDcIds);
    }
    return out;
  }

  /// Pull the `serial` field out of a `divecomputerid` line. Field
  /// values are stored as raw lexemes (with surrounding quotes, when
  /// present); we strip the quotes for the dedup key.
  String? _serialOf(DivecomputerIdLine line) {
    for (final e in line.fields) {
      if (e.key == 'serial') {
        var v = e.value;
        if (v.length >= 2 && v.startsWith('"') && v.endsWith('"')) {
          v = v.substring(1, v.length - 1);
        }
        return v;
      }
    }
    return null;
  }

  /// Stable composite key for a fingerprint line — the union of the
  /// fields Subsurface itself uses to identify a unique dive log entry.
  String _fingerprintKey(FingerprintLine line) {
    String? get(String key) {
      for (final e in line.fields) {
        if (e.key == key) return e.value;
      }
      return null;
    }

    return [
      get('model') ?? '',
      get('serial') ?? '',
      get('deviceid') ?? '',
      get('diveid') ?? '',
    ].join('|');
  }

  /// Compute folder segments from a unix-seconds timestamp using UTC
  /// components. Mirrors the mapper's private `_folderSegments` so the
  /// planner can pre-compute paths *before* calling the mapper (we need
  /// the path to register `Dive-NNN` even when reusing an existing
  /// folder).
  List<String> _utcFolderSegments(int startTimeUnixSeconds) {
    final dt = DateTime.fromMillisecondsSinceEpoch(
      startTimeUnixSeconds * 1000,
      isUtc: true,
    );
    final yyyy = dt.year.toString().padLeft(4, '0');
    final mm = dt.month.toString().padLeft(2, '0');
    final dd = dt.day.toString().padLeft(2, '0');
    final day = const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun']
        [(dt.weekday - 1) % 7];
    final hh = dt.hour.toString().padLeft(2, '0');
    final mi = dt.minute.toString().padLeft(2, '0');
    final ss = dt.second.toString().padLeft(2, '0');
    return [yyyy, mm, '$dd-$day-$hh=$mi=$ss'];
  }
}
