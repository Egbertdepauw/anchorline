// End-to-end-ish tests for the read-direction bootstrap importer. We
// substitute the git layer with a `_FakeRepo` so these tests don't need
// libgit2 or a network — the importer only calls `ensureCloned()` and
// `pull()` and otherwise walks the filesystem, so faking the repo is
// enough to exercise everything else.
//
// In production the importer is wired against a real [SubsurfaceRepo]
// pointed at Subsurface Cloud. The bypassed git seam is covered
// separately by `repo_test.dart`.

import 'dart:io';
import 'dart:typed_data';

import 'package:subsurface_core/data/models/annotation.dart';
import 'package:subsurface_core/data/models/dive.dart' show generateDiveId;
import 'package:subsurface_core/shearwater/parser/dive_converter.dart'
    show ConvertedDive;
import 'package:ccrlogger/data/db/dive_dao.dart' show ImportOutcome;
import 'package:ccrlogger/data/import/import_problem_reporter.dart';
import 'package:ccrlogger/data/import/same_dive_matcher.dart'
    show StoredDiveKey;
import 'package:ccrlogger/sync/subsurface_git/bootstrap_importer.dart';
import 'package:ccrlogger/sync/subsurface_git/credentials.dart';
import 'package:ccrlogger/sync/subsurface_git/repo.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

// ── Test doubles ─────────────────────────────────────────────────────

class _FakeCredentials implements SubsurfaceCredentialsSource {
  _FakeCredentials();
  static const _value = (email: 'tester@example.com', password: 'pw');

  @override
  Future<({String email, String password})?> read() async => _value;

  @override
  Future<void> save(String email, String password) async =>
      throw UnimplementedError();

  @override
  Future<void> clear() async => throw UnimplementedError();
}

class _NullCredentials implements SubsurfaceCredentialsSource {
  @override
  Future<({String email, String password})?> read() async => null;
  @override
  Future<void> save(String email, String password) async =>
      throw UnimplementedError();
  @override
  Future<void> clear() async => throw UnimplementedError();
}

/// In-memory data source. Records every importDive (annotation included)
/// so tests can assert on counts without needing the real DAOs.
class _FakeBootstrapDataSource implements BootstrapDataSource {
  /// Rows stored under the legacy reading: any brand, a Subsurface copy.
  final Set<({int dcSerial, int startTime})> existing = {};

  /// Rows with every column the test cares about.
  final List<StoredDiveKey> stored = [];
  final List<ConvertedDive> imported = [];
  final List<bool> matchFlags = [];
  final Map<String, DiveAnnotation> annotations = {};
  int importCalls = 0;
  int _n = 0;

  @override
  Future<List<StoredDiveKey>> storedDiveKeys() async => [
        for (final k in existing)
          StoredDiveKey(
            id: 'legacy${_n++}',
            dcVendor: null,
            dcSerial: k.dcSerial,
            dcDiveNumber: 0,
            startTime: k.startTime,
            parserVersion: -1,
            dcFamily: null,
          ),
        ...stored,
      ];

  @override
  Future<ImportOutcome> importDive({
    required ConvertedDive converted,
    required Uint8List rawBlob,
    required int parserVersion,
    required bool matchSubsurfaceCopies,
    DiveAnnotation? annotation,
  }) async {
    importCalls++;
    matchFlags.add(matchSubsurfaceCopies);
    final key = (
      dcSerial: converted.dive.dcSerial,
      startTime: converted.dive.startTime.millisecondsSinceEpoch ~/ 1000,
    );
    if (existing.contains(key)) return ImportOutcome.unchanged;
    imported.add(converted);
    if (annotation != null) annotations[annotation.diveId] = annotation;
    existing.add(key);
    return ImportOutcome.inserted;
  }

}

/// Like the production DAO, `importDive` refuses a dive whose id is already
/// stored, whatever its (dcSerial, startTime) key says.
class _IdCheckingDataSource extends _FakeBootstrapDataSource {
  final Set<String> existingIds = {};

  @override
  Future<ImportOutcome> importDive({
    required ConvertedDive converted,
    required Uint8List rawBlob,
    required int parserVersion,
    required bool matchSubsurfaceCopies,
    DiveAnnotation? annotation,
  }) async {
    importCalls++;
    if (existingIds.contains(converted.dive.id)) return ImportOutcome.unchanged;
    existingIds.add(converted.dive.id);
    imported.add(converted);
    if (annotation != null) annotations[annotation.diveId] = annotation;
    return ImportOutcome.inserted;
  }
}

/// importDive always reports an already-stored id.
class _AlwaysExistingDataSource extends _FakeBootstrapDataSource {
  @override
  Future<ImportOutcome> importDive({
    required ConvertedDive converted,
    required Uint8List rawBlob,
    required int parserVersion,
    required bool matchSubsurfaceCopies,
    DiveAnnotation? annotation,
  }) async {
    importCalls++;
    return ImportOutcome.unchanged;
  }
}

/// importDive reports [outcome] for every dive.
class _OutcomeDataSource extends _FakeBootstrapDataSource {
  _OutcomeDataSource(this.outcome);
  final ImportOutcome outcome;

  @override
  Future<ImportOutcome> importDive({
    required ConvertedDive converted,
    required Uint8List rawBlob,
    required int parserVersion,
    required bool matchSubsurfaceCopies,
    DiveAnnotation? annotation,
  }) async {
    importCalls++;
    matchFlags.add(matchSubsurfaceCopies);
    // Like the DAO, only a newly inserted dive takes the annotation.
    if (annotation != null &&
        (outcome == ImportOutcome.inserted ||
            outcome == ImportOutcome.insertedFlagged)) {
      annotations[annotation.diveId] = annotation;
    }
    return outcome;
  }
}

/// importDive throws.
class _ThrowingDataSource extends _FakeBootstrapDataSource {
  @override
  Future<ImportOutcome> importDive({
    required ConvertedDive converted,
    required Uint8List rawBlob,
    required int parserVersion,
    required bool matchSubsurfaceCopies,
    DiveAnnotation? annotation,
  }) async =>
      throw StateError('boom');
}

/// Test-only [SubsurfaceRepo] override. Both action methods are
/// no-ops — the importer's per-dive loop reads files from `localDir`
/// directly, so we just need a real directory at the right path with
/// fixture content already in it.
class _FakeRepo extends SubsurfaceRepo {
  _FakeRepo({
    required super.localDir,
    required super.remoteUrl,
    required super.credentials,
    this.cloneThrows,
    this.pullThrows,
  });

  Object? cloneThrows;
  Object? pullThrows;

  /// Runs on a clone, to put a tree on disk the way a real clone would.
  void Function()? onClone;

  int cloneCalls = 0;
  int pullCalls = 0;

  @override
  Future<void> ensureCloned() async {
    cloneCalls++;
    final t = cloneThrows;
    if (t != null) throw t;
    onClone?.call();
  }

  @override
  Future<void> pull() async {
    pullCalls++;
    final t = pullThrows;
    if (t != null) throw t;
  }
}

// ── Fixture-folder helpers ───────────────────────────────────────────

// The fixtures moved into the package with the format tests; this importer
// and its test are deleted in rollout step 5.
const _fixturesRoot = 'packages/subsurface_core/test/fixtures/subsurface';

ProcessResult _git(String cwd, List<String> args) {
  final r = Process.runSync('git', args, workingDirectory: cwd);
  if (r.exitCode != 0) {
    throw StateError('git ${args.join(' ')} in $cwd failed: ${r.stderr}');
  }
  return r;
}

/// Pushes a history with one commit holding the fixture dive [relPath] to
/// [bare]'s [branch]. [force] replaces what is there (a rewritten history).
void _seedRemote(Directory bare, String branch, String relPath,
    {required bool force}) {
  final seed = _tempDir('seed');
  _git(seed.path, ['init', '--initial-branch=$branch']);
  _git(seed.path, ['config', 'user.email', 'seed@example.com']);
  _git(seed.path, ['config', 'user.name', 'seed']);
  _copyFixtureDive(seed, relPath);
  _git(seed.path, ['add', '-A']);
  _git(seed.path, ['commit', '-m', 'seed $relPath']);
  _git(seed.path, ['remote', 'add', 'origin', 'file://${bare.path}']);
  _git(seed.path, ['push', if (force) '--force', 'origin', branch]);
}

Directory _tempDir(String prefix) {
  final dir = Directory.systemTemp.createTempSync('ccrlog_$prefix');
  addTearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
  return dir;
}

/// Copy a fixture dive folder (e.g. `2026/04/04-Sat-13=30=15`) into
/// [repoRoot] under the same relative path. We deep-copy because the
/// importer reads from [repoRoot] directly.
void _copyFixtureDive(Directory repoRoot, String relPath) {
  final src = Directory('$_fixturesRoot/dives/$relPath');
  if (!src.existsSync()) {
    throw StateError('Fixture not found: $relPath');
  }
  final dst = Directory(p.join(repoRoot.path, relPath));
  dst.createSync(recursive: true);
  for (final f in src.listSync()) {
    if (f is File) {
      f.copySync(p.join(dst.path, p.basename(f.path)));
    }
  }
}

/// Copy the 2026/04/04 Petrel fixture and turn it into a Divesoft Liberty
/// dive with the decimal Serial "1234567".
void _copyDivesoftDive(Directory repoRoot) {
  _copyFixtureDive(repoRoot, '2026/04/04-Sat-13=30=15');
  final dcFile = File(
      p.join(repoRoot.path, '2026/04/04-Sat-13=30=15', 'Divecomputer'));
  dcFile.writeAsStringSync(dcFile
      .readAsStringSync()
      .replaceAll('model "Shearwater Petrel 3"', 'model "Divesoft Liberty"')
      .replaceAll('"Serial" "b89641e4"', '"Serial" "1234567"'));
}

/// Copy a fixture site file into `<repo>/01-Divesites/`. By default
/// the destination filename matches the source. Tests pass [destHexId]
/// when the bundled fixture's hex doesn't line up with the dive's
/// `divesiteid` line — we don't have a site fixture for every
/// `divesiteid` referenced in the dive fixtures, so we re-key the
/// content under whatever the dive points at.
void _copyFixtureSite(
  Directory repoRoot,
  String sourceHexId, {
  String? destHexId,
}) {
  final src = File('$_fixturesRoot/sites/Site-$sourceHexId');
  final dstDir = Directory(p.join(repoRoot.path, '01-Divesites'))
    ..createSync(recursive: true);
  final dst = File(p.join(dstDir.path, 'Site-${destHexId ?? sourceHexId}'));
  src.copySync(dst.path);
}

/// Resolve the credential email's `<email>-bootstrap` clone subdir under
/// the importer's clone root. The importer creates this on first run.
Directory _bootstrapClone(Directory cloneRoot, String email) {
  final d = Directory(p.join(cloneRoot.path, '$email-bootstrap'));
  d.createSync(recursive: true);
  return d;
}

/// Build an importer wired to use [_FakeRepo]. The fake repo's
/// `localDir` is `<cloneRoot>/<email>-bootstrap/` — the importer
/// constructs that path itself, so we mirror it here.
SubsurfaceBootstrapImporter _makeImporter({
  required SubsurfaceCredentialsSource credentials,
  required Directory cloneRoot,
  required _FakeBootstrapDataSource dataSource,
  Object? cloneThrows,
  Object? pullThrows,
  ImportProblemReporter? reporter,
}) {
  return SubsurfaceBootstrapImporter(
    credentials: credentials,
    localCloneRoot: cloneRoot,
    dataSource: dataSource,
    reporter: reporter,
    repoFactory: ({
      required Directory localDir,
      required String remoteUrl,
      required SubsurfaceCredentialsSource credentials,
    }) =>
        _FakeRepo(
      localDir: localDir,
      remoteUrl: remoteUrl,
      credentials: credentials,
      cloneThrows: cloneThrows,
      pullThrows: pullThrows,
    ),
  );
}

void main() {
  // The repo factory bypass means we don't need a git library, so this
  // suite runs on every platform our tests cover.

  group('SubsurfaceBootstrapImporter.import', () {
    test('emits BootstrapFailed(NoCredentialsBootstrapException) when '
        'credentials are missing', () async {
      final cloneRoot = _tempDir('clones');
      final ds = _FakeBootstrapDataSource();
      final imp = _makeImporter(
        credentials: _NullCredentials(),
        cloneRoot: cloneRoot,
        dataSource: ds,
      );

      final events = await imp.import().toList();
      expect(
        events.last,
        isA<BootstrapFailed>().having(
          (e) => e.exception,
          'exception',
          isA<NoCredentialsBootstrapException>(),
        ),
      );
    });

    test('emits BootstrapFailed(AuthFailedBootstrapException) on auth '
        'failure during clone', () async {
      final cloneRoot = _tempDir('clones');
      final ds = _FakeBootstrapDataSource();
      final imp = _makeImporter(
        credentials: _FakeCredentials(),
        cloneRoot: cloneRoot,
        dataSource: ds,
        cloneThrows: GitAuthException('401 unauthorized'),
      );

      final events = await imp.import().toList();
      expect(
        events.last,
        isA<BootstrapFailed>().having(
          (e) => e.exception,
          'exception',
          isA<AuthFailedBootstrapException>(),
        ),
      );
    });

    test('imports every importable dive on a fresh CCRLog', () async {
      final cloneRoot = _tempDir('clones');
      final ds = _FakeBootstrapDataSource();

      // Pre-populate the fake clone dir with 3 importable fixture
      // dives. The fake repo's clone/pull are no-ops, so we must
      // place the files where the importer will look.
      final repoDir = _bootstrapClone(cloneRoot, 'tester@example.com');
      _copyFixtureDive(repoDir, '2026/04/04-Sat-13=30=15');
      _copyFixtureDive(repoDir, '2026/04/27-Mon-11=33=43');
      _copyFixtureDive(repoDir, '2025/05/04-Sun-09=48=36');

      final imp = _makeImporter(
        credentials: _FakeCredentials(),
        cloneRoot: cloneRoot,
        dataSource: ds,
      );

      final events = await imp.import().toList();
      final done = events.last as BootstrapDone;
      expect(done.result.divesImported, 3);
      expect(done.result.divesSkipped, 0);
      expect(done.result.divesUnmappable, 0);

      // Importer also emitted a WalkingRepo event with the count.
      final walking = events.whereType<WalkingRepo>().single;
      expect(walking.totalCandidateDives, 3);

      // And one ImportingDive per candidate.
      expect(events.whereType<ImportingDive>().length, 3);

      // Data source recorded each import.
      expect(ds.imported, hasLength(3));

      // Sanity-check one of the imported dives — the 2026/04/04 fixture
      // is a Petrel 3 CCR with serial 0xb89641e4.
      final petrelDive = ds.imported.firstWhere(
        (d) => d.dive.dcSerial == 0xb89641e4 &&
            d.dive.startTime ==
                DateTime.utc(2026, 04, 04, 13, 30, 15),
      );
      expect(petrelDive.dive.dcDiveNumber, 705);
    });

    test('skips dives CCRLog already has by (dcSerial, startTime)',
        () async {
      final cloneRoot = _tempDir('clones');
      final ds = _FakeBootstrapDataSource()
        // Pre-seed the existing-keys set with the 2026/04/04 dive's
        // identity. This simulates a prior BLE import of the same dive.
        ..existing.add((
          dcSerial: 0xb89641e4,
          startTime: DateTime.utc(2026, 04, 04, 13, 30, 15)
                  .millisecondsSinceEpoch ~/
              1000,
        ));

      final repoDir = _bootstrapClone(cloneRoot, 'tester@example.com');
      _copyFixtureDive(repoDir, '2026/04/04-Sat-13=30=15');
      _copyFixtureDive(repoDir, '2026/04/27-Mon-11=33=43');
      _copyFixtureDive(repoDir, '2025/05/04-Sun-09=48=36');

      final imp = _makeImporter(
        credentials: _FakeCredentials(),
        cloneRoot: cloneRoot,
        dataSource: ds,
      );

      final events = await imp.import().toList();
      final done = events.last as BootstrapDone;
      expect(done.result.divesImported, 2);
      expect(done.result.divesSkipped, 1);
      expect(done.result.divesUnmappable, 0);

      // The 2026/04/04 dive was NOT inserted again.
      final added2026Apr04 = ds.imported.where(
        (d) => d.dive.startTime ==
            DateTime.utc(2026, 04, 04, 13, 30, 15),
      );
      expect(added2026Apr04, isEmpty);
    });

    test('a re-run over a copy stored with the old hex serial imports '
        'nothing new', () async {
      final cloneRoot = _tempDir('clones');
      final repoDir = _bootstrapClone(cloneRoot, 'tester@example.com');
      _copyDivesoftDive(repoDir);
      final start = DateTime.utc(2026, 4, 4, 13, 30, 15);
      // Only the id is seeded, so the key path cannot catch it and
      // importDive has to answer false.
      final ds = _IdCheckingDataSource()
        ..existingIds.add(generateDiveId(
            0x1234567, 705, start.millisecondsSinceEpoch ~/ 1000));

      final imp = _makeImporter(
        credentials: _FakeCredentials(),
        cloneRoot: cloneRoot,
        dataSource: ds,
      );

      final events = await imp.import().toList();
      final done = events.last as BootstrapDone;
      expect(done.result.divesImported, 0);
      expect(done.result.divesSkipped, 1);
      expect(done.result.divesUnmappable, 0);
      expect(ds.imported, isEmpty);
      expect(ds.annotations, isEmpty);
    });

    test('a copy stored with the old hex serial is skipped by key, not '
        'reaching importDive', () async {
      final cloneRoot = _tempDir('clones');
      final repoDir = _bootstrapClone(cloneRoot, 'tester@example.com');
      _copyDivesoftDive(repoDir);
      final start = DateTime.utc(2026, 4, 4, 13, 30, 15);
      final ds = _FakeBootstrapDataSource()
        ..existing.add((
          dcSerial: 0x1234567,
          startTime: start.millisecondsSinceEpoch ~/ 1000,
        ));
      final imp = _makeImporter(
        credentials: _FakeCredentials(),
        cloneRoot: cloneRoot,
        dataSource: ds,
      );
      final done = (await imp.import().toList()).last as BootstrapDone;
      expect(done.result.divesSkipped, 1);
      expect(done.result.divesImported, 0);
      expect(ds.importCalls, 0);
      expect(ds.annotations, isEmpty);
    });

    test('a Subsurface dive 40 s from a stored Petrel download is skipped',
        () async {
      final cloneRoot = _tempDir('clones');
      final repoDir = _bootstrapClone(cloneRoot, 'tester@example.com');
      _copyFixtureDive(repoDir, '2026/04/04-Sat-13=30=15');
      final start = DateTime.utc(2026, 4, 4, 13, 30, 15);
      final ds = _FakeBootstrapDataSource()
        ..stored.add(StoredDiveKey(
          id: 'download1',
          dcVendor: 'Shearwater',
          dcSerial: 0xb89641e4,
          dcDiveNumber: 705,
          startTime: start.millisecondsSinceEpoch ~/ 1000 + 40,
          parserVersion: 1,
          dcFamily: null,
        ));
      final imp = _makeImporter(
        credentials: _FakeCredentials(),
        cloneRoot: cloneRoot,
        dataSource: ds,
      );
      final done = (await imp.import().toList()).last as BootstrapDone;
      expect(done.result.divesSkipped, 1);
      expect(done.result.divesImported, 0);
      expect(ds.importCalls, 0);
    });

    test('a non-Shearwater dive stored with the decimal serial is skipped',
        () async {
      final cloneRoot = _tempDir('clones');
      final repoDir = _bootstrapClone(cloneRoot, 'tester@example.com');
      _copyDivesoftDive(repoDir);
      final start = DateTime.utc(2026, 4, 4, 13, 30, 15);
      final ds = _FakeBootstrapDataSource()
        ..stored.add(StoredDiveKey(
          id: 'download1',
          dcVendor: 'Divesoft',
          dcSerial: 1234567,
          dcDiveNumber: 0,
          startTime: start.millisecondsSinceEpoch ~/ 1000,
          parserVersion: 1,
          dcFamily: null,
        ));
      final imp = _makeImporter(
        credentials: _FakeCredentials(),
        cloneRoot: cloneRoot,
        dataSource: ds,
      );
      final done = (await imp.import().toList()).last as BootstrapDone;
      expect(done.result.divesSkipped, 1);
      expect(done.result.divesImported, 0);
      expect(ds.importCalls, 0);
    });

    test('a manual dive keeps the exact serial and start-time check',
        () async {
      final cloneRoot = _tempDir('clones');
      final repoDir = _bootstrapClone(cloneRoot, 'tester@example.com');
      _copyFixtureDive(repoDir, '2004/06/19-Sat-09=00=00');
      final start = DateTime.utc(2004, 6, 19, 9);
      final s0 = start.millisecondsSinceEpoch ~/ 1000;
      StoredDiveKey key(String id, int serial, int t) => StoredDiveKey(
            id: id,
            dcVendor: null,
            dcSerial: serial,
            dcDiveNumber: 0,
            startTime: t,
            parserVersion: -1,
            dcFamily: null,
          );

      // 30 s away: a manual dive is not matched by a window.
      final near = _FakeBootstrapDataSource()..stored.add(key('a', 0, s0 + 30));
      var imp = _makeImporter(
        credentials: _FakeCredentials(),
        cloneRoot: cloneRoot,
        dataSource: near,
      );
      var done = (await imp.import().toList()).last as BootstrapDone;
      expect(done.result.divesImported, 1);

      // Same serial and start time: skipped.
      final exact = _FakeBootstrapDataSource()..stored.add(key('b', 0, s0));
      imp = _makeImporter(
        credentials: _FakeCredentials(),
        cloneRoot: cloneRoot,
        dataSource: exact,
      );
      done = (await imp.import().toList()).last as BootstrapDone;
      expect(done.result.divesSkipped, 1);
      expect(exact.importCalls, 0);
    });

    test('the importer never refreshes a stored dive', () async {
      final cloneRoot = _tempDir('clones');
      final repoDir = _bootstrapClone(cloneRoot, 'tester@example.com');
      _copyFixtureDive(repoDir, '2026/04/04-Sat-13=30=15');
      final ds = _FakeBootstrapDataSource();
      final imp = _makeImporter(
        credentials: _FakeCredentials(),
        cloneRoot: cloneRoot,
        dataSource: ds,
      );
      await imp.import().toList();
      expect(ds.matchFlags, [false]);
    });

    test('a second folder for the same dive in one run is skipped',
        () async {
      final cloneRoot = _tempDir('clones');
      final repoDir = _bootstrapClone(cloneRoot, 'tester@example.com');
      _copyFixtureDive(repoDir, '2026/04/04-Sat-13=30=15');
      // The same dive again, 30 s later, as a Subsurface multi-DC or
      // hand-edited entry would be.
      final dst = Directory(p.join(repoDir.path, '2026/04/04-Sat-13=30=45'))
        ..createSync(recursive: true);
      for (final f in Directory(p.join(repoDir.path, '2026/04/04-Sat-13=30=15'))
          .listSync()
          .whereType<File>()) {
        f.copySync(p.join(dst.path, p.basename(f.path)));
      }
      final ds = _OutcomeDataSource(ImportOutcome.inserted);
      final imp = _makeImporter(
        credentials: _FakeCredentials(),
        cloneRoot: cloneRoot,
        dataSource: ds,
      );
      final done = (await imp.import().toList()).last as BootstrapDone;
      expect(done.result.divesImported, 1);
      expect(done.result.divesSkipped, 1);
      expect(ds.importCalls, 1);
    });

    test('only an inserted dive gets its annotation; refreshed and '
        'unchanged do not', () async {
      for (final entry in {
        ImportOutcome.inserted: 1,
        ImportOutcome.insertedFlagged: 1,
        ImportOutcome.refreshed: 0,
        ImportOutcome.unchanged: 0,
        ImportOutcome.rejected: 0,
      }.entries) {
        final cloneRoot = _tempDir('clones');
        final repoDir = _bootstrapClone(cloneRoot, 'tester@example.com');
        _copyFixtureDive(repoDir, '2025/05/04-Sun-09=48=36');
        final ds = _OutcomeDataSource(entry.key);
        final imp = _makeImporter(
          credentials: _FakeCredentials(),
          cloneRoot: cloneRoot,
          dataSource: ds,
        );
        await imp.import().toList();
        expect(ds.annotations.length, entry.value, reason: '${entry.key}');
      }
    });

    test('a dive whose import throws (annotation write failing with it) is '
        'not stored, so the next run imports it with its annotation',
        () async {
      final cloneRoot = _tempDir('clones');
      final repoDir = _bootstrapClone(cloneRoot, 'tester@example.com');
      _copyFixtureDive(repoDir, '2025/05/04-Sun-09=48=36');

      final failing = _ThrowingDataSource();
      final first = (await _makeImporter(
        credentials: _FakeCredentials(),
        cloneRoot: cloneRoot,
        dataSource: failing,
      ).import().toList())
          .last as BootstrapDone;
      expect(first.result.divesUnmappable, 1);
      expect(failing.stored, isEmpty);
      expect(failing.annotations, isEmpty);

      final working = _FakeBootstrapDataSource();
      final second = (await _makeImporter(
        credentials: _FakeCredentials(),
        cloneRoot: cloneRoot,
        dataSource: working,
      ).import().toList())
          .last as BootstrapDone;
      expect(second.result.divesImported, 1);
      expect(working.annotations, hasLength(1));
    });

    test('a failing or rejected import is reported once with where=bootstrap',
        () async {
      for (final ds in [
        _ThrowingDataSource(),
        _OutcomeDataSource(ImportOutcome.rejected),
      ]) {
        final cloneRoot = _tempDir('clones');
        final repoDir = _bootstrapClone(cloneRoot, 'tester@example.com');
        _copyFixtureDive(repoDir, '2025/05/04-Sun-09=48=36');
        final reports = <String>[];
        final imp = _makeImporter(
          credentials: _FakeCredentials(),
          cloneRoot: cloneRoot,
          dataSource: ds,
          reporter: (e, st, where) => reports.add(where),
        );
        final done = (await imp.import().toList()).last as BootstrapDone;
        expect(done.result.divesUnmappable, 1);
        expect(reports, ['bootstrap']);
      }
    });

    test('an existing id never gets its annotation rewritten', () async {
      final cloneRoot = _tempDir('clones');
      final repoDir = _bootstrapClone(cloneRoot, 'tester@example.com');
      _copyFixtureDive(repoDir, '2025/05/04-Sun-09=48=36');
      final ds = _AlwaysExistingDataSource();
      final imp = _makeImporter(
        credentials: _FakeCredentials(),
        cloneRoot: cloneRoot,
        dataSource: ds,
      );
      final done = (await imp.import().toList()).last as BootstrapDone;
      expect(ds.importCalls, 1);
      expect(done.result.divesSkipped, 1);
      expect(ds.annotations, isEmpty);
    });

    test('manual-only dives (no model line) import with synthesised DC',
        () async {
      final cloneRoot = _tempDir('clones');
      final ds = _FakeBootstrapDataSource();

      final repoDir = _bootstrapClone(cloneRoot, 'tester@example.com');
      _copyFixtureDive(repoDir, '2004/06/19-Sat-09=00=00'); // ancient manual
      _copyFixtureDive(repoDir, '2026/04/04-Sat-13=30=15'); // real Petrel

      final imp = _makeImporter(
        credentials: _FakeCredentials(),
        cloneRoot: cloneRoot,
        dataSource: ds,
      );

      final events = await imp.import().toList();
      final done = events.last as BootstrapDone;
      // Both dives import — manual one with dcSerial=0, dcModel=unknown.
      // Previously the mapper rejected manual entries; we now synthesise
      // so users don't lose dives that exist in their Subsurface log.
      expect(done.result.divesImported, 2);
      expect(done.result.divesSkipped, 0);
      expect(done.result.divesUnmappable, 0);
    });

    test('site file is consulted via divesiteid and populates annotation',
        () async {
      final cloneRoot = _tempDir('clones');
      final ds = _FakeBootstrapDataSource();

      // The 2025/05/04 dive's `divesiteid` is `d13686a9`. Our bundled
      // site fixtures don't include that hex, so we re-key the
      // Om Sid (0a9f7232) site file under d13686a9 to make the
      // resolver succeed.
      final repoDir = _bootstrapClone(cloneRoot, 'tester@example.com');
      _copyFixtureDive(repoDir, '2025/05/04-Sun-09=48=36');
      _copyFixtureSite(repoDir, '0a9f7232', destHexId: 'd13686a9');

      final imp = _makeImporter(
        credentials: _FakeCredentials(),
        cloneRoot: cloneRoot,
        dataSource: ds,
      );

      final events = await imp.import().toList();
      final done = events.last as BootstrapDone;
      expect(done.result.divesImported, 1);

      // The annotation was upserted with the parsed site name + coords.
      expect(ds.annotations, hasLength(1));
      final ann = ds.annotations.values.single;
      expect(ann.siteName, 'Om Sid - Dahab');
      expect(ann.siteLatitude, closeTo(28.420550, 1e-6));
      expect(ann.siteLongitude, closeTo(34.457473, 1e-6));
    });

    test('missing site file → annotation imports without site coords',
        () async {
      final cloneRoot = _tempDir('clones');
      final ds = _FakeBootstrapDataSource();

      // Same dive as above but we deliberately don't copy the Site
      // file. The annotation should still come through (it has buddies
      // / tags / notes etc).
      final repoDir = _bootstrapClone(cloneRoot, 'tester@example.com');
      _copyFixtureDive(repoDir, '2025/05/04-Sun-09=48=36');

      final imp = _makeImporter(
        credentials: _FakeCredentials(),
        cloneRoot: cloneRoot,
        dataSource: ds,
      );

      final events = await imp.import().toList();
      final done = events.last as BootstrapDone;
      expect(done.result.divesImported, 1);

      // 2025/05/04 fixture has buddies / suit / tags so an annotation
      // is still produced — just without site coords because no Site
      // file was on disk.
      final ann = ds.annotations.values.single;
      expect(ann.siteName, isNull);
      expect(ann.siteLatitude, isNull);
      expect(ann.siteLongitude, isNull);
    });

    test('PullConflictException drops the stale clone and clones fresh',
        () async {
      final cloneRoot = _tempDir('clones');
      final ds = _FakeBootstrapDataSource();

      final repoDir = _bootstrapClone(cloneRoot, 'tester@example.com');
      _copyFixtureDive(repoDir, '2026/04/04-Sat-13=30=15');

      final repos = <_FakeRepo>[];
      final imp = SubsurfaceBootstrapImporter(
        credentials: _FakeCredentials(),
        localCloneRoot: cloneRoot,
        dataSource: ds,
        repoFactory: ({
          required Directory localDir,
          required String remoteUrl,
          required SubsurfaceCredentialsSource credentials,
        }) {
          final r = _FakeRepo(
            localDir: localDir,
            remoteUrl: remoteUrl,
            credentials: credentials,
            pullThrows:
                repos.isEmpty ? PullConflictException('diverged') : null,
          );
          // The fresh clone brings a different tree.
          r.onClone = () =>
              _copyFixtureDive(localDir, '2025/05/04-Sun-09=48=36');
          repos.add(r);
          return r;
        },
      );

      final events = await imp.import().toList();
      final done = events.last as BootstrapDone;
      expect(repos, hasLength(2));
      expect(repos[1].cloneCalls, 1);
      expect(repos[1].pullCalls, 0);
      // The stale folder is gone, only the fresh tree was read.
      expect(done.result.divesImported, 1);
      expect(
          Directory(p.join(repoDir.path, '2026/04/04-Sat-13=30=15'))
              .existsSync(),
          isFalse);
    });

    test('a clone without a remote-tracking branch is replaced too',
        () async {
      final cloneRoot = _tempDir('clones');
      final repoDir = _bootstrapClone(cloneRoot, 'tester@example.com');
      _copyFixtureDive(repoDir, '2026/04/04-Sat-13=30=15');

      var made = 0;
      final imp = SubsurfaceBootstrapImporter(
        credentials: _FakeCredentials(),
        localCloneRoot: cloneRoot,
        dataSource: _FakeBootstrapDataSource(),
        repoFactory: ({
          required Directory localDir,
          required String remoteUrl,
          required SubsurfaceCredentialsSource credentials,
        }) =>
            _FakeRepo(
          localDir: localDir,
          remoteUrl: remoteUrl,
          credentials: credentials,
          pullThrows:
              made++ == 0 ? MissingRemoteBranchException('no branch') : null,
        ),
      );

      final done = (await imp.import().toList()).last as BootstrapDone;
      expect(made, 2);
      expect(done.result.divesImported, 0);
    });

    test('a failing fresh clone fails the run instead of reading the old tree',
        () async {
      final cloneRoot = _tempDir('clones');
      final ds = _FakeBootstrapDataSource();
      final repoDir = _bootstrapClone(cloneRoot, 'tester@example.com');
      _copyFixtureDive(repoDir, '2026/04/04-Sat-13=30=15');

      var made = 0;
      final imp = SubsurfaceBootstrapImporter(
        credentials: _FakeCredentials(),
        localCloneRoot: cloneRoot,
        dataSource: ds,
        repoFactory: ({
          required Directory localDir,
          required String remoteUrl,
          required SubsurfaceCredentialsSource credentials,
        }) {
          final first = made++ == 0;
          return _FakeRepo(
            localDir: localDir,
            remoteUrl: remoteUrl,
            credentials: credentials,
            pullThrows: first ? PullConflictException('diverged') : null,
            cloneThrows: first ? null : GitException('network down'),
          );
        },
      );

      final events = await imp.import().toList();
      expect(
        events.last,
        isA<BootstrapFailed>().having((e) => e.exception.toString(),
            'exception', contains('re-clone failed')),
      );
      expect(ds.imported, isEmpty);
    });

    test('another pull failure still fails the run without a re-clone',
        () async {
      final cloneRoot = _tempDir('clones');
      final repoDir = _bootstrapClone(cloneRoot, 'tester@example.com');
      _copyFixtureDive(repoDir, '2026/04/04-Sat-13=30=15');

      var made = 0;
      final imp = SubsurfaceBootstrapImporter(
        credentials: _FakeCredentials(),
        localCloneRoot: cloneRoot,
        dataSource: _FakeBootstrapDataSource(),
        repoFactory: ({
          required Directory localDir,
          required String remoteUrl,
          required SubsurfaceCredentialsSource credentials,
        }) {
          made++;
          return _FakeRepo(
            localDir: localDir,
            remoteUrl: remoteUrl,
            credentials: credentials,
            pullThrows: GitException('timeout'),
          );
        },
      );

      final events = await imp.import().toList();
      expect(events.last, isA<BootstrapFailed>());
      expect(made, 1);
      expect(Directory(p.join(repoDir.path, '2026/04/04-Sat-13=30=15'))
          .existsSync(), isTrue);
    });
  });

  group('SubsurfaceBootstrapImporter.isPlatformSupported', () {
    test('mirrors SubsurfaceRepo.isPlatformSupported', () {
      final imp = SubsurfaceBootstrapImporter(
        credentials: _FakeCredentials(),
        localCloneRoot: _tempDir('clones'),
        dataSource: _FakeBootstrapDataSource(),
      );
      expect(imp.isPlatformSupported, SubsurfaceRepo.isPlatformSupported);
    });
  });

  // Real libgit2 against a local bare remote, as repo_test.dart does.
  group('SubsurfaceBootstrapImporter against a local bare remote', () {
    const email = 'tester@example.com';

    test('a rewritten remote history is picked up by the next run', () async {
      final bare = _tempDir('bare');
      _git(bare.path, ['init', '--bare', '--initial-branch=$email']);
      final remote = 'file://${bare.path}';
      _seedRemote(bare, email, '2026/04/04-Sat-13=30=15', force: false);

      final cloneRoot = _tempDir('clones');
      Future<BootstrapDone> run(_FakeBootstrapDataSource ds) async {
        final imp = SubsurfaceBootstrapImporter(
          credentials: _FakeCredentials(),
          localCloneRoot: cloneRoot,
          dataSource: ds,
        )..remoteUrlOverride = remote;
        return (await imp.import().toList()).last as BootstrapDone;
      }

      final ds1 = _FakeBootstrapDataSource();
      expect((await run(ds1)).result.divesImported, 1);
      final firstStart = ds1.imported.single.dive.startTime;

      // Non-fast-forward: unrelated history replaces the branch, the way the
      // corruption fix force-pushes from the user's own repo.
      _seedRemote(bare, email, '2025/05/04-Sun-09=48=36', force: true);

      final ds2 = _FakeBootstrapDataSource();
      expect((await run(ds2)).result.divesImported, 1);
      expect(ds2.imported.single.dive.startTime, isNot(firstStart));
    });
  });
}
