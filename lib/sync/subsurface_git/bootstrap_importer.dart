/// Bootstrap-import orchestrator: pulls every importable dive out of a
/// user's Subsurface Cloud repo and lands them in Anchorline as fresh dive
/// rows.
///
/// This is the read-direction counterpart to the write-direction sync
/// orchestrator. The two are deliberately distinct:
///
/// - The write sync adds dives to Subsurface from Anchorline state and fills in
///   what Subsurface lacks. It never replaces a value Subsurface has (#359).
/// - The bootstrap importer is purely *additive*. It never writes to
///   Subsurface, never edits anything in Anchorline that already exists, and
///   never soft-deletes. The worst it can do on failure is leave Anchorline
///   with a partial set of dives, which a re-run will finish.
///
/// Flow inside [import]:
///
///   1. Platform gate ([SubsurfaceRepo.isPlatformSupported]).
///   2. Credentials gate.
///   3. ensureCloned() into `<localCloneRoot>/<email>-bootstrap/`. The
///      `-bootstrap` suffix keeps this clone separate from the
///      write-direction clone so a stale write-direction clone can't
///      pollute the read.
///   4. pull() — fast-forward only. "already up to date" is fine.
///   5. Walk every dive folder, in a trip or not (`repo_layout.dart`).
///   6. For each folder: parse the Dive file + `Divecomputer` (+ a
///      `Site-<id>` file via the dive's `divesiteid` line if present),
///      call the read mapper, and `importDive` unless Anchorline has the dive
///      or one it fits (`fittingRemotes`, over every recording).
///   7. Stream progress events the whole way so the Settings UI can
///      render `imported 47 of 700`.
///
/// Cylinders are explicitly v1-out-of-scope: `ImportedSubsurfaceDive.cylindersByMixIndex`
/// is dropped on the floor. Matching `ProposedCylinder` to existing
/// `Cylinder` rows by label/role/volume is heuristic and not crucial for
/// the first run; the user wires per-mix cylinders manually in the
/// Equipment tab afterwards. Documenting here so the next pass knows
/// where to plug it back in.
///
/// Subsurface-imported dives store an empty `Uint8List(0)` rawBlob plus
/// a `parserVersion` of [kSubsurfaceImportedParserVersion] (-1), which tells
/// them from downloaded dives. The re-parse path for
/// these dives is "re-import via BLE" — the source binary is not
/// recoverable from a Subsurface log.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../../data/db/dive_dao.dart';
import '../../data/import/import_problem_reporter.dart';
import '../../data/import/same_dive_matcher.dart';
import 'package:subsurface_core/data/models/annotation.dart';
import 'package:subsurface_core/shearwater/parser/dive_converter.dart' show ConvertedDive;
import 'credentials.dart';
import 'package:subsurface_core/sync/subsurface_git/format/subsurface_format.dart';
import 'package:subsurface_core/sync/subsurface_git/format/subsurface_parser.dart';
import 'package:subsurface_core/sync/subsurface_git/remote_dive_matcher.dart'
    show LocalDiveKey, RemoteRecording, fittingRemotes;
import 'package:subsurface_core/sync/subsurface_git/remote_snapshot.dart'
    show RemoteSnapshot;
import 'repo.dart';
import 'package:subsurface_core/sync/subsurface_git/repo_layout.dart';
import 'package:subsurface_core/sync/subsurface_git/subsurface_model.dart';
import 'package:subsurface_core/sync/subsurface_git/subsurface_to_ccrlog_mapper.dart';

/// Aggregated outcome of one bootstrap import run.
class SubsurfaceBootstrapResult {
  SubsurfaceBootstrapResult({
    required this.divesImported,
    required this.divesSkipped,
    required this.divesUnmappable,
    required this.completedAt,
    this.divesRefreshed = 0,
  });

  /// Newly added to Anchorline by this run.
  final int divesImported;

  /// Skipped because Anchorline already has the dive, or has one that may be
  /// it. Includes dives previously imported by a Petrel BLE pull as well as
  /// dives imported by an earlier bootstrap run, deleted or not.
  final int divesSkipped;

  /// Subsurface dive folders the read mapper rejected or whose import
  /// failed (broken records; manual and non-Shearwater dives do import).
  /// Surfaced in the final
  /// status line so the user knows their "I had 700 dives but only 645
  /// imported" gap is intentional.
  final int divesUnmappable;

  /// Subsurface copies imported earlier whose stored data this run
  /// replaced, because their recording or the read mapper changed since.
  /// Also counted in [divesSkipped].
  final int divesRefreshed;

  final DateTime completedAt;
}

// ── Exceptions ──────────────────────────────────────────────────────

class SubsurfaceBootstrapException implements Exception {
  SubsurfaceBootstrapException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => 'SubsurfaceBootstrapException: $message';
}

class NoCredentialsBootstrapException extends SubsurfaceBootstrapException {
  NoCredentialsBootstrapException([String? message])
      : super(message ?? 'No Subsurface Cloud credentials saved');
}

class AuthFailedBootstrapException extends SubsurfaceBootstrapException {
  AuthFailedBootstrapException(super.message, {super.cause});
}

class PlatformNotSupportedBootstrapException
    extends SubsurfaceBootstrapException {
  PlatformNotSupportedBootstrapException([String? message])
      : super(message ??
            'Subsurface bootstrap-import is not available on this platform');
}

// ── Progress events ─────────────────────────────────────────────────

/// Stream-based progress events emitted by [SubsurfaceBootstrapImporter.import].
sealed class SubsurfaceBootstrapEvent {
  const SubsurfaceBootstrapEvent();
}

/// Emitted once at the start, before any network I/O.
class CloningRepo extends SubsurfaceBootstrapEvent {
  const CloningRepo();
}

/// Emitted after the clone+pull, with the count of candidate dive
/// folders found on disk. The UI uses this to size the progress bar.
class WalkingRepo extends SubsurfaceBootstrapEvent {
  const WalkingRepo({required this.totalCandidateDives});
  final int totalCandidateDives;
}

/// Emitted before each dive is processed (including ones that turn out
/// to be already-imported or unmappable, so the count keeps moving).
/// [index] is 1-based and [total] is the total candidate count.
class ImportingDive extends SubsurfaceBootstrapEvent {
  const ImportingDive({
    required this.index,
    required this.total,
    required this.diveLabel,
  });
  final int index;
  final int total;

  /// Short human label, e.g. `Dive #705 — De kiekuut`. Falls back to
  /// the folder name when the mapper can't produce a real dive number
  /// or site name.
  final String diveLabel;
}

/// Terminal success event. Followed by stream completion.
class BootstrapDone extends SubsurfaceBootstrapEvent {
  const BootstrapDone(this.result);
  final SubsurfaceBootstrapResult result;
}

/// Terminal failure event. Followed by stream completion.
class BootstrapFailed extends SubsurfaceBootstrapEvent {
  const BootstrapFailed(this.exception);
  final SubsurfaceBootstrapException exception;
}

// ── Data-access seam ────────────────────────────────────────────────

/// Read/write seam the importer uses to interact with Anchorline state.
///
/// Defining it as an interface (rather than depending on the concrete
/// PowerSync-backed DAOs) is what lets the importer test cleanly with
/// in-memory fakes — booting PowerSync per test is expensive. The
/// production wiring is [DaoBootstrapDataSource], which is a thin
/// adapter over the real DAOs.
abstract class BootstrapDataSource {
  /// Every stored dive's matching columns, soft-deleted rows included. The
  /// importer uses them to skip dives Anchorline already has: a Petrel BLE pull,
  /// an earlier bootstrap run, or any other brand's download.
  Future<List<StoredDiveKey>> storedDiveKeys();

  /// Atomically import a Subsurface-derived dive bundle. Mirrors
  /// `DiveDao.importDive`. The importer always passes
  /// `rawBlob: Uint8List(0)`,
  /// `parserVersion: kSubsurfaceImportedParserVersion` and
  /// `matchSubsurfaceCopies: false`: the bootstrap never refreshes a stored
  /// dive. [annotation] is written in the same transaction as a newly
  /// inserted dive, so the two commit or fail together.
  Future<ImportOutcome> importDive({
    required ConvertedDive converted,
    required Uint8List rawBlob,
    required int parserVersion,
    required bool matchSubsurfaceCopies,
    DiveAnnotation? annotation,
  });

  /// Re-reads the stored Subsurface copy with [converted]'s id from its
  /// recording. Mirrors `DiveDao.refreshSubsurfaceCopy`: anything that is
  /// not a stored Subsurface copy is left alone ([ImportOutcome.unchanged]).
  Future<ImportOutcome> refreshSubsurfaceCopy(ConvertedDive converted);
}

/// Production [BootstrapDataSource] that delegates to the real DAOs.
///
/// Pure plumbing — no business logic, no caching. Lives alongside
/// [SubsurfaceBootstrapImporter] so app_shell.dart doesn't need to
/// import every DAO type just to build the importer.
class DaoBootstrapDataSource implements BootstrapDataSource {
  DaoBootstrapDataSource({required DiveDao diveDao}) : _diveDao = diveDao;

  final DiveDao _diveDao;

  @override
  Future<List<StoredDiveKey>> storedDiveKeys() => _diveDao.storedDiveKeys();

  @override
  Future<ImportOutcome> importDive({
    required ConvertedDive converted,
    required Uint8List rawBlob,
    required int parserVersion,
    required bool matchSubsurfaceCopies,
    DiveAnnotation? annotation,
  }) =>
      _diveDao.importDive(
        converted: converted,
        rawBlob: rawBlob,
        parserVersion: parserVersion,
        matchSubsurfaceCopies: matchSubsurfaceCopies,
        annotation: annotation,
      );

  @override
  Future<ImportOutcome> refreshSubsurfaceCopy(ConvertedDive converted) =>
      _diveDao.refreshSubsurfaceCopy(converted);
}

// ── Importer ────────────────────────────────────────────────────────

/// Repo-factory signature used so tests can substitute a fake
/// [SubsurfaceRepo] without booting libgit2 or hitting a file:// remote.
/// Production wiring uses the default factory which constructs a real
/// [SubsurfaceRepo].
typedef BootstrapRepoFactory = SubsurfaceRepo Function({
  required Directory localDir,
  required String remoteUrl,
  required SubsurfaceCredentialsSource credentials,
});

/// The bootstrap-import orchestrator.
///
/// Construct once per Settings-screen lifetime. Each call to [import]
/// returns a fresh [Stream] of [SubsurfaceBootstrapEvent]s; subsequent
/// calls work too (the clone is reused), but in practice the Settings
/// UI only invokes one run per user gesture.
class SubsurfaceBootstrapImporter {
  SubsurfaceBootstrapImporter({
    required SubsurfaceCredentialsSource credentials,
    required Directory localCloneRoot,
    required BootstrapDataSource dataSource,
    SubsurfaceToCcrlogMapper? mapper,
    BootstrapRepoFactory? repoFactory,
    DateTime Function()? clock,
    ImportProblemReporter? reporter,
  })  : _credentials = credentials,
        _localCloneRoot = localCloneRoot,
        _data = dataSource,
        _mapper = mapper ?? SubsurfaceToCcrlogMapper(),
        _repoFactory = repoFactory ??
            ((
                    {required Directory localDir,
                    required String remoteUrl,
                    required SubsurfaceCredentialsSource credentials}) =>
                SubsurfaceRepo(
                  localDir: localDir,
                  remoteUrl: remoteUrl,
                  credentials: credentials,
                )),
        _clock = clock ?? DateTime.now,
        _report = reporter ?? reportImportProblemToSentry;

  final SubsurfaceCredentialsSource _credentials;
  final Directory _localCloneRoot;
  final BootstrapDataSource _data;
  final SubsurfaceToCcrlogMapper _mapper;
  final BootstrapRepoFactory _repoFactory;
  final DateTime Function() _clock;
  final ImportProblemReporter _report;

  /// Mirrors [SubsurfaceRepo.isPlatformSupported]. False on iOS;
  /// callers (Settings UI) check this before enabling the button.
  bool get isPlatformSupported => SubsurfaceRepo.isPlatformSupported;

  /// In tests we sometimes want to point at a local file:// bare remote
  /// rather than Subsurface Cloud. Defaults to the cloud URL for the
  /// credentials' email.
  String? remoteUrlOverride;

  /// Run a full bootstrap import. Returns a one-shot stream of events
  /// terminated by either [BootstrapDone] or [BootstrapFailed]. The
  /// stream completes after the terminal event.
  Stream<SubsurfaceBootstrapEvent> import() {
    final controller = StreamController<SubsurfaceBootstrapEvent>();
    // Run the import asynchronously so the stream is returned to the
    // caller before any work happens — the UI subscribes synchronously
    // and would otherwise miss early events.
    scheduleMicrotask(() async {
      try {
        await _run(controller);
      } catch (e, st) {
        // _run() catches every expected exception and emits
        // BootstrapFailed; this catch is a last-resort safety net for
        // anything that slipped through (e.g. a bug in the mapper).
        controller.add(BootstrapFailed(SubsurfaceBootstrapException(
          'Unexpected error: $e',
          cause: e,
        )));
        // Surface the stack to debug logs without crashing the app.
        assert(() {
          // ignore: avoid_print
          print('Bootstrap import unexpected error: $e\n$st');
          return true;
        }());
      } finally {
        await controller.close();
      }
    });
    return controller.stream;
  }

  Future<void> _run(StreamController<SubsurfaceBootstrapEvent> out) async {
    // 1. Platform gate.
    if (!isPlatformSupported) {
      out.add(BootstrapFailed(PlatformNotSupportedBootstrapException()));
      return;
    }

    // 2. Credentials gate.
    final creds = await _credentials.read();
    if (creds == null) {
      out.add(BootstrapFailed(NoCredentialsBootstrapException()));
      return;
    }

    // 3. Build / open the local clone. Note the `-bootstrap` suffix —
    // the write-direction clone lives at
    // `<root>/<email>/`; we use a separate dir so its state can never
    // bleed into ours.
    final repoDir = Directory(
      p.join(_localCloneRoot.path, '${creds.email}-bootstrap'),
    );
    if (!repoDir.existsSync()) {
      repoDir.createSync(recursive: true);
    }
    SubsurfaceRepo makeRepo() => _repoFactory(
          localDir: repoDir,
          remoteUrl:
              remoteUrlOverride ?? SubsurfaceRepo.urlForEmail(creds.email),
          credentials: _credentials,
        );
    final repo = makeRepo();

    out.add(const CloningRepo());
    try {
      await repo.ensureCloned();
    } on PlatformNotSupportedException catch (e) {
      out.add(BootstrapFailed(PlatformNotSupportedBootstrapException(e.message)));
      return;
    } on GitAuthException catch (e) {
      out.add(BootstrapFailed(AuthFailedBootstrapException(e.message, cause: e)));
      return;
    } on GitException catch (e) {
      out.add(BootstrapFailed(SubsurfaceBootstrapException(
        'clone failed: ${e.message}',
        cause: e,
      )));
      return;
    }

    // 4. Pull (fast-forward only). The bootstrap clone never commits, so it
    // can only diverge when the remote history was rewritten (e.g. a force
    // push that repaired the cloud branch), and a clone without a
    // remote-tracking branch is an interrupted one. Reading either as it
    // stands would silently import the old tree, so drop the clone and take
    // a fresh one. Nothing here pushes: the bootstrap is read-only.
    try {
      await repo.pull();
    } on GitAuthException catch (e) {
      out.add(BootstrapFailed(AuthFailedBootstrapException(e.message, cause: e)));
      return;
    } on GitException catch (e) {
      if (e is! PullConflictException && e is! MissingRemoteBranchException) {
        out.add(BootstrapFailed(SubsurfaceBootstrapException(
          'pull failed: ${e.message}',
          cause: e,
        )));
        return;
      }
      out.add(const CloningRepo());
      try {
        repoDir.deleteSync(recursive: true);
        repoDir.createSync(recursive: true);
        await makeRepo().ensureCloned();
      } on GitAuthException catch (e) {
        out.add(
            BootstrapFailed(AuthFailedBootstrapException(e.message, cause: e)));
        return;
      } on GitException catch (e) {
        out.add(BootstrapFailed(SubsurfaceBootstrapException(
          're-clone failed: ${e.message}',
          cause: e,
        )));
        return;
      } on FileSystemException catch (e) {
        out.add(BootstrapFailed(SubsurfaceBootstrapException(
          're-clone failed: cannot replace the stale clone: ${e.message}',
          cause: e,
        )));
        return;
      }
    }

    // 5. Walk the clone tree. We don't reuse RemoteSnapshot here —
    // its output shape is tailored to the WRITE planner and would
    // throw away too much of what the read mapper needs (the dive
    // file lines, the site lines).
    final candidates = _enumerateDiveFolders(repoDir);
    out.add(WalkingRepo(totalCandidateDives: candidates.length));

    // 6. Stored-dive keys — read once; any dive imported during the
    // walk is added to this list so a duplicate folder (Subsurface
    // multi-DC dives, hand-edited entries) is dedup'd against the
    // just-imported one too.
    final stored = await _data.storedDiveKeys();

    // Every recording of the folders passed so far: a folder that is a dive
    // Anchorline has (imported now, stored by id, or fitting a stored dive or
    // another such folder at the same second) is that dive for its other
    // recordings too. Any other hidden folder may be another dive, so it
    // counts in its own second alone. Otherwise it would hide the next, and
    // so on along a chain.
    //
    // The next run skips the same folders: what is imported now is stored by
    // id then and leaves the same recordings here.
    final passed = <LocalDiveKey>[];
    final passedNear = <LocalDiveKey>[];

    // Cache parsed sites lazily — the same site is referenced by many
    // dives (every "De Berendonck" dive points to the same Site-<id>),
    // so re-reading the file per dive is wasteful.
    final siteCache = <String, List<SsLine>?>{};

    var imported = 0;
    var skipped = 0;
    var unmappable = 0;
    var refreshed = 0;

    for (var i = 0; i < candidates.length; i++) {
      final folder = candidates[i];
      // Best-effort label for the progress UI. Updated after parsing
      // when we have a real Dive-NNN.
      var label = folder.folderName;

      final parsed = _parseDiveFolder(folder);
      if (parsed == null) {
        // Folder didn't yield enough to even attempt mapping (no
        // Divecomputer file, an unreadable one, etc). Bucket as
        // unmappable.
        out.add(ImportingDive(index: i + 1, total: candidates.length, diveLabel: label));
        unmappable++;
        continue;
      }

      label = 'Dive #${parsed.diveNumber}';

      // Resolve site lines via divesiteid if present.
      List<SsLine>? siteLines;
      final siteId = _findDivesiteId(parsed.diveLines);
      if (siteId != null) {
        siteLines = siteCache.putIfAbsent(
          siteId,
          () => _readSiteFile(repoDir, siteId),
        );
      }

      out.add(ImportingDive(
        index: i + 1,
        total: candidates.length,
        diveLabel: label,
      ));

      final imported0 = _mapper.mapDive(
        diveLines: parsed.diveLines,
        divecomputerLines: parsed.divecomputerLines,
        siteLines: siteLines,
        startTime: parsed.startTime,
        subsurfaceDiveNumber: parsed.diveNumber,
      );
      if (imported0 == null) {
        unmappable++;
        continue;
      }

      final converted = imported0.converted;
      final startSeconds =
          converted.dive.startTime.millisecondsSinceEpoch ~/ 1000;
      final vendor = converted.dive.dcVendor;
      // The mapper and the reader can take different lines of a recording
      // that has two Serial or model lines, so what is stored is compared
      // too.
      final recordings = [
        ...parsed.recordings,
        RemoteRecording(vendor: vendor, serial: converted.dive.dcSerial),
      ];
      void remember({bool near = false}) =>
          (near ? passedNear : passed).addAll([
            for (final (n, r) in recordings.indexed)
              LocalDiveKey(
                id: '${folder.folderName}#$n',
                vendor: r.vendor,
                serial: r.serial,
                startTime: startSeconds,
              ),
          ]);

      // Skip a dive Anchorline already has, or may have: the same id, or a
      // stored dive or a folder passed earlier in this run that fits this
      // folder. Only those around it are compared, to keep a large logbook
      // fast.
      final around = [
        for (final k in stored)
          if ((k.startTime - startSeconds).abs() <= kSameDiveWindowSeconds)
            LocalDiveKey(
              id: k.id,
              vendor: effectiveVendor(k.dcVendor, k.parserVersion),
              serial: k.dcSerial,
              startTime: k.startTime,
            ),
        for (final k in passed)
          if (startSeconds - k.startTime <= kSameDiveWindowSeconds) k,
      ];
      bool fits(List<LocalDiveKey> locals) => fittingRemotes(
            locals: locals,
            remotes: [(startTime: startSeconds, recordings: recordings)],
          ).isNotEmpty;
      final certain = stored.any((k) => k.id == converted.dive.id) ||
          fits([
            for (final k in around)
              if (k.startTime == startSeconds) k,
          ]);
      // A dive this importer stored earlier, under the id it maps to now:
      // bring it up to date with the recording (the DAO touches only
      // Subsurface copies, and only when something changed).
      if (stored.any((k) =>
          k.id == converted.dive.id &&
          k.parserVersion == kSubsurfaceImportedParserVersion)) {
        try {
          final outcome = await _data.refreshSubsurfaceCopy(converted);
          if (outcome == ImportOutcome.refreshed) refreshed++;
        } catch (e, st) {
          _report(e, st, 'bootstrap');
        }
      }
      if (certain ||
          fits([
            ...around,
            for (final k in passedNear)
              if (k.startTime == startSeconds) k,
          ])) {
        remember(near: !certain);
        skipped++;
        continue;
      }

      try {
        final outcome = await _data.importDive(
          converted: converted,
          rawBlob: Uint8List(0),
          parserVersion: kSubsurfaceImportedParserVersion,
          matchSubsurfaceCopies: false,
          // Only a newly inserted dive gets Subsurface's annotation; the DAO
          // writes it in the dive's own transaction, so a crash can't leave
          // a stored dive without it.
          annotation: imported0.annotation,
        );
        switch (outcome) {
          case ImportOutcome.inserted:
          case ImportOutcome.insertedFlagged:
            // The dive and its annotation are stored: remember it, so a
            // near-duplicate folder doesn't get in later.
            stored.add(StoredDiveKey(
              id: converted.dive.id,
              dcVendor: vendor,
              dcSerial: converted.dive.dcSerial,
              dcDiveNumber: converted.dive.dcDiveNumber,
              startTime: startSeconds,
              parserVersion: kSubsurfaceImportedParserVersion,
              dcFamily: converted.dive.dcFamily,
            ));
            remember();
            imported++;
          case ImportOutcome.unchanged:
          case ImportOutcome.refreshed:
            // The DAO found the dive stored under a key our list didn't
            // include (race / refresh delay). Leave it, and its annotation,
            // untouched.
            remember();
            skipped++;
          case ImportOutcome.rejected:
            unmappable++;
            _report(const UnusableParse(), null,
                'bootstrap');
        }
      } catch (e, st) {
        // Per-dive failures don't abort the whole run; bucket as
        // unmappable so the user sees a non-zero count and we keep
        // going. A run with hundreds of dives would otherwise fail
        // cold on the first malformed fixture.
        unmappable++;
        _report(e, st, 'bootstrap');
      }
    }

    out.add(BootstrapDone(SubsurfaceBootstrapResult(
      divesImported: imported,
      divesSkipped: skipped,
      divesUnmappable: unmappable,
      divesRefreshed: refreshed,
      completedAt: _clock(),
    )));
  }

  // ── Filesystem walking ─────────────────────────────────────────────

  /// One discovered dive folder, ready for parsing.
  static List<_DiveFolder> _enumerateDiveFolders(Directory repoRoot) {
    final out = <_DiveFolder>[];
    if (!repoRoot.existsSync()) return out;

    for (final yEntity in repoRoot.listSync(followLinks: false)) {
      if (yEntity is! Directory) continue;
      final yName = p.basename(yEntity.path);
      if (!_isFourDigit(yName)) continue;
      for (final mEntity in yEntity.listSync(followLinks: false)) {
        if (mEntity is! Directory) continue;
        final mName = p.basename(mEntity.path);
        if (!_isTwoDigit(mName)) continue;
        for (final dEntity in mEntity.listSync(followLinks: false)) {
          if (dEntity is! Directory) continue;
          final dName = p.basename(dEntity.path);
          final name = parseDiveFolder([yName, mName, dName]);
          if (name != null) {
            out.add(_DiveFolder(folder: dEntity, name: name));
            continue;
          }
          if (!isTripFolderName(dName)) continue;
          final List<FileSystemEntity> inTrip;
          try {
            inTrip = dEntity.listSync(followLinks: false);
          } on FileSystemException {
            // One unreadable trip must not stop the rest of the logbook.
            continue;
          }
          for (final tEntity in inTrip) {
            if (tEntity is! Directory) continue;
            final name = parseDiveFolder(
                [yName, mName, dName, p.basename(tEntity.path)]);
            if (name != null) {
              out.add(_DiveFolder(folder: tEntity, name: name));
            }
          }
        }
      }
    }
    // Stable order — chronological matches the user's intuition for a
    // progress bar ("oldest dive first → newest"). By name within a second,
    // since the order the disk lists them in differs per device.
    out.sort((a, b) {
      final c = a.name.startTime.compareTo(b.name.startTime);
      return c != 0 ? c : a.folderName.compareTo(b.folderName);
    });
    return out;
  }

  /// Read + parse one dive folder. Returns null when the folder doesn't
  /// contain a Dive file or any recording with a known name — those are the
  /// minimum a Subsurface dive folder needs to be importable — or when the
  /// Dive file or the recording to import can't be read. Another recording
  /// never takes its place: the dive would get another computer's identity.
  static _ParsedDiveFolder? _parseDiveFolder(_DiveFolder f) {
    File? diveFile;
    int? diveNumber;
    List<SsLine>? dcLines;
    final recordings = <RemoteRecording>[];
    try {
      // By name, so the result doesn't depend on the order of the listing.
      final entities = f.folder.listSync(followLinks: false)
        ..sort((a, b) => a.path.compareTo(b.path));
      // The one recording that is mapped. Multiple-DC dives are rare and the
      // read mapper currently picks one DC's view of the dive, same as
      // Subsurface itself when there's no UI choice.
      final firstDivecomputer = firstDivecomputerFile(
          entities.whereType<File>().map((f) => p.basename(f.path)));
      for (final entity in entities) {
        if (entity is! File) continue;
        final name = p.basename(entity.path);
        final n = diveFileNumber(name);
        if (n != null) {
          if (diveNumber == null || n > diveNumber) {
            diveNumber = n;
            diveFile = entity;
          }
          continue;
        }
        if (divecomputerIndex(name) == null) continue;
        final read = _readRecording(entity);
        if (read == null) continue;
        if (name == firstDivecomputer) dcLines = read.lines;
        recordings.add(read.recording);
      }
    } on FileSystemException {
      return null;
    }

    if (diveFile == null || diveNumber == null || dcLines == null) {
      return null;
    }

    try {
      final diveParsed = parseSubsurfaceFile(
        diveFile.readAsStringSync(),
        kind: SubsurfaceFileKind.dive,
      );
      return _ParsedDiveFolder(
        diveNumber: diveNumber,
        startTime: f.startTime,
        diveLines: diveParsed.lines,
        divecomputerLines: dcLines,
        recordings: recordings,
      );
    } catch (_) {
      return null;
    }
  }

  static ({List<SsLine> lines, RemoteRecording recording})? _readRecording(
      File file) {
    try {
      return RemoteSnapshot.readRecording(file.readAsStringSync());
    } on FileSystemException {
      return null;
    }
  }

  /// Pull `divesiteid <hex>` from a Dive-NNN file's parsed lines.
  /// Subsurface emits this as a [ScalarLine].
  static String? _findDivesiteId(List<SsLine> diveLines) {
    for (final l in diveLines) {
      if (l is ScalarLine && l.key == 'divesiteid') {
        final v = l.value.trim();
        if (v.isEmpty) return null;
        return v;
      }
    }
    return null;
  }

  /// Read + parse `01-Divesites/Site-<id>` for the given hex id.
  /// Returns null when the file is missing or fails to parse — the
  /// mapper tolerates a null `siteLines` (annotation just lacks site
  /// coords).
  static List<SsLine>? _readSiteFile(Directory repoRoot, String hexId) {
    final f = File(p.join(repoRoot.path, '01-Divesites', 'Site-$hexId'));
    if (!f.existsSync()) return null;
    try {
      final text = f.readAsStringSync();
      return parseSubsurfaceFile(text, kind: SubsurfaceFileKind.site).lines;
    } catch (_) {
      return null;
    }
  }

  static bool _isFourDigit(String s) =>
      s.length == 4 && s.codeUnits.every((c) => c >= 0x30 && c <= 0x39);

  static bool _isTwoDigit(String s) =>
      s.length == 2 && s.codeUnits.every((c) => c >= 0x30 && c <= 0x39);
}

class _DiveFolder {
  _DiveFolder({required this.folder, required this.name});

  final Directory folder;
  final DiveFolderName name;

  /// Human-readable label, e.g. `2026/04/04-Sat-13=30=15`.
  String get folderName => name.segments.join('/');

  /// UTC start moment derived from the folder name.
  DateTime get startTime =>
      DateTime.fromMillisecondsSinceEpoch(name.startTime * 1000, isUtc: true);
}

class _ParsedDiveFolder {
  _ParsedDiveFolder({
    required this.diveNumber,
    required this.startTime,
    required this.diveLines,
    required this.divecomputerLines,
    required this.recordings,
  });

  final int diveNumber;
  final DateTime startTime;
  final List<SsLine> diveLines;
  final List<SsLine> divecomputerLines;

  /// Every recording in the folder that can be read.
  final List<RemoteRecording> recordings;
}
