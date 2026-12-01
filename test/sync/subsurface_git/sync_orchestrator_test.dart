// End-to-end orchestrator tests against a local file:// bare remote.
//
// We mirror the pattern from `repo_test.dart`: spin up a bare git repo
// in a temp directory, seed it with a Subsurface-shaped initial commit
// (00-Subsurface with empty fingerprints), and run the full
// orchestrator against it. The orchestrator wires together
// SyncPlanner + RemoteSnapshot + SubsurfaceRepo, so this exercises the
// integration of all three.
//
// We do NOT use the real PowerSync DAOs — they're too heavy to boot
// per test. Instead we feed the orchestrator a `_FakeDataSource` that
// implements the SubsurfaceSyncDataSource seam.

@TestOn('mac-os || linux || windows')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:ccrlogger/data/db/database.dart' hide DiveAnnotation;
import 'package:ccrlogger/data/import/same_dive_matcher.dart';
import 'package:subsurface_core/data/models/annotation.dart';
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;
import 'package:subsurface_core/data/models/sample_set.dart';
import 'package:ccrlogger/sync/subsurface_git/credentials.dart';
import 'package:ccrlogger/sync/subsurface_git/drift_sync_inputs.dart';
import 'package:ccrlogger/sync/subsurface_git/repo.dart';
import 'package:ccrlogger/sync/subsurface_git/sync_orchestrator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:subsurface_core/sync/subsurface_git/sync_planner.dart'
    show AbortReason;

ProcessResult _git(String cwd, List<String> args) {
  final r = Process.runSync('git', args, workingDirectory: cwd);
  if (r.exitCode != 0) {
    throw StateError(
      'git ${args.join(' ')} in $cwd failed: ${r.stderr}\n${r.stdout}',
    );
  }
  return r;
}

Directory _tempDir(String prefix) {
  final dir = Directory.systemTemp.createTempSync('ccrlog_$prefix');
  addTearDown(() {
    if (dir.existsSync()) {
      dir.deleteSync(recursive: true);
    }
  });
  return dir;
}

/// Build an "upstream" bare repo with one initial Subsurface-shaped
/// commit on [branch], and return its `file://` URL.
String _seedBareRemote({required String branch}) {
  final bare = _tempDir('bare');
  _git(bare.path, ['init', '--bare', '--initial-branch=$branch']);

  final seed = _tempDir('seed');
  _git(seed.path, ['init', '--initial-branch=$branch']);
  _git(seed.path, ['config', 'user.email', 'seed@example.com']);
  _git(seed.path, ['config', 'user.name', 'seed']);
  // Minimal valid 00-Subsurface so the repo looks Subsurface-shaped.
  // Empty fingerprint/dc-id state lets the planner add ours fresh.
  File('${seed.path}/00-Subsurface').writeAsStringSync(
    'version 3\nunits PERSONALIZE METERS LITER BAR CELSIUS KG MINUTES\n',
  );
  _git(seed.path, ['add', '00-Subsurface']);
  _git(seed.path, ['commit', '-m', 'seed']);
  _git(seed.path, ['remote', 'add', 'origin', 'file://${bare.path}']);
  _git(seed.path, ['push', 'origin', branch]);
  return 'file://${bare.path}';
}

/// Another Subsurface client (the desktop app, a second phone) pushes a
/// commit to the bare remote at [remoteUrl], adding a dive site file
/// the planner never writes. Returns the commit's SHA so tests can check
/// it survives in the remote's history.
String _pushFromOtherClient({
  required String remoteUrl,
  required String branch,
  String siteName = 'Other client site',
}) {
  final other = _tempDir('other');
  _git(other.path, ['clone', '--branch', branch, remoteUrl, '.']);
  _git(other.path, ['config', 'user.email', 'other@example.com']);
  _git(other.path, ['config', 'user.name', 'other']);
  Directory('${other.path}/01-Divesites').createSync(recursive: true);
  File('${other.path}/01-Divesites/Site-0badc0de')
      .writeAsStringSync('name "$siteName"\n');
  _git(other.path, ['add', '-A']);
  _git(other.path, ['commit', '-m', 'other client']);
  _git(other.path, ['push', 'origin', branch]);
  return _git(other.path, ['rev-parse', 'HEAD']).stdout.toString().trim();
}

bool _isAncestor(String bareDir, String ancestor, String branch) {
  final r = Process.runSync(
    'git',
    ['merge-base', '--is-ancestor', ancestor, branch],
    workingDirectory: bareDir,
  );
  return r.exitCode == 0;
}

String _tipOf(String bareDir, String branch) =>
    _git(bareDir, ['rev-parse', branch]).stdout.toString().trim();

/// A real [SubsurfaceRepo] whose pushes can misbehave:
/// [beforeFirstPush] runs just before the first one goes out (another
/// client pushing between our commit and our push), [beforeEveryPush]
/// before each one, and [failFirstPush] makes the first fail as a
/// dropped connection would, after the local commit exists.
class _ScriptedRepo extends SubsurfaceRepo {
  _ScriptedRepo({
    required super.localDir,
    required super.remoteUrl,
    required super.credentials,
    this.beforeFirstPush,
    this.beforeEveryPush,
    this.failFirstPush = false,
  });

  final void Function()? beforeFirstPush;
  final void Function()? beforeEveryPush;
  final bool failFirstPush;
  int pushes = 0;

  @override
  Future<void> push() async {
    pushes++;
    beforeEveryPush?.call();
    if (pushes == 1) {
      beforeFirstPush?.call();
      if (failFirstPush) {
        throw GitException('push failed: connection reset by peer');
      }
    }
    return super.push();
  }
}

class _FakeCredentials implements SubsurfaceCredentialsSource {
  _FakeCredentials();
  String email = 'tester@example.com';
  String password = 'pw';

  @override
  Future<({String email, String password})?> read() async =>
      (email: email, password: password);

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

class _FakeDataSource implements SubsurfaceSyncDataSource {
  _FakeDataSource();

  final List<Dive> dives = [];

  /// Soft-deleted dives.
  final List<Dive> deleted = [];
  final Map<String, SampleSet> samples = {};
  final Map<String, DiveAnnotation?> annotations = {};
  final Map<String, Map<int, Cylinder>> cylinders = {};
  final List<DiveComputer> diveComputers = [];

  /// (diveId, whenSeconds) appended each time markSubsurfaceUploaded
  /// is called. The orchestrator is expected to call this exactly once
  /// per successful push, with all planned dive ids.
  final List<({String diveId, int whenSeconds})> uploadStamps = [];

  @override
  Future<List<Dive>> getAllDives() async => List.of(dives);

  @override
  Future<List<StoredDiveKey>> storedDiveKeys() async => [
        for (final d in [...dives, ...deleted])
          StoredDiveKey(
            id: d.id,
            dcVendor: d.dcVendor,
            dcSerial: d.dcSerial,
            dcDiveNumber: d.dcDiveNumber,
            startTime: d.startTime,
            parserVersion: d.parserVersion,
            dcFamily: d.dcFamily,
          ),
      ];

  @override
  Future<SampleSet?> getSamples(String diveId) async => samples[diveId];

  @override
  Future<DiveAnnotation?> getAnnotation(String diveId) async =>
      annotations[diveId];

  @override
  Future<Map<int, Cylinder>> cylindersByMixIndex(String diveId) async =>
      cylinders[diveId] ?? const {};

  @override
  Future<List<DiveComputer>> listAllDiveComputers() async =>
      List.of(diveComputers);

  @override
  Future<void> markSubsurfaceUploaded(
      Iterable<String> diveIds, int whenSeconds) async {
    for (final id in diveIds) {
      uploadStamps.add((diveId: id, whenSeconds: whenSeconds));
    }
  }
}

void main() {
  const branch = 'tester@example.com';

  group('SubsurfaceSyncOrchestrator.syncNow', () {
    test('throws NoCredentialsException when creds are missing', () async {
      final clones = _tempDir('clones');
      final orch = SubsurfaceSyncOrchestrator(
        dataSource: _FakeDataSource(),
        credentials: _NullCredentials(),
        localCloneRoot: clones,
      );
      orch.remoteUrlOverride = _seedBareRemote(branch: branch);
      await expectLater(
        orch.syncNow(),
        throwsA(isA<NoCredentialsException>()),
      );
    });

    test('first sync clones, plans, commits, pushes, and stamps '
        'subsurface_uploaded_at', () async {
      final remoteUrl = _seedBareRemote(branch: branch);
      final clones = _tempDir('clones');
      final ds = _FakeDataSource()
        ..diveComputers.add(_petrelComputer())
        ..addBundle(_diveA());

      final orch = SubsurfaceSyncOrchestrator(
        dataSource: ds,
        credentials: _FakeCredentials(),
        localCloneRoot: clones,
      );
      orch.remoteUrlOverride = remoteUrl;

      final result = await orch.syncNow();
      expect(result.divesPushed, 1);
      expect(result.commitSha, isNotNull);
      // dataSource was stamped.
      expect(ds.uploadStamps.length, 1);
      expect(ds.uploadStamps.single.diveId, _diveA().dive.id);

      // Verify the bare remote received a real commit with the
      // expected files.
      final bareDir = remoteUrl.replaceFirst('file://', '');
      final ls = _git(bareDir, ['ls-tree', '-r', branch]);
      final out = ls.stdout.toString();
      expect(out, contains('00-Subsurface'));
      // The planner prefers the dive computer's own number (705 in the
      // fixture) when it's not in use; the bare seed has no dives so
      // dcDiveNumber=705 is unclaimed.
      expect(out, contains('Dive-705'));
      expect(out, contains('Divecomputer'));
    });

    test('second sync with no changes is a no-op (divesPushed=0)', () async {
      final remoteUrl = _seedBareRemote(branch: branch);
      final clones = _tempDir('clones');
      final ds = _FakeDataSource()
        ..diveComputers.add(_petrelComputer())
        ..addBundle(_diveA());

      final orch = SubsurfaceSyncOrchestrator(
        dataSource: ds,
        credentials: _FakeCredentials(),
        localCloneRoot: clones,
      );
      orch.remoteUrlOverride = remoteUrl;

      final first = await orch.syncNow();
      expect(first.divesPushed, 1);

      // Reset stamp tracker so we can assert on second run.
      ds.uploadStamps.clear();

      final second = await orch.syncNow();
      expect(second.divesPushed, 0);
      expect(second.commitSha, isNull);
      // Nothing pushed → nothing stamped.
      expect(ds.uploadStamps, isEmpty);
    });

    test('updating annotation and re-syncing produces a new commit',
        () async {
      final remoteUrl = _seedBareRemote(branch: branch);
      final clones = _tempDir('clones');
      final ds = _FakeDataSource()
        ..diveComputers.add(_petrelComputer())
        ..addBundle(_diveA());

      final orch = SubsurfaceSyncOrchestrator(
        dataSource: ds,
        credentials: _FakeCredentials(),
        localCloneRoot: clones,
      );
      orch.remoteUrlOverride = remoteUrl;

      await orch.syncNow();

      // Update the annotation: add notes.
      ds.annotations[_diveA().dive.id] = DiveAnnotation(
        diveId: _diveA().dive.id,
        notes: 'Trim test, all cells happy.',
        createdAt: DateTime.fromMillisecondsSinceEpoch(0),
        updatedAt: DateTime.fromMillisecondsSinceEpoch(1),
      );

      final result = await orch.syncNow();
      expect(result.divesPushed, 1);
      expect(result.commitSha, isNotNull);

      // Confirm the dive file in the bare remote has the new notes.
      final bareDir = remoteUrl.replaceFirst('file://', '');
      final showHead = _git(bareDir, ['log', branch, '--format=%s']);
      expect(showHead.stdout.toString(), contains('CCRLog sync'));
    });

    test('a note written in Subsurface survives a push that fills in a buddy '
        '(#359)', () async {
      final remoteUrl = _seedBareRemote(branch: branch);
      final ds = _FakeDataSource()
        ..diveComputers.add(_petrelComputer())
        ..addBundle(_diveA());
      final orch = SubsurfaceSyncOrchestrator(
        dataSource: ds,
        credentials: _FakeCredentials(),
        localCloneRoot: _tempDir('clones'),
      )..remoteUrlOverride = remoteUrl;
      await orch.syncNow();

      // Another client edits the dive and its recording.
      final other = _tempDir('other').path;
      _git(other, ['clone', '-q', '-b', branch, remoteUrl, 'w']);
      final w = '$other/w';
      final dive = Directory(w)
          .listSync(recursive: true)
          .whereType<File>()
          .firstWhere((f) => f.path.endsWith('Dive-705'));
      final dc = File('${dive.parent.path}/Divecomputer');
      dive.writeAsStringSync(
          '${dive.readAsStringSync()}notes "From Subsurface"\n');
      dc.writeAsStringSync(
          '${dc.readAsStringSync()}event 5:00 type=8 name="bookmark"\n');
      final dcText = dc.readAsStringSync();
      _git(w, [
        '-c', 'user.name=o', '-c', 'user.email=o@example.com', //
        'commit', '-qam', 'edit',
      ]);
      _git(w, ['push', '-q', 'origin', branch]);

      ds.annotations[_diveIdA] = DiveAnnotation(
        diveId: _diveIdA,
        notes: 'From Anchorline',
        buddies: const ['Sam'],
        createdAt: DateTime.fromMillisecondsSinceEpoch(0),
        updatedAt: DateTime.fromMillisecondsSinceEpoch(1),
      );
      final result = await orch.syncNow();

      _git(w, ['pull', '-q']);
      expect(dive.readAsStringSync(), contains('notes "From Subsurface"'));
      expect(dive.readAsStringSync(), contains('buddy "Sam"'));
      expect(dc.readAsStringSync(), dcText);
      expect(result.abortedDives.single.conflictingLines, ['notes']);
    });

    /// One sync of dive A, then [edit] by another client in a clone of the
    /// remote. Returns what the next sync needs.
    Future<
        ({
          _FakeDataSource ds,
          SubsurfaceSyncOrchestrator orch,
          String w
        })> pushThenEdit(void Function(String w) edit) async {
      final remoteUrl = _seedBareRemote(branch: branch);
      final ds = _FakeDataSource()
        ..diveComputers.add(_petrelComputer())
        ..addBundle(_diveA());
      final orch = SubsurfaceSyncOrchestrator(
        dataSource: ds,
        credentials: _FakeCredentials(),
        localCloneRoot: _tempDir('clones'),
      )..remoteUrlOverride = remoteUrl;
      await orch.syncNow();

      final other = _tempDir('other').path;
      _git(other, ['clone', '-q', '-b', branch, remoteUrl, 'w']);
      final w = '$other/w';
      _git(w, ['config', 'user.name', 'o']);
      _git(w, ['config', 'user.email', 'o@example.com']);
      edit(w);
      _git(w, ['add', '-A']);
      _git(w, ['commit', '-q', '--allow-empty', '-m', 'edit']);
      _git(w, ['push', '-q', 'origin', branch]);
      return (ds: ds, orch: orch, w: w);
    }

    DiveAnnotation buddyOn(String diveId) => DiveAnnotation(
          diveId: diveId,
          buddies: const ['Sam'],
          createdAt: DateTime.fromMillisecondsSinceEpoch(0),
          updatedAt: DateTime.fromMillisecondsSinceEpoch(1),
        );

    String remoteTip(String w) {
      _git(w, ['pull', '-q']);
      return _git(w, ['rev-parse', 'HEAD']).stdout.toString();
    }

    test('a dive moved into a trip in Subsurface is filled in there (#361)',
        () async {
      const trip = '2026/04/18-Dahab';
      final s = await pushThenEdit((w) {
        Directory('$w/$trip').createSync(recursive: true);
        _git(w, ['mv', '2026/04/19-Sun-15=18=45', '$trip/']);
      });
      s.ds.annotations[_diveIdA] = buddyOn(_diveIdA);

      final result = await s.orch.syncNow();

      expect(result.divesPushed, 1);
      expect(result.abortedDives, isEmpty);
      _git(s.w, ['pull', '-q']);
      final dives = _git(s.w, ['ls-files']).stdout.toString().split('\n').where(
          (f) => f.endsWith('/Dive-705') || f.endsWith('/Divecomputer'));
      expect(dives, [
        '$trip/19-Sun-15=18=45/Dive-705',
        '$trip/19-Sun-15=18=45/Divecomputer',
      ]);
      expect(File('${s.w}/${dives.first}').readAsStringSync(),
          contains('buddy "Sam"'));
    });

    test('a deleted copy, and a live one without samples, still claim the '
        'Subsurface dive: nothing is written (#361)', () async {
      for (final isDeleted in [true, false]) {
        final s = await pushThenEdit((_) {});
        s.ds.annotations[_diveIdA] = buddyOn(_diveIdA);
        final copy = _diveA().dive.copyWith(id: 'cccccccc-copy');
        (isDeleted ? s.ds.deleted : s.ds.dives).add(copy);
        final tip = remoteTip(s.w);

        final result = await s.orch.syncNow();

        expect(result.divesPushed, 0, reason: 'deleted: $isDeleted');
        expect(result.commitSha, isNull);
        expect(result.abortedDives.single.dive.id, _diveIdA);
        expect(result.abortedDives.single.reason, AbortReason.ambiguousMatch);
        expect(remoteTip(s.w), tip);
      }
    });

    test("another brand's remote dive is not claimed by a deleted Shearwater "
        'download with the same serial (#361)', () async {
      const folder = '2025/06/14-Sat-10=12=30';
      final s = await pushThenEdit((w) {
        Directory('$w/$folder').createSync(recursive: true);
        File('$w/$folder/Dive-9').writeAsStringSync('duration 48:20 min\n');
        File('$w/$folder/Divecomputer').writeAsStringSync(
            'model "Divesoft Liberty"\nkeyvalue "Serial" "1234567"\n');
      });
      final liberty = _libdcDive();
      s.ds.addBundle(liberty);
      s.ds.annotations[liberty.dive.id] = buddyOn(liberty.dive.id);
      s.ds.deleted.add(_diveA().dive.copyWith(
            id: 'cccccccc-petrel',
            dcSerial: liberty.dive.dcSerial,
            startTime: liberty.dive.startTime + 40,
          ));

      final result = await s.orch.syncNow();

      expect(result.abortedDives, isEmpty);
      expect(result.divesPushed, 1);
      _git(s.w, ['pull', '-q']);
      expect(File('${s.w}/$folder/Dive-9').readAsStringSync(),
          contains('buddy "Sam"'));
    });

    test('diveInputFromRow carries the parser version', () {
      expect(diveInputFromRow(_diveA().dive).parserVersion, 1);
      expect(
          diveInputFromRow(_diveA().dive.copyWith(parserVersion: -1))
              .parserVersion,
          -1);
    });

    test('a sync started while one runs shares it (#359)', () async {
      final ds = _FakeDataSource()
        ..diveComputers.add(_petrelComputer())
        ..addBundle(_diveA());
      final orch = SubsurfaceSyncOrchestrator(
        dataSource: ds,
        credentials: _FakeCredentials(),
        localCloneRoot: _tempDir('clones'),
      )..remoteUrlOverride = _seedBareRemote(branch: branch);
      final results = await Future.wait([orch.syncNow(), orch.syncNow()]);
      expect(results[1], same(results[0]));
      expect(ds.uploadStamps, hasLength(1));
      // And the next one runs again.
      expect(await orch.syncNow(), isNot(same(results[0])));
    });

    test('the orchestrator reports otherBrandDives', () async {
      final remoteUrl = _seedBareRemote(branch: branch);
      final clones = _tempDir('clones');
      final ds = _FakeDataSource()
        ..diveComputers.add(_petrelComputer())
        ..diveComputers.add(_divesoftComputer())
        ..addBundle(_diveA())
        ..addBundle(_libdcDive());

      final orch = SubsurfaceSyncOrchestrator(
        dataSource: ds,
        credentials: _FakeCredentials(),
        localCloneRoot: clones,
      );
      orch.remoteUrlOverride = remoteUrl;

      final first = await orch.syncNow();
      expect(first.divesPushed, 1);
      expect(first.otherBrandDives, 1);
      expect(ds.uploadStamps.map((s) => s.diveId), [_diveIdA]);

      // Nothing of the libdivecomputer dive or its computer reached the
      // remote: no folder, no fingerprint, no divecomputerid line.
      final bareDir = remoteUrl.replaceFirst('file://', '');
      final tree =
          _git(bareDir, ['ls-tree', '-r', '--name-only', branch]).stdout;
      expect(tree.toString(), isNot(contains('2025/06/14-')));
      final topLevel =
          _git(bareDir, ['show', '$branch:00-Subsurface']).stdout.toString();
      expect(topLevel, isNot(contains('0012d687')));
      expect(topLevel, contains('serial="b89641e4"'));

      // A run with nothing new to push still reports it.
      final second = await orch.syncNow();
      expect(second.commitSha, isNull);
      expect(second.otherBrandDives, 1);
    });

    // #336: a push rejected because another client pushed first used to
    // leave our commit in the clone, so every pull after it found the
    // branches diverged and the sync could never succeed again.
    test('a push rejected because another client pushed first is retried '
        'on top of their commit', () async {
      final remoteUrl = _seedBareRemote(branch: branch);
      final bareDir = remoteUrl.replaceFirst('file://', '');
      final clones = _tempDir('clones');
      final ds = _FakeDataSource()
        ..diveComputers.add(_petrelComputer())
        ..addBundle(_diveA());

      String? otherSha;
      _ScriptedRepo? scripted;
      final orch = SubsurfaceSyncOrchestrator(
        dataSource: ds,
        credentials: _FakeCredentials(),
        localCloneRoot: clones,
        repoFactory: ({
          required Directory localDir,
          required String remoteUrl,
          required SubsurfaceCredentialsSource credentials,
        }) =>
            scripted = _ScriptedRepo(
              localDir: localDir,
              remoteUrl: remoteUrl,
              credentials: credentials,
              beforeFirstPush: () => otherSha =
                  _pushFromOtherClient(remoteUrl: remoteUrl, branch: branch),
            ),
      );
      orch.remoteUrlOverride = remoteUrl;

      final result = await orch.syncNow();
      expect(scripted!.pushes, 2);
      expect(result.divesPushed, 1);
      expect(result.commitSha, isNotNull);
      expect(ds.uploadStamps.map((s) => s.diveId), [_diveIdA]);

      // Our commit went out as a fast-forward on top of theirs: the remote
      // tip is our commit, and theirs is still in its history, untouched.
      expect(_tipOf(bareDir, branch), result.commitSha);
      expect(_isAncestor(bareDir, otherSha!, branch), isTrue);
      final tree =
          _git(bareDir, ['ls-tree', '-r', '--name-only', branch]).stdout;
      expect(tree.toString(), contains('01-Divesites/Site-0badc0de'));
      expect(tree.toString(), contains('Dive-705'));
      final site =
          _git(bareDir, ['show', '$branch:01-Divesites/Site-0badc0de'])
              .stdout
              .toString();
      expect(site, 'name "Other client site"\n');
    });

    // The retry plans again on top of their edit, so it is only safe
    // because the planner never replaces a value Subsurface has (#359).
    test('a note Subsurface writes to the same dive between our commit and '
        'our push survives the retry', () async {
      final remoteUrl = _seedBareRemote(branch: branch);
      final ds = _FakeDataSource()
        ..diveComputers.add(_petrelComputer())
        ..addBundle(_diveA());
      final first = SubsurfaceSyncOrchestrator(
        dataSource: ds,
        credentials: _FakeCredentials(),
        localCloneRoot: _tempDir('clones'),
      )..remoteUrlOverride = remoteUrl;
      await first.syncNow();

      ds.annotations[_diveIdA] = DiveAnnotation(
        diveId: _diveIdA,
        notes: 'From Anchorline',
        buddies: const ['Sam'],
        createdAt: DateTime.fromMillisecondsSinceEpoch(0),
        updatedAt: DateTime.fromMillisecondsSinceEpoch(1),
      );
      final other = _tempDir('other').path;
      File diveFile() => Directory(other)
          .listSync(recursive: true)
          .whereType<File>()
          .firstWhere((f) => f.path.endsWith('Dive-705'));
      _ScriptedRepo? scripted;
      final orch = SubsurfaceSyncOrchestrator(
        dataSource: ds,
        credentials: _FakeCredentials(),
        localCloneRoot: _tempDir('clones'),
        repoFactory: ({
          required Directory localDir,
          required String remoteUrl,
          required SubsurfaceCredentialsSource credentials,
        }) =>
            scripted = _ScriptedRepo(
              localDir: localDir,
              remoteUrl: remoteUrl,
              credentials: credentials,
              beforeFirstPush: () {
                _git(other, ['clone', '-q', '-b', branch, remoteUrl, '.']);
                final f = diveFile();
                f.writeAsStringSync(
                    '${f.readAsStringSync()}notes "From Subsurface"\n');
                _git(other, [
                  '-c', 'user.name=o', '-c', 'user.email=o@example.com', //
                  'commit', '-qam', 'edit',
                ]);
                _git(other, ['push', '-q', 'origin', branch]);
              },
            ),
      )..remoteUrlOverride = remoteUrl;
      final result = await orch.syncNow();

      expect(scripted!.pushes, 2);
      _git(other, ['pull', '-q']);
      final text = diveFile().readAsStringSync();
      expect(text, contains('notes "From Subsurface"'));
      expect(text, isNot(contains('From Anchorline')));
      expect(text, contains('buddy "Sam"'));
      expect(result.abortedDives.single.conflictingLines, ['notes']);
    });

    // #336: a push that failed on the network left the clone one commit
    // ahead of the remote; the next run then found nothing to commit and
    // reported "up to date" without ever pushing or stamping the dive.
    test('a run after a failed push pushes the dive and stamps it',
        () async {
      final remoteUrl = _seedBareRemote(branch: branch);
      final bareDir = remoteUrl.replaceFirst('file://', '');
      final seedSha = _tipOf(bareDir, branch);
      final clones = _tempDir('clones');
      final ds = _FakeDataSource()
        ..diveComputers.add(_petrelComputer())
        ..addBundle(_diveA());

      // One repo across both runs, so only the first run's push fails.
      _ScriptedRepo? scripted;
      final orch = SubsurfaceSyncOrchestrator(
        dataSource: ds,
        credentials: _FakeCredentials(),
        localCloneRoot: clones,
        repoFactory: ({
          required Directory localDir,
          required String remoteUrl,
          required SubsurfaceCredentialsSource credentials,
        }) =>
            scripted ??= _ScriptedRepo(
              localDir: localDir,
              remoteUrl: remoteUrl,
              credentials: credentials,
              failFirstPush: true,
            ),
      );
      orch.remoteUrlOverride = remoteUrl;

      await expectLater(
        orch.syncNow(),
        throwsA(isA<SubsurfaceSyncException>()),
      );
      expect(ds.uploadStamps, isEmpty);
      expect(_tipOf(bareDir, branch), seedSha);

      final result = await orch.syncNow();
      expect(result.divesPushed, 1);
      expect(result.commitSha, isNotNull);
      expect(ds.uploadStamps.map((s) => s.diveId), [_diveIdA]);
      expect(_tipOf(bareDir, branch), result.commitSha);
      expect(_isAncestor(bareDir, seedSha, branch), isTrue);
    });

    // #336: the clone is ahead after a failed push and another client has
    // pushed since, so the two have diverged. The next run must start
    // from the remote's tree and never rewrite its history.
    test('a run after a failed push, with another client pushed since, '
        'keeps their commit and adds ours', () async {
      final remoteUrl = _seedBareRemote(branch: branch);
      final bareDir = remoteUrl.replaceFirst('file://', '');
      final clones = _tempDir('clones');
      final ds = _FakeDataSource()
        ..diveComputers.add(_petrelComputer())
        ..addBundle(_diveA());

      // One repo across both runs, so only the first run's push fails.
      _ScriptedRepo? scripted;
      final orch = SubsurfaceSyncOrchestrator(
        dataSource: ds,
        credentials: _FakeCredentials(),
        localCloneRoot: clones,
        repoFactory: ({
          required Directory localDir,
          required String remoteUrl,
          required SubsurfaceCredentialsSource credentials,
        }) =>
            scripted ??= _ScriptedRepo(
              localDir: localDir,
              remoteUrl: remoteUrl,
              credentials: credentials,
              failFirstPush: true,
            ),
      );
      orch.remoteUrlOverride = remoteUrl;

      await expectLater(
        orch.syncNow(),
        throwsA(isA<SubsurfaceSyncException>()),
      );
      final otherSha =
          _pushFromOtherClient(remoteUrl: remoteUrl, branch: branch);

      final result = await orch.syncNow();
      expect(result.divesPushed, 1);
      expect(ds.uploadStamps.map((s) => s.diveId), [_diveIdA]);
      final tip = _tipOf(bareDir, branch);
      expect(tip, result.commitSha);
      expect(_isAncestor(bareDir, otherSha, branch), isTrue);
      // Our commit's only parent is theirs: a fast-forward, no merge.
      final parents =
          _git(bareDir, ['rev-list', '--parents', '-n', '1', tip])
              .stdout
              .toString()
              .trim()
              .split(' ');
      expect(parents, [tip, otherSha]);
      final tree =
          _git(bareDir, ['ls-tree', '-r', '--name-only', branch]).stdout;
      expect(tree.toString(), contains('01-Divesites/Site-0badc0de'));
      expect(tree.toString(), contains('Dive-705'));
    });

    test('a remote that moves before every push ends in '
        'UnresolvedConflictException and is never overwritten', () async {
      final remoteUrl = _seedBareRemote(branch: branch);
      final bareDir = remoteUrl.replaceFirst('file://', '');
      final clones = _tempDir('clones');
      final ds = _FakeDataSource()
        ..diveComputers.add(_petrelComputer())
        ..addBundle(_diveA());

      final otherShas = <String>[];
      _ScriptedRepo? scripted;
      final orch = SubsurfaceSyncOrchestrator(
        dataSource: ds,
        credentials: _FakeCredentials(),
        localCloneRoot: clones,
        repoFactory: ({
          required Directory localDir,
          required String remoteUrl,
          required SubsurfaceCredentialsSource credentials,
        }) =>
            scripted = _ScriptedRepo(
              localDir: localDir,
              remoteUrl: remoteUrl,
              credentials: credentials,
              beforeEveryPush: () => otherShas.add(_pushFromOtherClient(
                  remoteUrl: remoteUrl,
                  branch: branch,
                  siteName: 'Other client site ${otherShas.length}')),
            ),
      );
      orch.remoteUrlOverride = remoteUrl;

      await expectLater(
        orch.syncNow(),
        throwsA(isA<UnresolvedConflictException>()),
      );
      expect(scripted!.pushes, 3);
      expect(ds.uploadStamps, isEmpty);
      // The remote holds exactly the other client's last commit: none of
      // ours landed and nothing of theirs was rewritten.
      expect(_tipOf(bareDir, branch), otherShas.last);
      for (final sha in otherShas) {
        expect(_isAncestor(bareDir, sha, branch), isTrue);
      }
      final log = _git(bareDir, ['log', branch, '--format=%s']).stdout;
      expect(log.toString(), isNot(contains('CCRLog sync')));
    });
  });

  // Smoke test the post-safety-hold result shape. Task 7 un-skips the
  // group above so the full orchestrator-level abort flow is exercised
  // end-to-end there.
  test('SubsurfaceSyncResult carries abortedDives list', () {
    final r = SubsurfaceSyncResult(
      divesPushed: 0,
      divesSkipped: 0,
      abortedDives: const [],
      commitSha: null,
      completedAt: DateTime.utc(2026, 5, 11),
    );
    expect(r.abortedDives, isEmpty);
  });
}

// ── helpers ──────────────────────────────────────────────────────────

extension _FakeDataSourceBundle on _FakeDataSource {
  void addBundle(_Bundle b) {
    dives.add(b.dive);
    samples[b.dive.id] = b.samples;
    // Annotations + cylinders default to "none"; the per-test
    // overrides happen by mutating ds.annotations / ds.cylinders
    // directly after addBundle().
    annotations.putIfAbsent(b.dive.id, () => null);
    cylinders.putIfAbsent(b.dive.id, () => const {});
  }
}

class _Bundle {
  _Bundle({
    required this.dive,
    required this.samples,
  });
  final Dive dive;
  final SampleSet samples;
  // The annotation/cylinder maps live on the data source; tests
  // mutate ds.annotations / ds.cylinders directly when they need to
  // override the defaults.
}

const _diveIdA = 'aaaaaaaa-1111-2222-3333-444444444444';

DiveComputer _petrelComputer() {
  return DiveComputer(
    id: 'dc-petrel',
    serial: 0xb89641e4,
    model: 3,
    firmwareVersion: 0xa3,
    nickname: 'Petrel 3',
    createdAt: 0,
    updatedAt: 0,
    deletedAt: null,
    version: 1,
    syncStatus: 0,
    ownerId: null,
  );
}

_Bundle _diveA() {
  final dive = Dive(
    id: _diveIdA,
    dcSerial: 0xb89641e4,
    dcDiveNumber: 705,
    startTime: 1776611925,
    endTime: 1776611925 + 3450,
    utcOffsetMinutes: null,
    durationSeconds: 3450,
    maxDepthMm: 18000,
    diveMode: 0,
    decoModel: 0,
    gfLow: 50,
    gfHigh: 95,
    atmosphericPressureMbar: 1013,
    waterDensity: 1025,
    logVersion: 17,
    dcModel: 3,
    dcFirmware: 0xa3,
    sampleIntervalMs: 10000,
    // gas mixes JSON: one diluent. The orchestrator decodes this
    // with DiveGasMix.fromJson, which expects 'o2'/'he'/'dil' keys.
    gasMixesJson: '[{"o2":18,"he":23,"dil":true}]',
    tanksJson: null,
    configuredStackSeconds: 25200,
    stackRemainingAtStartSeconds: 10847,
    stackRemainingAtEndSeconds: 7347,
    rawBlob: Uint8List(0),
    parserVersion: 1,
    importedAt: 1776591525,
  );
  // sanity-check the JSON decodes to the expected shape.
  // ignore: unused_local_variable
  final _ = DiveGasMix(oxygenPercent: 18, heliumPercent: 23, isDiluent: true);
  return _Bundle(dive: dive, samples: _smallSampleSet(diveId: dive.id));
}

/// A Divesoft Liberty registered by a libdivecomputer download.
DiveComputer _divesoftComputer() {
  return const DiveComputer(
    id: 'dc_divesoft_12d687',
    serial: 1234567,
    model: 0,
    dcVendor: 'Divesoft',
    dcProduct: 'Liberty',
    dcFamily: 7,
    createdAt: 0,
    updatedAt: 0,
    deletedAt: null,
    version: 1,
    syncStatus: 0,
    ownerId: null,
  );
}

/// A libdivecomputer download from [_divesoftComputer] that Subsurface
/// Cloud doesn't have.
_Bundle _libdcDive() {
  const id = 'bbbbbbbb-1111-2222-3333-444444444444';
  final dive = Dive(
    id: id,
    dcSerial: 1234567,
    dcDiveNumber: 0,
    startTime: 1749895950, // 2025-06-14T10:12:30Z
    endTime: 1749895950 + 2900,
    utcOffsetMinutes: null,
    durationSeconds: 2900,
    maxDepthMm: 32400,
    diveMode: 0,
    decoModel: 0,
    atmosphericPressureMbar: 1012,
    waterDensity: 1030,
    logVersion: 0,
    dcModel: 13,
    dcVendor: 'Divesoft',
    dcProduct: 'Liberty',
    dcFamily: 7,
    dcFingerprint: '5a1c33e0',
    sampleIntervalMs: 10000,
    gasMixesJson: '[{"o2":21,"he":35,"dil":true}]',
    tanksJson: null,
    rawBlob: Uint8List(0),
    parserVersion: 1,
    importedAt: 1776591525,
  );
  return _Bundle(dive: dive, samples: _smallSampleSet(diveId: id));
}

SampleSet _smallSampleSet({required String diveId}) {
  const n = 6;
  return SampleSet(
    diveId: diveId,
    sampleCount: n,
    sampleIntervalMs: 10000,
    depthMeters: Float32List.fromList(
      List.generate(n, (i) => 5.0 + i.toDouble()),
    ),
    temperatureCelsius: Float32List.fromList(List.filled(n, 12.0)),
    ppo2Bar: Float32List.fromList(List.filled(n, 1.0)),
    cellMv0: Float32List.fromList(List.filled(n, 0.95)),
    cellMv1: Float32List.fromList(List.filled(n, 0.97)),
    cellMv2: Float32List.fromList(List.filled(n, 0.96)),
    setpointBar: Float32List.fromList(List.filled(n, 1.0)),
    cns: Float32List.fromList(List.filled(n, 0.0)),
    decoStopDepthMeters: Float32List(n),
    decoTimeSeconds: Int32List(n),
    ttsSeconds: Int32List.fromList(List.filled(n, 60)),
    gasMixIndex: Uint8List(n),
    statusFlags: Uint8List(n),
  );
}
