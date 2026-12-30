// Tests for RemoteSnapshot.fromFiles — the pure builder behind Phase D's
// orchestration. We feed it the test/fixtures/subsurface tree, re-keyed
// into the canonical repo layout, and assert that the snapshot extracts
// the right fields from it.

@TestOn('mac-os || linux || windows')
library;

import 'dart:io';

import 'package:subsurface_core/sync/subsurface_git/format/subsurface_format.dart';
import 'package:subsurface_core/sync/subsurface_git/remote_snapshot.dart';
import 'package:subsurface_core/sync/subsurface_git/sync_planner.dart'
    show ExistingRemoteDive;
import 'package:test/test.dart';
import 'package:path/path.dart' as p;

const _fixturesRoot = 'test/fixtures/subsurface';

// The fixtures are organised as
//   <fixtures>/00-Subsurface
//   <fixtures>/sites/Site-*
//   <fixtures>/dives/<YYYY>/<MM>/<DD-Day-...>/{Dive-*, Divecomputer}
// — but a real repo has Site-* under `01-Divesites/` and dives directly
// under `<YYYY>/...`. This re-keys them into that canonical layout, as
// POSIX paths relative to the repo root.
Map<String, String> _fixtureFiles() => {
      '00-Subsurface': File('$_fixturesRoot/00-Subsurface').readAsStringSync(),
      for (final f
          in Directory('$_fixturesRoot/sites').listSync().whereType<File>())
        '01-Divesites/${p.basename(f.path)}': f.readAsStringSync(),
      for (final f in Directory('$_fixturesRoot/dives')
          .listSync(recursive: true)
          .whereType<File>())
        p.posix.joinAll(
                p.split(p.relative(f.path, from: '$_fixturesRoot/dives'))):
            f.readAsStringSync(),
    };

/// The only dive recorded by [serial] that starts at [startTime], or null.
ExistingRemoteDive? _at(RemoteSnapshotData snap, int serial, int startTime) =>
    snap.remoteDives
        .where((d) =>
            d.startTime == startTime &&
            d.recordings.any((r) => r.serial == serial))
        .singleOrNull;

void main() {
  group('RemoteSnapshot.fromFiles', () {
    test('existingMaxDiveNumber matches the highest Dive-NNN seen', () {
      final snap = RemoteSnapshot.fromFiles(_fixtureFiles());
      // Fixture set has Dive-13, Dive-365, Dive-656, Dive-705, Dive-710.
      expect(snap.existingMaxDiveNumber, 710);
    });

    test('remoteDives includes the modern Petrel '
        'entries keyed correctly', () {
      final snap = RemoteSnapshot.fromFiles(_fixtureFiles());

      // 2026/04/04-Sat-13=30=15 → 2026-04-04T13:30:15Z UTC.
      final t1 = DateTime.utc(2026, 04, 04, 13, 30, 15)
              .millisecondsSinceEpoch ~/
          1000;
      expect(
        _at(snap, 0xb89641e4, t1),
        isNotNull,
        reason: 'expected modern Petrel 3 dive at 2026-04-04 13:30:15Z',
      );
      final dive1 = _at(snap, 0xb89641e4, t1)!;
      expect(dive1.diveNumber, 705);
      expect(dive1.folderSegments, ['2026', '04', '04-Sat-13=30=15']);

      // 2026/04/27-Mon-11=33=43.
      final t2 = DateTime.utc(2026, 04, 27, 11, 33, 43)
              .millisecondsSinceEpoch ~/
          1000;
      expect(
        _at(snap, 0xb89641e4, t2),
        isNotNull,
        reason: 'expected modern Petrel 3 dive at 2026-04-27 11:33:43Z',
      );
      final dive2 = _at(snap, 0xb89641e4, t2)!;
      expect(dive2.diveNumber, 710);
    });

    test('existingTopLevel parses the fixture 00-Subsurface', () {
      final snap = RemoteSnapshot.fromFiles(_fixtureFiles());
      expect(snap.existingTopLevel, isNotEmpty);

      // First non-blank line is `version 3`.
      final firstScalar =
          snap.existingTopLevel.whereType<ScalarLine>().first;
      expect(firstScalar.key, 'version');
      expect(firstScalar.value, '3');

      // The fixture has multiple divecomputerid + fingerprint lines.
      expect(
        snap.existingTopLevel.whereType<DivecomputerIdLine>().length,
        greaterThanOrEqualTo(2),
      );
      expect(
        snap.existingTopLevel.whereType<FingerprintLine>().length,
        greaterThanOrEqualTo(3),
      );
    });

    test('existingSites is keyed by hex id and parses each site', () {
      final snap = RemoteSnapshot.fromFiles(_fixtureFiles());
      // Fixtures: Site-0a9f7232, Site-0acb7fe3, Site-ecaf8184.
      expect(snap.existingSites.keys.toSet(),
          {'0a9f7232', '0acb7fe3', 'ecaf8184'});

      final omSid = snap.existingSites['0a9f7232']!;
      // Has a `name` quoted line, a `gps` line, and a `geo` line.
      final nameLine = omSid.whereType<QuotedLine>().firstWhere(
            (l) => l.key == 'name',
          );
      expect(nameLine.value, 'Om Sid - Dahab');
      expect(omSid.whereType<GpsLine>().single.lat, '28.420550');
    });

    test('a folder with two Dive files lists them as written (#384)', () {
      const folder = '2023/01/19-Thu-19=57=17';
      final snap = RemoteSnapshot.fromFiles({
        '$folder/Dive-481': 'duration 40:00 min\n',
        '$folder/Dive-1145': 'duration 40:00 min\n',
        '$folder/Divecomputer':
            'model "Shearwater Petrel 3"\nkeyvalue "Serial" "b89641e4"\n',
      });
      final dive = snap.remoteDives.first;
      expect(dive.diveNumber, 1145);
      expect(dive.diveFiles, ['Dive-481', 'Dive-1145']);

      final spelled = RemoteSnapshot.fromFiles({
        '$folder/Dive-042': 'duration 40:00 min\n',
        '$folder/Dive-42': 'duration 40:00 min\n',
        '$folder/Divecomputer':
            'model "Shearwater Petrel 3"\nkeyvalue "Serial" "b89641e4"\n',
      });
      expect(spelled.remoteDives.first.diveFiles,
          ['Dive-042', 'Dive-42']);
    });

    test('returns empty snapshot when there are no files', () {
      final snap = RemoteSnapshot.fromFiles(const {});
      expect(snap.existingTopLevel, isEmpty);
      expect(snap.existingSites, isEmpty);
      expect(snap.remoteDives, isEmpty);
      expect(snap.existingMaxDiveNumber, 0);
    });

    test('skips folders whose names do not match the date format', () {
      // Stray `.git` and top-level folder contents must not appear in the
      // snapshot and must not break the build.
      final baseline = RemoteSnapshot.fromFiles(_fixtureFiles());
      final files = _fixtureFiles()
        ..['.git/HEAD'] = 'ref: refs/heads/x\n'
        ..['junk/Dive-999'] = 'duration 1:00 min\n';

      final snap = RemoteSnapshot.fromFiles(files);
      // Original max stays at 710 — we didn't add any real dive folders.
      expect(snap.existingMaxDiveNumber, 710);
      expect(snap.remoteDives.length,
          baseline.remoteDives.length);
    });

    test('scan parses existing Dive-NNN files and attaches diveLines', () {
      final snap = RemoteSnapshot.fromFiles(_fixtureFiles());
      expect(snap.remoteDives, isNotEmpty);
      final any = snap.remoteDives.first;
      expect(any.diveLines, isNotEmpty,
          reason: 'fromFiles should populate diveLines from the Dive-NNN');
      // A Dive-NNN always carries a `duration` scalar; verify it parsed.
      expect(
        any.diveLines.whereType<ScalarLine>().any((l) => l.key == 'duration'),
        isTrue,
      );
    });

    test('bare Divecomputer wins over Divecomputer-NNN whatever the map order',
        () {
      final folder = '2026/04/04-Sat-13=30=15';
      final bare =
          File('$_fixturesRoot/dives/$folder/Divecomputer').readAsStringSync();
      final files = {
        '$folder/Divecomputer-001': 'model "Other"\nkeyvalue "Serial" "00000001"\n',
        '$folder/Divecomputer': bare,
        '$folder/Dive-705':
            File('$_fixturesRoot/dives/$folder/Dive-705').readAsStringSync(),
      };
      final snap = RemoteSnapshot.fromFiles(files);
      final t = DateTime.utc(2026, 4, 4, 13, 30, 15).millisecondsSinceEpoch ~/
          1000;
      final dive = snap.remoteDives.single;
      expect((serial: dive.serial, startTime: dive.startTime),
          (serial: 0xb89641e4, startTime: t));
    });

    test('the lowest-numbered Divecomputer is the first one, not the first by '
        'text (#465)', () {
      const folder = '2026/04/04-Sat-13=30=15';
      String text(int serial) => 'model "Shearwater Petrel 3"\n'
          'keyvalue "Serial" "${serial.toRadixString(16)}"\n';
      final snap = RemoteSnapshot.fromFiles({
        '$folder/Dive-705': 'duration 57:30 min\n',
        '$folder/Divecomputer-10': text(0x10),
        '$folder/Divecomputer-2': text(0x2),
      });
      final dive = snap.remoteDives.single;
      expect(dive.serial, 0x2);
      expect(
          dive.divecomputerLines
              .whereType<KeyvaluePairLine>()
              .map((l) => l.value),
          ['2']);
      expect(dive.recordings.map((r) => r.serial), unorderedEquals([0x2, 0x10]));
    });

    test('an unreadable Divecomputer-2 is not replaced by Divecomputer-10 '
        '(#465)', () {
      const folder = '2026/04/04-Sat-13=30=15';
      final snap = RemoteSnapshot.fromFiles(<String, String?>{
        '$folder/Dive-705': 'duration 57:30 min\n',
        '$folder/Divecomputer-10':
            'model "Shearwater Petrel 3"\nkeyvalue "Serial" "10"\n',
        '$folder/Divecomputer-2': null,
      });
      final dive = snap.remoteDives.single;
      expect(dive.serial, isNull);
      expect(dive.divecomputerLines, isEmpty);
      expect(dive.recordings.map((r) => r.serial), [0x10]);
      expect(dive.hasUnusableRecording, isTrue);
    });

    test('unreadable Dive-NNN keeps its number and yields empty diveLines',
        () {
      final folder = '2026/04/04-Sat-13=30=15';
      final files = <String, String?>{
        '$folder/Dive-705': null,
        '$folder/Divecomputer':
            File('$_fixturesRoot/dives/$folder/Divecomputer').readAsStringSync(),
      };
      final snap = RemoteSnapshot.fromFiles(files);
      final t = DateTime.utc(2026, 4, 4, 13, 30, 15).millisecondsSinceEpoch ~/
          1000;
      final dive = _at(snap, 0xb89641e4, t);
      expect(dive, isNotNull);
      expect(dive!.diveNumber, 705);
      expect(dive.diveLines, isEmpty);
      expect(snap.existingMaxDiveNumber, 705);
    });

    test('unreadable Divecomputer is selected but has no serial', () {
      final folder = '2026/04/04-Sat-13=30=15';
      final files = <String, String?>{
        '$folder/Dive-705':
            File('$_fixturesRoot/dives/$folder/Dive-705').readAsStringSync(),
        '$folder/Divecomputer': null,
      };
      final snap = RemoteSnapshot.fromFiles(files);
      expect(snap.existingMaxDiveNumber, 705);
      // No serial means no lookup key, as the old reader behaved.
      expect(snap.remoteDives, isEmpty);
    });

    test('unreadable 00-Subsurface and Site files', () {
      final snap = RemoteSnapshot.fromFiles(<String, String?>{
        '00-Subsurface': null,
        '01-Divesites/Site-0a9f7232': null,
      });
      expect(snap.existingTopLevel, isEmpty);
      expect(snap.existingSites, isEmpty);
    });

    test('an unreadable bare Divecomputer is not replaced by Divecomputer-NNN',
        () {
      final folder = '2026/04/04-Sat-13=30=15';
      final snap = RemoteSnapshot.fromFiles(<String, String?>{
        '$folder/Dive-705':
            File('$_fixturesRoot/dives/$folder/Dive-705').readAsStringSync(),
        '$folder/Divecomputer': null,
        '$folder/Divecomputer-001':
            'model "Other"\nkeyvalue "Serial" "00000001"\n',
      });
      expect(snap.existingMaxDiveNumber, 705);
      final dive = snap.remoteDives.single;
      expect(dive.serial, isNull);
      expect(dive.recordings.map((r) => r.serial), [1]);
      expect(dive.hasUnusableRecording, isTrue);
    });

    test('every folder and file name Subsurface writes is read (#361)', () {
      const petrel =
          'model "Shearwater Petrel 3"\nkeyvalue "Serial" "b89641e4"\n';
      const liberty =
          'model "Divesoft Liberty"\nkeyvalue "Serial" "1234567"\n';
      const dive = 'duration 57:30 min\n';
      final snap = RemoteSnapshot.fromFiles({
        '2026/04/18-Dahab/19-Sun-15=18=45/Dive-705': dive,
        '2026/04/18-Dahab/19-Sun-15=18=45/Divecomputer': petrel,
        '2026/04/30-Dahab/05-01-Fri-08=00=00/Dive-706': dive,
        '2026/04/30-Dahab/05-01-Fri-08=00=00/Divecomputer': petrel,
        '2026/05/02-Sat-08=00=00~1a2b/Dive-042': dive,
        '2026/05/02-Sat-08=00=00~1a2b/Divecomputer': petrel,
        '2026/05/03-Sun-08=00=00/Dive': dive,
        '2026/05/03-Sun-08=00=00/Divecomputer': petrel,
        '2026/05/04-Mon-08=00=00/Dive-708': dive,
        '2026/05/04-Mon-08=00=00/Divecomputer-001': petrel,
        '2026/05/04-Mon-08=00=00/Divecomputer-002': liberty,
        '2026/05/04-Mon-08=00=00/Divecomputer-003': 'dctype CCR\n',
      });
      int at(int m, int d, int h, [int mi = 0, int s = 0]) =>
          DateTime.utc(2026, m, d, h, mi, s).millisecondsSinceEpoch ~/ 1000;
      expect(
        [
          for (final d in snap.remoteDives)
            (
              d.folderSegments.join('/'),
              d.diveFileName,
              d.diveNumber,
              d.startTime
            )
        ],
        unorderedEquals([
          ('2026/04/18-Dahab/19-Sun-15=18=45', 'Dive-705', 705,
              at(4, 19, 15, 18, 45)),
          ('2026/04/30-Dahab/05-01-Fri-08=00=00', 'Dive-706', 706, at(5, 1, 8)),
          ('2026/05/02-Sat-08=00=00~1a2b', 'Dive-042', 42, at(5, 2, 8)),
          ('2026/05/03-Sun-08=00=00', 'Dive', 0, at(5, 3, 8)),
          ('2026/05/04-Mon-08=00=00', 'Dive-708', 708, at(5, 4, 8)),
        ]),
      );
      expect(
        [
          for (final r in snap.remoteDives
              .singleWhere((d) => d.diveNumber == 708)
              .recordings)
            (r.vendor, r.serial)
        ],
        [('Shearwater', 0xb89641e4), ('Divesoft', 1234567), (null, 0)],
      );
      expect(snap.remoteDives.any((d) => d.hasUnusableRecording), isFalse);
      expect(snap.existingMaxDiveNumber, 708);
    });

    test('of several Dive files the highest number is taken, under its own '
        'name', () {
      final snap = RemoteSnapshot.fromFiles({
        '2026/05/03-Sun-08=00=00/Dive': 'rating 1\n',
        '2026/05/03-Sun-08=00=00/Dive-042': 'rating 2\n',
        '2026/05/03-Sun-08=00=00/Dive-7': 'rating 3\n',
        '2026/05/03-Sun-08=00=00/Dive-99x': 'rating 4\n',
        '2026/05/03-Sun-08=00=00/Divecomputer': 'model "Shearwater Petrel"\n',
      });
      final d = snap.remoteDives.single;
      expect((d.diveFileName, d.diveNumber), ('Dive-042', 42));
      expect(d.diveLines.whereType<ScalarLine>().first.value, '2');
    });

    test('a Divecomputer that is unreadable, empty or under an unknown name '
        'is no recording', () {
      const folder = '2026/05/03-Sun-08=00=00';
      for (final (name, text) in <(String, String?)>[
        ('Divecomputer-002', null),
        ('Divecomputer-002', ''),
        ('Divecomputer-002', '\n\n'),
        ('Divecomputer-abc', 'model "Shearwater Petrel"\n'),
      ]) {
        final alone = RemoteSnapshot.fromFiles(
            {'$folder/Dive-1': 'rating 1\n', '$folder/$name': text});
        expect(alone.remoteDives, isEmpty, reason: '$name $text');
        expect(alone.existingMaxDiveNumber, 1);

        final beside = RemoteSnapshot.fromFiles({
          '$folder/Dive-1': 'rating 1\n',
          '$folder/Divecomputer-001':
              'model "Shearwater Petrel"\nkeyvalue "Serial" "1234"\n',
          '$folder/$name': text,
        }).remoteDives.single;
        expect(beside.recordings.single.serial, 0x1234, reason: '$name $text');
        expect(beside.hasUnusableRecording, isTrue, reason: '$name $text');
      }
    });
  });
}
