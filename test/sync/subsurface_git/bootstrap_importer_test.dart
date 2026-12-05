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

  /// Every refreshSubsurfaceCopy call, and what it answers.
  final List<ConvertedDive> refreshCalls = [];
  ImportOutcome refreshOutcome = ImportOutcome.unchanged;

  @override
  Future<ImportOutcome> refreshSubsurfaceCopy(ConvertedDive converted) async {
    refreshCalls.add(converted);
    return refreshOutcome;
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

  /// Dive numbers offered, in order.
  final List<int> numbers = [];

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
    numbers.add(converted.dive.dcDiveNumber);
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

const _petrelDive = '2026/04/04-Sat-13=30=15';
const _petrelDc = 'Divecomputer';
final _petrelStart =
    DateTime.utc(2026, 4, 4, 13, 30, 15).millisecondsSinceEpoch ~/ 1000;

String _petrelFile(String name) =>
    File('$_fixturesRoot/dives/$_petrelDive/$name').readAsStringSync();

/// The Petrel fixture's recording (serial b89641e4) under another serial.
String _recording(String serialHex) =>
    _petrelFile(_petrelDc).replaceAll('"b89641e4"', '"$serialHex"');

/// Write a dive folder at [relPath]. [recordings] maps file name to text, by
/// default the Petrel fixture's recording; they are created in that order.
void _writeDive(
  Directory repoRoot,
  String relPath, {
  List<String> diveFiles = const ['Dive-705'],
  Map<String, String>? recordings,
}) {
  final dst = Directory(p.join(repoRoot.path, relPath))
    ..createSync(recursive: true);
  for (final name in diveFiles) {
    File(p.join(dst.path, name)).writeAsStringSync(_petrelFile('Dive-705'));
  }
  for (final e in (recordings ?? {_petrelDc: _petrelFile(_petrelDc)}).entries) {
    File(p.join(dst.path, e.key)).writeAsStringSync(e.value);
  }
}

/// The Petrel fixture's recording as [model], without a Serial line.
String _recordingWithoutSerial(String model) => _petrelFile(_petrelDc)
    .replaceAll('Shearwater Petrel 3', model)
    .replaceAll('keyvalue "Serial" "b89641e4"\n', '');

StoredDiveKey _storedKey(
  int startTime, {
  String id = 'stored1',
  String? vendor = 'Shearwater',
  int serial = 0xb89641e4,
  int diveNumber = 705,
  int parserVersion = 1,
}) =>
    StoredDiveKey(
      id: id,
      dcVendor: vendor,
      dcSerial: serial,
      dcDiveNumber: diveNumber,
      startTime: startTime,
      parserVersion: parserVersion,
      dcFamily: null,
    );

/// Keeps what it imports as production does, so a later run sees it stored.
class _KeepingDataSource extends _OutcomeDataSource {
  _KeepingDataSource() : super(ImportOutcome.inserted);

  @override
  Future<ImportOutcome> importDive({
    required ConvertedDive converted,
    required Uint8List rawBlob,
    required int parserVersion,
    required bool matchSubsurfaceCopies,
    DiveAnnotation? annotation,
  }) async {
    importCalls++;
    final dive = converted.dive;
    imported.add(converted);
    if (annotation != null) annotations[annotation.diveId] = annotation;
    stored.add(StoredDiveKey(
      id: dive.id,
      dcVendor: dive.dcVendor,
      dcSerial: dive.dcSerial,
      dcDiveNumber: dive.dcDiveNumber,
      startTime: dive.startTime.millisecondsSinceEpoch ~/ 1000,
      parserVersion: parserVersion,
      dcFamily: dive.dcFamily,
    ));
    return ImportOutcome.inserted;
  }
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

    test('a second run refreshes the Subsurface copies it stored, and only '
        'those', () async {
      final cloneRoot = _tempDir('clones');
      final repoDir = _bootstrapClone(cloneRoot, 'tester@example.com');
      _copyFixtureDive(repoDir, '2026/04/04-Sat-13=30=15');
      _copyFixtureDive(repoDir, '2026/04/27-Mon-11=33=43');
      _copyFixtureDive(repoDir, '2025/05/04-Sun-09=48=36');
      final first = _FakeBootstrapDataSource();
      await _makeImporter(
        credentials: _FakeCredentials(),
        cloneRoot: cloneRoot,
        dataSource: first,
      ).import().toList();
      final dives = [for (final c in first.imported) c.dive];
      expect(dives, hasLength(3));

      // Two are stored as Subsurface copies, one came from a download.
      StoredDiveKey key(int i, int version) => StoredDiveKey(
            id: dives[i].id,
            dcVendor: dives[i].dcVendor,
            dcSerial: dives[i].dcSerial,
            dcDiveNumber: dives[i].dcDiveNumber,
            startTime: dives[i].startTime.millisecondsSinceEpoch ~/ 1000,
            parserVersion: version,
            dcFamily: dives[i].dcFamily,
          );
      final second = _FakeBootstrapDataSource()
        ..stored.addAll([key(0, -1), key(1, -1), key(2, 1)])
        ..refreshOutcome = ImportOutcome.refreshed;
      final events = await _makeImporter(
        credentials: _FakeCredentials(),
        cloneRoot: cloneRoot,
        dataSource: second,
      ).import().toList();

      final done = events.last as BootstrapDone;
      expect(second.importCalls, 0);
      expect(second.refreshCalls.map((c) => c.dive.id).toSet(),
          {dives[0].id, dives[1].id});
      expect(done.result.divesRefreshed, 2);
      expect(done.result.divesSkipped, 3);
      expect(done.result.divesImported, 0);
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

  group('folder names and matching (#361)', () {
    late Directory cloneRoot;
    late Directory repoDir;

    setUp(() {
      cloneRoot = _tempDir('clones');
      repoDir = _bootstrapClone(cloneRoot, 'tester@example.com');
    });

    Future<SubsurfaceBootstrapResult> run(_FakeBootstrapDataSource ds) async {
      final events = await _makeImporter(
        credentials: _FakeCredentials(),
        cloneRoot: cloneRoot,
        dataSource: ds,
      ).import().toList();
      expect(events.last, isA<BootstrapDone>());
      return (events.last as BootstrapDone).result;
    }

    void expectCounts(SubsurfaceBootstrapResult r,
            {int imported = 0, int skipped = 0, int unmappable = 0}) =>
        expect((r.divesImported, r.divesSkipped, r.divesUnmappable),
            (imported, skipped, unmappable));

    test('a dive in a trip is imported', () async {
      _writeDive(repoDir, '2026/04/02-Zeeland/04-Sat-13=30=15');
      final ds = _FakeBootstrapDataSource();
      expectCounts(await run(ds), imported: 1);
      expect(ds.imported.single.dive.startTime,
          DateTime.utc(2026, 4, 4, 13, 30, 15));
      expect(ds.imported.single.dive.dcDiveNumber, 705);
    });

    test('a dive in a trip under another month, with the right start time',
        () async {
      _writeDive(repoDir, '2025/12/28-Egypt/2026-01-02-Fri-09=10=11');
      _writeDive(repoDir, '2025/11/28-Egypt/12-02-Tue-09=10=11');
      final ds = _FakeBootstrapDataSource();
      expectCounts(await run(ds), imported: 2);
      expect([for (final d in ds.imported) d.dive.startTime], [
        DateTime.utc(2025, 12, 2, 9, 10, 11),
        DateTime.utc(2026, 1, 2, 9, 10, 11),
      ]);
    });

    test('a folder with ~hex is imported', () async {
      _writeDive(repoDir, '2026/04/04-Sat-13=30=15~1a2B');
      _writeDive(repoDir, '2026/04/02-Zeeland~ff/05-Sun-13=30=15~0c');
      expectCounts(await run(_FakeBootstrapDataSource()), imported: 2);
    });

    test('an unnumbered dive is imported with dive number 0', () async {
      _writeDive(repoDir, _petrelDive, diveFiles: ['Dive']);
      final ds = _FakeBootstrapDataSource();
      expectCounts(await run(ds), imported: 1);
      expect(ds.imported.single.dive.dcDiveNumber, 0);
      expect(ds.imported.single.dive.id,
          generateDiveId(0xb89641e4, 0, _petrelStart));
    });

    test('an unnumbered dive imported twice is stored once', () async {
      _writeDive(repoDir, _petrelDive, diveFiles: ['Dive']);
      final ds = _KeepingDataSource();
      expectCounts(await run(ds), imported: 1);
      expectCounts(await run(ds), skipped: 1);
      expect(ds.importCalls, 1);
    });

    test('a stored dive numbered, or moved into a trip, in Subsurface since is '
        'not imported again', () async {
      _writeDive(repoDir, _petrelDive, diveFiles: ['Dive']);
      final ds = _KeepingDataSource();
      expectCounts(await run(ds), imported: 1);
      Directory(p.join(repoDir.path, '2026')).deleteSync(recursive: true);
      _writeDive(repoDir, '2026/04/02-Zeeland/04-Sat-13=30=15',
          diveFiles: ['Dive-9']);
      expectCounts(await run(ds), skipped: 1);
      expect(ds.importCalls, 1);
    });

    test('a manual dive with a changed number is found by its start time',
        () async {
      _copyFixtureDive(repoDir, '2004/06/19-Sat-09=00=00');
      final start =
          DateTime.utc(2004, 6, 19, 9).millisecondsSinceEpoch ~/ 1000;
      final ds = _FakeBootstrapDataSource()
        ..stored.add(_storedKey(start,
            vendor: null, serial: 0, diveNumber: 9999, parserVersion: -1));
      expectCounts(await run(ds), skipped: 1);
    });

    test('of several Dive files the highest number is taken', () async {
      _writeDive(repoDir, _petrelDive,
          diveFiles: ['Dive-9', 'Dive-10', 'Dive']);
      final ds = _FakeBootstrapDataSource();
      expectCounts(await run(ds), imported: 1);
      expect(ds.imported.single.dive.dcDiveNumber, 10);
    });

    test('a dive stored from its second recording is not imported again',
        () async {
      _writeDive(repoDir, _petrelDive, recordings: {
        'Divecomputer': _recording('11111111'),
        'Divecomputer-001': _recording('22222222'),
      });
      for (final gap in [0, 40]) {
        final ds = _FakeBootstrapDataSource()
          ..stored.add(_storedKey(_petrelStart + gap, serial: 0x22222222));
        expectCounts(await run(ds), skipped: 1);
        expect(ds.importCalls, 0);
      }
    });

    test('a dive whose second recording was imported earlier in the run is '
        'not imported again', () async {
      _writeDive(repoDir, _petrelDive,
          recordings: {'Divecomputer': _recording('22222222')});
      _writeDive(repoDir, '2026/04/04-Sat-13=30=45', recordings: {
        'Divecomputer': _recording('11111111'),
        'Divecomputer-001': _recording('22222222'),
      });
      final ds = _OutcomeDataSource(ImportOutcome.inserted);
      expectCounts(await run(ds), imported: 1, skipped: 1);
    });

    for (final gap in [40, -40]) {
      test('a folder $gap s from a stored dive is skipped, even when that dive '
          'has its own folder', () async {
        _writeDive(repoDir, _petrelDive);
        _writeDive(
            repoDir, '2026/04/04-Sat-13=${gap > 0 ? '30=55' : '29=35'}',
            diveFiles: ['Dive-706']);
        final ds = _FakeBootstrapDataSource()
          ..stored.add(_storedKey(_petrelStart));
        expectCounts(await run(ds), skipped: 2);
        expect(ds.importCalls, 0);
      });
    }

    test('a folder 61 s from a stored dive is imported', () async {
      _writeDive(repoDir, '2026/04/04-Sat-13=31=16', diveFiles: ['Dive-706']);
      _writeDive(repoDir, '2026/04/04-Sat-13=29=14', diveFiles: ['Dive-704']);
      final ds = _FakeBootstrapDataSource()..stored.add(_storedKey(_petrelStart));
      expectCounts(await run(ds), imported: 2);
    });

    test('the same dive in two folders 30 s apart is imported once, however '
        'often Import runs', () async {
      _writeDive(repoDir, _petrelDive);
      _writeDive(repoDir, '2026/04/04-Sat-13=30=45', diveFiles: ['Dive-706']);
      final ds = _KeepingDataSource();
      expectCounts(await run(ds), imported: 1, skipped: 1);
      expectCounts(await run(ds), skipped: 2);
      expectCounts(await run(ds), skipped: 2);
      expect(ds.importCalls, 1);
    });

    test('a second run over every kind of folder imports nothing', () async {
      void write(String path,
              {List<String> diveFiles = const ['Dive-705'],
              List<String> dcs = const ['Divecomputer']}) =>
          _writeDive(repoDir, path, diveFiles: diveFiles, recordings: {
            for (final (i, n) in dcs.indexed)
              n: i == 0 ? _petrelFile(_petrelDc) : _recording('${i}0000000')
          });
      write('2026/04/02-Zeeland/04-Sat-13=30=15'); // in a trip
      write('2026/04/04-Sat-13=30=15~1a'); // the same second
      write('2026/04/04-Sat-13=30=45'); // within the window
      write('2025/12/28-Egypt/2026-01-02-Fri-09=10=11'); // another month
      write('2026/05/01-Fri-10=00=00', diveFiles: ['Dive']); // unnumbered
      write('2026/05/02-Sat-10=00=00', diveFiles: ['Dive', 'Dive-8', 'Dive-9']);
      write('2026/05/03-Sun-10=00=00', dcs: ['Divecomputer', 'Divecomputer-001']);
      write('2026/05/04-Mon-10=00=00',
          dcs: ['Divecomputer-001', 'Divecomputer-002', 'Divecomputer-old']);
      write('2026/05/05-Tue-10=00=00', diveFiles: []); // no Dive file
      write('2026/05/06-Wed-10=00=00', dcs: []); // no recording
      write('2026/05/07-Thu-10=00=00', dcs: ['Divecomputer-001']);
      File(p.join(repoDir.path, '2026/05/07-Thu-10=00=00/Divecomputer'))
          .writeAsBytesSync([0xff, 0xfe, 0xff]); // unreadable
      write('2026/05/Pictures');
      _copyFixtureDive(repoDir, '2004/06/19-Sat-09=00=00'); // manual
      // Another brand, with a decimal serial.
      _writeDive(repoDir, '2026/05/08-Fri-10=00=00', recordings: {
        'Divecomputer': _petrelFile(_petrelDc)
            .replaceAll('Shearwater Petrel 3', 'Divesoft Liberty')
            .replaceAll('"b89641e4"', '"1234567"'),
      });
      final ds = _KeepingDataSource();
      expectCounts(await run(ds), imported: 8, skipped: 2, unmappable: 3);
      expectCounts(await run(ds), skipped: 10, unmappable: 3);
      expect(ds.importCalls, 8);
    });

    test('a stored id is skipped, whatever its serial and start time say',
        () async {
      _writeDive(repoDir, _petrelDive);
      final ds = _FakeBootstrapDataSource()
        ..stored.add(_storedKey(_petrelStart + 500,
            id: generateDiveId(0xb89641e4, 705, _petrelStart), serial: 7));
      expectCounts(await run(ds), skipped: 1);
      expect(ds.importCalls, 0);
    });

    test('two folders that could both be the stored dive: neither is imported',
        () async {
      _writeDive(repoDir, '2026/04/04-Sat-13=30=05');
      _writeDive(repoDir, '2026/04/04-Sat-13=30=25', diveFiles: ['Dive-706']);
      final ds = _FakeBootstrapDataSource()..stored.add(_storedKey(_petrelStart));
      expectCounts(await run(ds), skipped: 2);
    });

    test('a download stored without a vendor counts as Shearwater', () async {
      _copyDivesoftDive(repoDir);
      final ds = _FakeBootstrapDataSource()
        ..stored.add(
            _storedKey(_petrelStart + 10, vendor: null, serial: 1234567));
      expectCounts(await run(ds), imported: 1);
    });

    test('the lowest-numbered recording is imported, whatever order the '
        'files are listed in', () async {
      const names = [
        'Divecomputer-001',
        'Divecomputer-002',
        'Divecomputer-9',
        'Divecomputer-10',
      ];
      String text(String name) => _recording(
          '${names.contains(name) ? names.indexOf(name) + 1 : name == 'Divecomputer' ? 'f' : 'e'}0000000');
      for (final (present, want) in [
        (names, 1),
        (names.sublist(1), 2),
        (names.sublist(2), 3),
        ([...names, 'Divecomputer'], 0xf),
        (['Divecomputer', ...names], 0xf),
        // The same number twice: by name.
        (['Divecomputer', 'Divecomputer-0'], 0xf),
        (['Divecomputer-01', 'Divecomputer-001'], 1),
      ]) {
        for (final order in [present, present.reversed]) {
          Directory(p.join(repoDir.path, '2026')).createSync();
          Directory(p.join(repoDir.path, '2026')).deleteSync(recursive: true);
          _writeDive(repoDir, _petrelDive,
              recordings: {for (final n in order) n: text(n)});
          final ds = _FakeBootstrapDataSource();
          expectCounts(await run(ds), imported: 1);
          expect(ds.imported.single.dive.dcSerial, want * 0x10000000,
              reason: '$order');
        }
      }
    });

    test('folders with the same start time are taken in name order', () async {
      for (final order in [
        ['04-Sat-13=30=15', '04-Sat-13=30=15~1', '04-Sat-13=30=15~2'],
        ['04-Sat-13=30=15~2', '04-Sat-13=30=15~1', '04-Sat-13=30=15'],
      ]) {
        Directory(p.join(repoDir.path, '2026')).createSync();
        Directory(p.join(repoDir.path, '2026')).deleteSync(recursive: true);
        for (final name in order) {
          _writeDive(repoDir, '2026/04/$name',
              diveFiles: ['Dive-${name.endsWith('15') ? 11 : 12}']);
        }
        final ds = _OutcomeDataSource(ImportOutcome.inserted);
        expectCounts(await run(ds), imported: 1, skipped: 2);
        expect(ds.numbers, [11]);
      }
    });

    test('a recording that can not be read is not replaced by another one',
        () async {
      for (final (bad, good) in [
        ('Divecomputer', 'Divecomputer-001'),
        ('Divecomputer-001', 'Divecomputer-002'),
      ]) {
        _writeDive(repoDir, _petrelDive, recordings: {good: _recording('1')});
        final file = File(p.join(repoDir.path, _petrelDive, bad));
        for (final bytes in [
          [0xff, 0xfe, 0xff],
          '\n\n'.codeUnits,
          <int>[],
        ]) {
          file.writeAsBytesSync(bytes);
          final ds = _FakeBootstrapDataSource();
          expectCounts(await run(ds), unmappable: 1);
          expect(ds.importCalls, 0);
        }
        Directory(p.join(repoDir.path, '2026')).deleteSync(recursive: true);
      }
    });

    test('a recording that can not be read leaves the others to compare',
        () async {
      _writeDive(repoDir, _petrelDive, recordings: {
        'Divecomputer': _recording('11111111'),
        'Divecomputer-002': _recording('22222222'),
        'Divecomputer-old': _recording('33333333'),
      });
      File(p.join(repoDir.path, _petrelDive, 'Divecomputer-001'))
          .writeAsBytesSync([0xff, 0xfe, 0xff]);
      final ds = _FakeBootstrapDataSource()
        ..stored.add(_storedKey(_petrelStart, serial: 0x22222222));
      expectCounts(await run(ds), skipped: 1);
      final other = _FakeBootstrapDataSource()
        ..stored.add(_storedKey(_petrelStart, serial: 0x33333333));
      expectCounts(await run(other), imported: 1);
      expect(other.imported.single.dive.dcSerial, 0x11111111);
    });

    test('a folder without a Dive file is unmappable', () async {
      _writeDive(repoDir, _petrelDive, diveFiles: []);
      expectCounts(await run(_FakeBootstrapDataSource()), unmappable: 1);
    });

    for (final path in [
      '2026/04/Pictures',
      '2026/04/02-Trip',
      _petrelDive, // a dive folder
      '2026/04/02-Trip/03-Fri-10=00=00',
    ]) {
      test('an unreadable $path does not stop the import', () async {
        _writeDive(repoDir, '2026/04/05-Sun-10=00=00');
        final dir = Directory(p.join(repoDir.path, path))
          ..createSync(recursive: true);
        Process.runSync('chmod', ['000', dir.path]);
        addTearDown(() => Process.runSync('chmod', ['700', dir.path]));
        try {
          dir.listSync();
          markTestSkipped('chmod 000 does not deny this user');
          return;
        } on FileSystemException {
          // Denied, as needed.
        }
        expectCounts(await run(_FakeBootstrapDataSource()),
            imported: 1, unmappable: path.contains('=') ? 1 : 0);
      }, skip: Platform.isWindows);
    }

    test('files between the folders are passed over', () async {
      _writeDive(repoDir, _petrelDive);
      _writeDive(repoDir, '2026/04/02-Trip/05-Sun-10=00=00');
      // On both sides of the dives, in whatever order the disk lists them.
      for (final dir in ['', '2026', '2026/04', '2026/04/02-Trip']) {
        for (final n in ['00', '01', '03', '04', 'a', 'b', 'x', 'y', 'z']) {
          File(p.join(repoDir.path, dir, '$n-file')).writeAsStringSync('x');
        }
      }
      expectCounts(await run(_FakeBootstrapDataSource()), imported: 2);
    });

    test('exactly 60 s from a stored dive is skipped, 61 s is imported',
        () async {
      _writeDive(repoDir, _petrelDive);
      for (final (gap, imported) in [(60, 0), (-60, 0), (61, 1), (-61, 1)]) {
        final ds = _FakeBootstrapDataSource()
          ..stored.add(_storedKey(_petrelStart + gap));
        expectCounts(await run(ds), imported: imported, skipped: 1 - imported);
      }
    });

    test('the same against a dive imported earlier in the run', () async {
      _writeDive(repoDir, _petrelDive);
      _writeDive(repoDir, '2026/04/04-Sat-13=31=15');
      final ds = _KeepingDataSource();
      expectCounts(await run(ds), imported: 1, skipped: 1);
      Directory(p.join(repoDir.path, '2026/04/04-Sat-13=31=15'))
          .renameSync(p.join(repoDir.path, '2026/04/04-Sat-13=31=16'));
      expectCounts(await run(_KeepingDataSource()), imported: 2);
    });

    test('a dive stored from any of three recordings is not imported again',
        () async {
      final serials = ['11111111', '22222222', '33333333'];
      _writeDive(repoDir, _petrelDive, recordings: {
        for (final (i, s) in serials.indexed)
          'Divecomputer-00$i': _recording(s),
      });
      for (final s in serials) {
        final ds = _FakeBootstrapDataSource()
          ..stored.add(
              _storedKey(_petrelStart, serial: int.parse(s, radix: 16)));
        expectCounts(await run(ds), skipped: 1);
      }
    });

    test('an empty Divecomputer-9 is not replaced by Divecomputer-10', () async {
      _writeDive(repoDir, _petrelDive, recordings: {
        'Divecomputer-10': _recording('1'),
        'Divecomputer-9': '',
      });
      expectCounts(await run(_FakeBootstrapDataSource()), unmappable: 1);
    });

    group('a recording with a brand and no serial', () {
      for (final model in ['Suunto Ocean', 'Shearwater Petrel 3']) {
        test('$model: shifted 30 s in Subsurface, it is not imported again',
            () async {
          final dc = {'Divecomputer': _recordingWithoutSerial(model)};
          _writeDive(repoDir, _petrelDive, recordings: dc);
          final ds = _KeepingDataSource();
          expectCounts(await run(ds), imported: 1);
          expect(ds.stored.single.dcSerial, 0);
          Directory(p.join(repoDir.path, _petrelDive)).renameSync(
              p.join(repoDir.path, '2026/04/04-Sat-13=30=45'));
          expectCounts(await run(ds), skipped: 1);
        });
      }

      test('two folders 30 s apart are imported once, however often Import '
          'runs', () async {
        final dc = {'Divecomputer': _recordingWithoutSerial('Suunto Ocean')};
        _writeDive(repoDir, _petrelDive, recordings: dc);
        _writeDive(repoDir, '2026/04/04-Sat-13=30=45', recordings: dc);
        final ds = _KeepingDataSource();
        expectCounts(await run(ds), imported: 1, skipped: 1);
        expectCounts(await run(ds), skipped: 2);
      });

      test('a stored download without a serial, 3 s apart, hides it; another '
          'brand or a minute and a second do not', () async {
        _writeDive(repoDir, _petrelDive, recordings: {
          'Divecomputer': _recordingWithoutSerial('Suunto Ocean')
        });
        for (final (vendor, gap, imported) in [
          ('Suunto', -3, 0),
          ('Suunto', 60, 0),
          ('Suunto', 61, 1),
          ('Mares', -3, 1),
        ]) {
          final ds = _FakeBootstrapDataSource()
            ..stored.add(
                _storedKey(_petrelStart + gap, vendor: vendor, serial: 0));
          expectCounts(await run(ds),
              imported: imported, skipped: 1 - imported);
        }
      });

      test('a stored dive with a serial does not hide it', () async {
        _writeDive(repoDir, _petrelDive, recordings: {
          'Divecomputer': _recordingWithoutSerial('Suunto Ocean')
        });
        final ds = _FakeBootstrapDataSource()
          ..stored.add(
              _storedKey(_petrelStart, vendor: 'Suunto', serial: 1234));
        expectCounts(await run(ds), imported: 1);
      });
    });

    for (final (what, pre) in [
      ('a fresh log', <StoredDiveKey>[]),
      ("A's download stored", [_storedKey(_petrelStart, serial: 0xa)]),
    ]) {
      test('[A, B] and a [B] of the same second in a trip, $what: one of them '
          'counts', () async {
        _writeDive(repoDir, '2026/04/02-Trip/04-Sat-13=30=15', recordings: {
          'Divecomputer': _recording('a'),
          'Divecomputer-001': _recording('b'),
        });
        _writeDive(repoDir, _petrelDive,
            diveFiles: ['Dive-706'],
            recordings: {'Divecomputer': _recording('b')});
        final ds = _KeepingDataSource()..stored.addAll(pre);
        final first = pre.isEmpty ? 1 : 0;
        expectCounts(await run(ds), imported: first, skipped: 2 - first);
        expectCounts(await run(ds), skipped: 2);
      });

      test('[B] before an [A, B] of the same second, $what: repeatable',
          () async {
        _writeDive(repoDir, _petrelDive, recordings: {
          'Divecomputer': _recording('a'),
          'Divecomputer-001': _recording('b'),
        });
        _writeDive(repoDir, '2026/04/02-Trip/04-Sat-13=30=15',
            diveFiles: ['Dive-706'],
            recordings: {'Divecomputer': _recording('b')});
        final ds = _KeepingDataSource()..stored.addAll(pre);
        expectCounts(await run(ds), imported: 1, skipped: 1);
        expectCounts(await run(ds), skipped: 2);
      });
    }

    test('a skipped folder hides its other recordings 60 s later, not 61 s',
        () async {
      for (final (second, imported) in [(15, 0), (16, 1)]) {
        _writeDive(repoDir, _petrelDive, recordings: {
          'Divecomputer': _recording('a'),
          'Divecomputer-001': _recording('b'),
        });
        _writeDive(repoDir, '2026/04/04-Sat-13=31=$second',
            recordings: {'Divecomputer': _recording('b')});
        final ds = _FakeBootstrapDataSource()
          ..stored.add(_storedKey(_petrelStart, serial: 0xa));
        expectCounts(await run(ds),
            imported: imported, skipped: 2 - imported);
        Directory(p.join(repoDir.path, '2026')).deleteSync(recursive: true);
      }
    });

    for (final (what, pre, imported) in [
      ('the first stored', [_storedKey(_petrelStart)], [100]),
      ('an empty log', <StoredDiveKey>[], [0, 100]),
    ]) {
      test('folders 50 s apart, $what: a hidden folder does not hide the next',
          () async {
        for (final (i, name) in ['30=15', '31=05', '31=55', '32=45'].indexed) {
          _writeDive(repoDir, '2026/04/04-Sat-13=$name',
              diveFiles: ['Dive-$i']);
        }
        final ds = _KeepingDataSource()..stored.addAll(pre);
        expectCounts(await run(ds),
            imported: imported.length, skipped: 4 - imported.length);
        expect([
          for (final d in ds.imported)
            d.dive.startTime.millisecondsSinceEpoch ~/ 1000 - _petrelStart
        ], imported);
        expectCounts(await run(ds), skipped: 4);
      });
    }

    test('two hidden folders of one second do not hide the next', () async {
      _writeDive(repoDir, _petrelDive);
      _writeDive(repoDir, '2026/04/04-Sat-13=31=05', diveFiles: ['Dive-1']);
      _writeDive(repoDir, '2026/04/02-Trip/04-Sat-13=31=05',
          diveFiles: ['Dive-2']);
      _writeDive(repoDir, '2026/04/04-Sat-13=31=55', diveFiles: ['Dive-3']);
      final ds = _KeepingDataSource()..stored.add(_storedKey(_petrelStart));
      expectCounts(await run(ds), imported: 1, skipped: 3);
      expect(ds.imported.single.dive.dcDiveNumber, 3);
      expectCounts(await run(ds), skipped: 4);
    });

    test('a folder hidden within the window hides its other recordings in its '
        'own second only', () async {
      _writeDive(repoDir, '2026/04/02-Trip/04-Sat-13=30=15', recordings: {
        'Divecomputer': _recording('a'),
        'Divecomputer-001': _recording('b'),
      });
      for (final (name, imported) in [
        ('04-Sat-13=30=15', 0),
        ('04-Sat-13=30=16', 1),
      ]) {
        _writeDive(repoDir, '2026/04/$name',
            diveFiles: ['Dive-706'],
            recordings: {'Divecomputer': _recording('b')});
        final ds = _KeepingDataSource()
          ..stored.add(_storedKey(_petrelStart - 30, serial: 0xa));
        expectCounts(await run(ds),
            imported: imported, skipped: 2 - imported);
        expectCounts(await run(ds), skipped: 2);
        Directory(p.join(repoDir.path, '2026/04/$name'))
            .deleteSync(recursive: true);
      }
    });

    for (final (what, stored) in [
      ('by id', _storedKey(_petrelStart + 500,
          id: generateDiveId(0xa, 705, _petrelStart), serial: 7)),
      ('at the same second', _storedKey(_petrelStart, serial: 0xa)),
    ]) {
      test('a folder stored $what hides its other recordings 40 s later',
          () async {
        _writeDive(repoDir, _petrelDive, recordings: {
          'Divecomputer': _recording('a'),
          'Divecomputer-001': _recording('b'),
        });
        _writeDive(repoDir, '2026/04/04-Sat-13=30=55',
            recordings: {'Divecomputer': _recording('b')});
        final ds = _FakeBootstrapDataSource()..stored.add(stored);
        expectCounts(await run(ds), skipped: 2);
      });
    }

    test('a folder that a passed one fits at the same second hides its other '
        'recordings 40 s later, unless that one was hidden by a near fit',
        () async {
      for (final nearFirst in [false, true]) {
        _writeDive(repoDir, '2026/04/01-Trip/04-Sat-13=30=15', recordings: {
          'Divecomputer': _recording('a'),
          'Divecomputer-001': _recording('b'),
        });
        _writeDive(repoDir, '2026/04/02-Trip/04-Sat-13=30=15', recordings: {
          'Divecomputer': _recording('b'),
          'Divecomputer-001': _recording('c'),
        });
        _writeDive(repoDir, '2026/04/04-Sat-13=30=55',
            recordings: {'Divecomputer': _recording('c')});
        final ds = _KeepingDataSource()
          ..stored.addAll([
            if (nearFirst) _storedKey(_petrelStart - 30, serial: 0xa),
          ]);
        expectCounts(await run(ds), imported: 1, skipped: 2);
        expect(ds.imported.single.dive.dcSerial, nearFirst ? 0xc : 0xa);
        expectCounts(await run(ds), skipped: 3);
      }
    });

    test('a dive that failed to import hides no other folder', () async {
      _writeDive(repoDir, _petrelDive);
      _writeDive(repoDir, '2026/04/04-Sat-13=30=45');
      final ds = _OutcomeDataSource(ImportOutcome.rejected);
      expectCounts(await run(ds), unmappable: 2);
      expect(ds.importCalls, 2);
    });

    test('a dive found stored by the import hides the folders it fits',
        () async {
      _writeDive(repoDir, _petrelDive);
      _writeDive(repoDir, '2026/04/04-Sat-13=30=45');
      final ds = _AlwaysExistingDataSource();
      expectCounts(await run(ds), skipped: 2);
      expect(ds.importCalls, 1);
    });

    for (final (what, from, first, second) in [
      ('Serial', 'keyvalue "Serial" "b89641e4"\n', 'keyvalue "Serial" "12"\n',
          'keyvalue "Serial" "1a"\n'),
      ('model', 'model "Shearwater Petrel 3"\n', 'model "Suunto Ocean"\n',
          'model "Shearwater Petrel 3"\n'),
    ]) {
      test('a recording with two $what lines, shifted 30 s in Subsurface, is '
          'not imported again', () async {
        final dc = _petrelFile(_petrelDc);
        expect(dc, contains(from));
        _writeDive(repoDir, _petrelDive,
            recordings: {'Divecomputer': dc.replaceFirst(from, '$first$second')});
        final ds = _KeepingDataSource();
        expectCounts(await run(ds), imported: 1);
        Directory(p.join(repoDir.path, _petrelDive))
            .renameSync(p.join(repoDir.path, '2026/04/04-Sat-13=30=45'));
        expectCounts(await run(ds), skipped: 1);
      });
    }

    test('Pictures and unknown folders are passed over', () async {
      _writeDive(repoDir, '2026/04/02-Zeeland/04-Sat-13=30=15');
      for (final path in [
        '2026/04/Pictures',
        '2026/04/Zeeland/04-Sat-13=30=16', // a trip needs its day
        '2026/04/02-Zeeland/Pictures',
        '2026/04/02-Zeeland/04-Sat-13=30=15/Pictures',
        '2026/04/02-Zeeland/2/04-Sat-13=30=17',
        '2026/04/31-Fri-13=30=15', // no such day
        '2026/04/04-Sat-25=30=15',
        '2026/4/04-Sat-13=30=18',
        'x026/04/04-Sat-13=30=19',
      ]) {
        _writeDive(repoDir, path);
      }
      final ds = _FakeBootstrapDataSource();
      expectCounts(await run(ds), imported: 1);
    });

    test('symbolic links are not followed', () async {
      final outside = _tempDir('outside');
      _writeDive(outside, '2025/04/04-Fri-13=30=15');
      _writeDive(outside, '2025/04/02-Zeeland/05-Sat-13=30=15');
      _writeDive(outside, '04-Trip/03-Fri-13=30=15');
      void link(String at, String to) =>
          Link(p.join(repoDir.path, at)).createSync(p.join(outside.path, to));
      Directory(p.join(repoDir.path, '2026/03/02-Zeeland'))
          .createSync(recursive: true);
      link('2025', '2025');
      link('2026/04', '2025/04');
      link('2026/03/04-Wed-13=30=15', '2025/04/04-Fri-13=30=15');
      link('2026/03/04-Trip', '04-Trip');
      link('2026/03/02-Zeeland/04-Wed-13=30=15', '2025/04/04-Fri-13=30=15');
      _writeDive(repoDir, _petrelDive.replaceFirst('/04/', '/05/'),
          diveFiles: ['Dive-1']);
      link('2026/05/04-Sat-13=30=15/Dive-705',
          '2025/04/04-Fri-13=30=15/Dive-705');
      link('2026/05/04-Sat-13=30=15/Divecomputer-001',
          '2025/04/04-Fri-13=30=15/Divecomputer');
      final ds = _FakeBootstrapDataSource();
      expectCounts(await run(ds), imported: 1);
      expect(ds.imported.single.dive.dcDiveNumber, 1);
    }, skip: Platform.isWindows);

    test('dives are taken oldest first, trips or not', () async {
      _writeDive(repoDir, '2026/01/09-Fri-10=00=00', diveFiles: ['Dive-3']);
      _writeDive(repoDir, '2025/12/28-Egypt/2026-01-02-Fri-09=00=00',
          diveFiles: ['Dive-2']);
      _writeDive(repoDir, '2025/12/30-Tue-10=00=00', diveFiles: ['Dive']);
      final events = await _makeImporter(
        credentials: _FakeCredentials(),
        cloneRoot: cloneRoot,
        dataSource: _FakeBootstrapDataSource(),
      ).import().toList();
      expect(events.whereType<WalkingRepo>().single.totalCandidateDives, 3);
      expect([
        for (final e in events.whereType<ImportingDive>())
          (e.index, e.total, e.diveLabel)
      ], [
        (1, 3, 'Dive #0'),
        (2, 3, 'Dive #2'),
        (3, 3, 'Dive #3'),
      ]);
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
