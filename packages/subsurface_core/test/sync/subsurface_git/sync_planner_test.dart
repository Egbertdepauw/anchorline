// Pure-Dart tests for the Phase D sync planner.
//
// The planner is the load-bearing piece of the orchestrator's pure
// half: walking CCRLog state plus a parsed remote-repo snapshot and
// emitting the exact set of file writes to perform. These tests build
// the inputs in memory and assert on the plan's outputs without
// touching disk, git, PowerSync, or the real DAOs. The orchestrator's
// own end-to-end tests live in `sync_orchestrator_test.dart`.

@TestOn('mac-os || linux || windows')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:subsurface_core/data/models/annotation.dart';
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;
import 'package:subsurface_core/data/models/sample_set.dart';
import 'package:subsurface_core/sync/subsurface_git/format/subsurface_format.dart';
import 'package:subsurface_core/sync/subsurface_git/format/subsurface_parser.dart';
import 'package:subsurface_core/sync/subsurface_git/mapper.dart';
import 'package:subsurface_core/sync/subsurface_git/remote_dive_matcher.dart';
import 'package:subsurface_core/sync/subsurface_git/remote_snapshot.dart';
import 'package:subsurface_core/sync/subsurface_git/sync_inputs.dart';
import 'package:subsurface_core/sync/subsurface_git/sync_planner.dart';
import 'package:test/test.dart';

void main() {
  group('SyncPlanner.plan', () {
    test('new dive (no remote match) emits Dive-NNN + Divecomputer at '
        'allocated path', () {
      final planner = SyncPlanner();
      final bundle = _bundle(diveId: _diveIdA);
      final plan = planner.plan(
        ccrlogDives: [bundle],
        remoteDives: const [],
        existingMaxDiveNumber: 100,
        existingTopLevel: const [],
        existingSites: const {},
      );

      // 1776611925 = 2026-04-19T15:18:45Z (UTC).
      // The planner now prefers the dive computer's own number (705 in
      // the fixture) over max+1 when it's not already taken in the
      // remote — keeps Subsurface's numbering aligned with CCRLog.
      expect(
        plan.filesToWrite.keys,
        containsAll([
          '2026/04/19-Sun-15=18=45/Dive-705',
          '2026/04/19-Sun-15=18=45/Divecomputer',
        ]),
      );
      expect(plan.diveIdsPlanned, [_diveIdA]);
      expect(plan.stats.newDives, 1);
      expect(plan.stats.updatedDives, 0);

      // Dive file content has expected fields.
      final diveText =
          plan.filesToWrite['2026/04/19-Sun-15=18=45/Dive-705']!;
      expect(diveText, contains('duration 57:30 min'));

      final dcText =
          plan.filesToWrite['2026/04/19-Sun-15=18=45/Divecomputer']!;
      expect(dcText, startsWith('model "Shearwater Petrel 3"'));
    });

    test('existing dive (matching serial, startTime) reuses folder + NNN',
        () {
      final planner = SyncPlanner();
      // gasMixes: const [] so the mapper doesn't emit cylinder lines that
      // would conflict with the existing fixture's single cylinder.
      // annotation: the existing dive has no rating, so the merge produces
      // a different file and updatedDives = 1.
      final bundle = _bundle(
        diveId: _diveIdA,
        gasMixes: const [],
        annotation: _testAnnotation(rating: 5),
      );
      // A minimally-realistic on-disk Dive-NNN — non-empty diveLines is a
      // precondition for the merge path (empty triggers the unreadable
      // abort case, covered by its own test below).
      final existingLines = parseSubsurfaceFile(
        'duration 57:30 min\n'
        'rating 0\n'
        'divemaster ""\n'
        'buddy ""\n'
        'suit ""\n',
        kind: SubsurfaceFileKind.dive,
      ).lines;
      final existing = ExistingRemoteDive(
        folderSegments: ['2026', '04', '04-Sat-13=18=45'],
        diveNumber: 705,
        diveFileName: 'Dive-705',
        serial: 0xb89641e4,
        recordings: [RemoteRecording(vendor: null, serial: 0xb89641e4)],
        startTime: 1776611925,
        diveLines: existingLines,
      );
      final plan = planner.plan(
        ccrlogDives: [bundle],
        remoteDives: [
          existing,
        ],
        existingMaxDiveNumber: 800, // would otherwise allocate 801
        existingTopLevel: const [],
        existingSites: const {},
      );

      // Phase 1 semantics: existing dive's Dive-NNN may be written (with
      // merged content) but Divecomputer is NEVER written for an existing
      // dive — the DC's sample stream is sacred.
      expect(
        plan.filesToWrite.keys,
        contains('2026/04/04-Sat-13=18=45/Dive-705'),
      );
      expect(
        plan.filesToWrite.keys
            .where((k) => k.endsWith('/Divecomputer'))
            .toList(),
        isEmpty,
      );
      // Did NOT allocate Dive-801.
      expect(
        plan.filesToWrite.keys.any((k) => k.contains('Dive-801')),
        isFalse,
      );
      expect(plan.stats.newDives, 0);
      expect(plan.stats.updatedDives, 1);
    });

    test('a remote Divesoft dive (decimal Serial) is matched by a local dive '
        'stored with either serial reading', () {
      final files = <String, String?>{
        '2026/04/19-Sun-15=18=45/Dive-705': 'duration 57:30 min\n'
            'rating 0\n'
            'divemaster ""\n'
            'buddy ""\n'
            'suit ""\n',
        '2026/04/19-Sun-15=18=45/Divecomputer':
            'model "Divesoft Liberty"\nkeyvalue "Serial" "1234567"\n',
      };
      final snap = RemoteSnapshot.fromFiles(files);
      for (final serial in [1234567, 0x1234567]) {
        final plan = SyncPlanner().plan(
          ccrlogDives: [
            _bundle(
              diveId: _diveIdA,
              gasMixes: const [],
              annotation: _testAnnotation(rating: 5),
              dcSerial: serial,
            ),
          ],
          remoteDives: snap.remoteDives,
          existingMaxDiveNumber: snap.existingMaxDiveNumber,
          existingTopLevel: const [],
          existingSites: const {},
        );
        expect(plan.stats.newDives, 0, reason: 'serial $serial');
        expect(
          plan.filesToWrite.keys.where((k) => k.endsWith('/Divecomputer')),
          isEmpty,
          reason: 'serial $serial',
        );
        expect(plan.filesToWrite.keys.where((k) => k.contains('Dive-705')),
            hasLength(1));
      }
    });

    test('existing dive with empty (unreadable) Dive-NNN aborts rather '
        'than silently overwriting', () {
      final planner = SyncPlanner();
      final bundle = _bundle(diveId: _diveIdA);
      final existing = ExistingRemoteDive(
        folderSegments: ['2026', '04', '04-Sat-13=18=45'],
        diveNumber: 705,
        diveFileName: 'Dive-705',
        serial: 0xb89641e4,
        recordings: [RemoteRecording(vendor: null, serial: 0xb89641e4)],
        startTime: 1776611925,
        // Empty mimics a parse failure at scan time on a corrupt Dive-NNN.
        diveLines: const [],
      );
      final plan = planner.plan(
        ccrlogDives: [bundle],
        remoteDives: [
          existing,
        ],
        existingMaxDiveNumber: 705,
        existingTopLevel: const [],
        existingSites: const {},
      );

      // Nothing written for this dive.
      expect(
        plan.filesToWrite.keys
            .where((k) => k.contains('04-Sat-13=18=45'))
            .toList(),
        isEmpty,
      );
      expect(plan.abortedDives, hasLength(1));
      expect(
        plan.abortedDives.first.reason,
        AbortReason.foreignEditConflict,
      );
      expect(
        plan.abortedDives.first.conflictingLines,
        contains('<unreadable Dive-NNN>'),
      );
    });

    test('existing site at same coords: reuse Subsurface UUID, do not '
        'create orphan under CCRLog hash', () {
      // Regression for the 2026-05-11 smoke: Subsurface assigns random
      // UUIDs at site creation; CCRLog computes SHA-256(lat,lon). On
      // first push, every site was being duplicated under CCRLog's
      // hash and every dive's divesiteid was being rewritten. Fix:
      // when CCRLog's mapped site shares coords with an existing Site
      // file, reuse the existing Subsurface UUID.
      final planner = SyncPlanner();
      final ann = _annotation(
        diveId: _diveIdA,
        siteName: 'Om Sid - Dahab',
        siteLatitude: 28.420550,
        siteLongitude: 34.457473,
      );
      final bundle = _bundle(diveId: _diveIdA, annotation: ann);

      // Subsurface's pre-existing Site file under a random UUID.
      const subsurfaceHex = 'a36eace9';
      final existingSiteLines = parseSubsurfaceFile(
        'name "Om Sid - Dahab"\n'
        'description ""\n'
        'notes ""\n'
        'gps 28.420550 34.457473\n',
        kind: SubsurfaceFileKind.site,
      ).lines;

      final plan = planner.plan(
        ccrlogDives: [bundle],
        remoteDives: const [],
        existingMaxDiveNumber: 0,
        existingTopLevel: const [],
        existingSites: {subsurfaceHex: existingSiteLines},
      );

      // The new dive points at the EXISTING Subsurface UUID.
      expect(
        plan.filesToWrite['2026/04/19-Sun-15=18=45/Dive-705'],
        contains('divesiteid $subsurfaceHex\n'),
      );
      // No orphan under CCRLog's SHA-256 hash was created, and the
      // existing Site file already holds what CCRLog would write.
      final siteWrites = plan.filesToWrite.keys
          .where((k) => k.startsWith('01-Divesites/'))
          .toList();
      expect(siteWrites, isEmpty,
          reason: 'CCRLog must not create duplicate Site files for sites '
              'Subsurface already has under its own UUID.');
    });

    group('a new dive at GPS that two existing sites share', () {
      const shoreHex = _shoreHex;
      const platformHex = _platformHex;
      final existingSites = _sharedGpsSites();
      SyncPlan planNewDive(String siteName) => SyncPlanner().plan(
            ccrlogDives: [
              _bundle(
                diveId: _diveIdA,
                annotation: _annotation(
                  diveId: _diveIdA,
                  siteName: siteName,
                  siteLatitude: 52.12345,
                  siteLongitude: 4.56789,
                ),
              ),
            ],
            remoteDives: const [],
            existingMaxDiveNumber: 0,
            existingTopLevel: const [],
            existingSites: existingSites,
          );
      const divePath = '2026/04/19-Sun-15=18=45/Dive-705';

      test('points at the site with its name and renames neither', () {
        for (final (name, hex) in [
          ('Quarry North - Shore entry', shoreHex),
          ('Quarry North - Platform', platformHex),
        ]) {
          final plan = planNewDive(name);
          expect(plan.filesToWrite[divePath], contains('divesiteid $hex\n'),
              reason: name);
          expect(
            plan.filesToWrite.keys.where((k) => k.startsWith('01-Divesites/')),
            isEmpty,
            reason: name,
          );
        }
      });

      test('with a name neither site has, gets a site of its own', () {
        final plan = planNewDive('Quarry North - Night entry');

        final siteWrites = plan.filesToWrite.keys
            .where((k) => k.startsWith('01-Divesites/'))
            .toList();
        expect(siteWrites, hasLength(1));
        final hex = siteWrites.single.substring('01-Divesites/Site-'.length);
        expect(hex, isNot(anyOf(shoreHex, platformHex)));
        expect(plan.filesToWrite[siteWrites.single],
            contains('name "Quarry North - Night entry"\n'));
        expect(plan.filesToWrite[divePath], contains('divesiteid $hex\n'));
      });
    });

    // The merge never rewrites an existing dive's `divesiteid`, so its
    // site goes into the Site file it points to only when that is still
    // the same place.
    group('an existing dive pointing at one of two same-GPS sites', () {
      SyncPlan planExisting(
        String siteName, {
        double lat = 52.12345,
        double lon = 4.56789,
      }) =>
          _planAgainst(
            'duration 57:30 min\n'
            'divesiteid $_shoreHex\n',
            _annotation(
              diveId: _diveIdA,
              siteName: siteName,
              siteLatitude: lat,
              siteLongitude: lon,
            ),
            existingSites: _sharedGpsSites(),
          );
      Iterable<String> siteWrites(SyncPlan plan) =>
          plan.filesToWrite.keys.where((k) => k.startsWith('01-Divesites/'));

      test('renamed in CCRLog: keeps the name Subsurface has (#359)', () {
        final plan = planExisting('Quarry North - Shore entry (east)');

        expect(siteWrites(plan), isEmpty);
        expect(plan.abortedDives.single.conflictingLines, ['site name']);
      });

      test('given the other site\'s name in CCRLog: renames neither', () {
        final plan = planExisting('Quarry North - Platform');

        expect(siteWrites(plan), isEmpty);
      });

      test('moved elsewhere in CCRLog: leaves the site it points to', () {
        final plan = planExisting('Quarry South', lat: 52.2, lon: 4.6);

        final writes = siteWrites(plan).toList();
        expect(writes, hasLength(1));
        expect(writes.single,
            isNot(anyOf('01-Divesites/Site-$_shoreHex',
                '01-Divesites/Site-$_platformHex')));
      });
    });

    test('site dedup: two CCRLog dives at same lat/lon → one Site-XXXX',
        () {
      final planner = SyncPlanner();
      final ann = _annotation(
        diveId: _diveIdA,
        siteName: 'Om Sid - Dahab',
        siteLatitude: 28.420550,
        siteLongitude: 34.457473,
      );
      final bundleA = _bundle(diveId: _diveIdA, annotation: ann);
      final bundleB = _bundle(
        diveId: _diveIdB,
        startTime: 1776611925 + 7200,
        annotation: ann.copyWith(diveId: _diveIdB),
      );

      final plan = planner.plan(
        ccrlogDives: [bundleA, bundleB],
        remoteDives: const [],
        existingMaxDiveNumber: 0,
        existingTopLevel: const [],
        existingSites: const {},
      );

      final siteFiles =
          plan.filesToWrite.keys.where((k) => k.startsWith('01-Divesites/'));
      expect(siteFiles.length, 1);
    });

    test('site preserve: existing description + notes are kept after '
        'planner fills in our name + gps', () {
      final planner = SyncPlanner();
      final ann = _annotation(
        diveId: _diveIdA,
        siteName: 'Om Sid - Dahab',
        siteLatitude: 28.420550,
        siteLongitude: 34.457473,
      );
      final bundle = _bundle(diveId: _diveIdA, annotation: ann);

      // Build the existing site as a parsed file that has user-typed
      // description, notes, and a geo line.
      const existingSiteText = 'name ""\n'
          'description "Awesome wreck"\n'
          'notes "Dive briefing in the cantina before."\n'
          'geo cat 2 origin 2 "Egypte"\n';
      final existingLines = parseSubsurfaceFile(
        existingSiteText,
        kind: SubsurfaceFileKind.site,
      ).lines;
      // Compute the hex id the mapper assigns to these coords by
      // scanning the planner output (don't duplicate the hashing logic
      // here — the mapper's id is what we want to merge against).
      final preliminary = planner.plan(
        ccrlogDives: [bundle],
        remoteDives: const [],
        existingMaxDiveNumber: 0,
        existingTopLevel: const [],
        existingSites: const {},
      );
      final newSiteKey = preliminary.filesToWrite.keys
          .firstWhere((k) => k.startsWith('01-Divesites/'));
      final hexId = newSiteKey.split('/').last.substring('Site-'.length);

      final plan = planner.plan(
        ccrlogDives: [bundle],
        remoteDives: const [],
        existingMaxDiveNumber: 0,
        existingTopLevel: const [],
        existingSites: {hexId: existingLines},
      );

      final mergedText = plan.filesToWrite['01-Divesites/Site-$hexId']!;
      // User-typed description and notes survived.
      expect(mergedText, contains('description "Awesome wreck"'));
      expect(
        mergedText,
        contains('notes "Dive briefing in the cantina before."'),
      );
      // Geo line preserved verbatim.
      expect(mergedText, contains('geo cat 2 origin 2 "Egypte"'));
      // Our name filled the empty one.
      expect(mergedText, contains('name "Om Sid - Dahab"'));
      // Our GPS filled the missing one.
      expect(mergedText, contains('gps 28.420550 34.457473'));
    });

    test('00-Subsurface dedup on serial: existing divecomputerid for '
        'serial X is not duplicated', () {
      final planner = SyncPlanner();
      final dc = _diveComputer(serial: 0xb89641e4);
      final bundle = _bundle(
        diveId: _diveIdA,
        userDiveComputers: [dc],
      );

      // Existing top-level already has a divecomputerid for the same
      // serial (with a libdc-style deviceid that differs from ours).
      const existingTopText = 'version 3\n'
          'divecomputerid "Shearwater Petrel 3" deviceid=18545bf0 '
          'serial="b89641e4" nickname="Petrel 3"\n'
          'units PERSONALIZE METERS LITER BAR CELSIUS KG MINUTES\n';
      final existingTop =
          parseSubsurfaceFile(existingTopText, kind: SubsurfaceFileKind.top)
              .lines;

      final plan = planner.plan(
        ccrlogDives: [bundle],
        remoteDives: const [],
        existingMaxDiveNumber: 0,
        existingTopLevel: existingTop,
        existingSites: const {},
      );

      final topText = plan.filesToWrite['00-Subsurface']!;
      // Exactly one divecomputerid line for this serial.
      final dcIdLines = topText
          .split('\n')
          .where((l) => l.startsWith('divecomputerid '))
          .toList();
      expect(dcIdLines.length, 1);
      // The libdc deviceid (the one that was already there) wins —
      // our deviceid was not appended as a second line.
      expect(dcIdLines.single, contains('deviceid=18545bf0'));
    });

    test('00-Subsurface fingerprint append: 3 existing + 2 new → 5 total',
        () {
      final planner = SyncPlanner();
      final bundleA = _bundle(diveId: _diveIdA);
      final bundleB = _bundle(
        diveId: _diveIdB,
        startTime: 1776611925 + 3600,
      );

      const existingTopText = 'version 3\n'
          'fingerprint model=00000000 serial=00000000 deviceid=00000000 '
          'diveid=00000000 data=""\n'
          'fingerprint model=41ef6c17 serial=4383b51e deviceid=2939b109 '
          'diveid=e8b939e3 data="634587a2"\n'
          'fingerprint model=41ef6c17 serial=5677bfef deviceid=bbd14b39 '
          'diveid=ea446535 data="634a6c31"\n'
          'units PERSONALIZE METERS LITER BAR CELSIUS KG MINUTES\n';
      final existingTop =
          parseSubsurfaceFile(existingTopText, kind: SubsurfaceFileKind.top)
              .lines;

      final plan = planner.plan(
        ccrlogDives: [bundleA, bundleB],
        remoteDives: const [],
        existingMaxDiveNumber: 0,
        existingTopLevel: existingTop,
        existingSites: const {},
      );

      final topText = plan.filesToWrite['00-Subsurface']!;
      final fpLines = topText
          .split('\n')
          .where((l) => l.startsWith('fingerprint '))
          .toList();
      expect(fpLines.length, 5);
    });

    test('empty CCRLog state → no writes', () {
      final planner = SyncPlanner();
      final plan = planner.plan(
        ccrlogDives: const [],
        remoteDives: const [],
        existingMaxDiveNumber: 0,
        existingTopLevel: const [],
        existingSites: const {},
      );
      expect(plan.filesToWrite, isEmpty);
      expect(plan.diveIdsPlanned, isEmpty);
      expect(plan.stats.newDives, 0);
      expect(plan.stats.updatedDives, 0);
    });

    test('all dives already match remote unchanged → no writes', () {
      // Two CCRLog dives, both matched by remote (serial, startTime)
      // entries. The planner still maps and writes them — but if the
      // mapped output happens to byte-equal what's already on disk,
      // the orchestrator's commit step will no-op.
      //
      // This test asserts the *planner-level* invariant when there is
      // genuinely nothing for it to plan: an empty CCRLog state. The
      // "outputs unchanged" case is covered by the orchestrator's
      // second-syncNow-is-a-no-op test.
      final planner = SyncPlanner();
      final plan = planner.plan(
        ccrlogDives: const [],
        remoteDives: const [],
        existingMaxDiveNumber: 100,
        existingTopLevel: const [],
        existingSites: const {},
      );
      expect(plan.diveIdsPlanned, isEmpty);
      expect(plan.filesToWrite, isEmpty);
    });

    test('multiple new dives: first claims dcDiveNumber, second falls back', () {
      final planner = SyncPlanner();
      // Both fixture bundles share dcDiveNumber=705; the first new dive
      // claims 705, the second collides and increments to 706.
      final bundleA = _bundle(diveId: _diveIdA);
      final bundleB = _bundle(
        diveId: _diveIdB,
        startTime: 1776611925 + 3600,
      );
      final plan = planner.plan(
        ccrlogDives: [bundleA, bundleB],
        remoteDives: const [],
        existingMaxDiveNumber: 50,
        existingTopLevel: const [],
        existingSites: const {},
      );
      final diveFileNames = plan.filesToWrite.keys
          .where((k) => k.contains('Dive-'))
          .map((k) => k.split('/').last)
          .toList()
        ..sort();
      expect(diveFileNames, containsAll(['Dive-705', 'Dive-706']));
    });

    test(
        'new dive prefers dcDiveNumber even when existingMaxDiveNumber is '
        'much higher (regression: orphan Dive-1153 produced Dive-1154)', () {
      final planner = SyncPlanner();
      final bundle = _bundle(diveId: _diveIdA);
      final plan = planner.plan(
        ccrlogDives: [bundle],
        remoteDives: const [],
        // Simulate the user's bug scenario: an orphan Dive-1153 in the
        // remote (no corresponding live dive entry) pushed
        // existingMaxDiveNumber way past the live count.
        existingMaxDiveNumber: 1153,
        existingTopLevel: const [],
        existingSites: const {},
      );
      // dcDiveNumber=705 isn't a key in the remote → use it.
      expect(
        plan.filesToWrite.keys,
        contains('2026/04/19-Sun-15=18=45/Dive-705'),
      );
      expect(
        plan.filesToWrite.keys.any((k) => k.endsWith('Dive-1154')),
        isFalse,
      );
    });

    test(
        'orphan Dive-NNN past the real max does not push collision-walk '
        'beyond the real sequence (regression: orphan 1145 produced 1146 '
        'when real max was 712)', () {
      final planner = SyncPlanner();
      // Bundle's dcDiveNumber is 705 (per _bundle default). We populate
      // remoteDives with parseable dives 700..712 that
      // include 705 — so dcDiveNumber=705 collides and the planner falls
      // into the walk-forward branch. Before the fix, that branch started
      // from existingMaxDiveNumber=1145 (the orphan), allocating Dive-1146.
      // After the fix it starts from max(remoteDiveNumbers)=712 and
      // allocates Dive-713.
      final remoteDives =
          <ExistingRemoteDive>[];
      for (var n = 700; n <= 712; n++) {
        remoteDives.add(ExistingRemoteDive(
          folderSegments: ['2024', '01', '01-Mon-00=00=00'],
          diveNumber: n,
          diveFileName: 'Dive-$n',
          serial: 0xCAFE0000 + n,
          recordings: [RemoteRecording(vendor: null, serial: 0xCAFE0000 + n)],
          startTime: 1700000000 + n,
          diveLines: parseSubsurfaceFile(
            'duration 30:00 min\n',
            kind: SubsurfaceFileKind.dive,
          ).lines,
        ));
      }
      final bundle = _bundle(diveId: _diveIdA);
      final plan = planner.plan(
        ccrlogDives: [bundle],
        remoteDives: remoteDives,
        // Orphan Dive-1145 file with no parseable Divecomputer pushes the
        // overall max up; it does NOT appear in remoteDives.
        existingMaxDiveNumber: 1145,
        existingTopLevel: const [],
        existingSites: const {},
      );
      final newDiveFile = plan.filesToWrite.keys
          .firstWhere((k) => k.contains('19-Sun-15=18=45/Dive-'));
      expect(newDiveFile.endsWith('/Dive-713'), isTrue,
          reason: 'expected next-after-real-max (712 → 713), '
              'got $newDiveFile');
      expect(
        plan.filesToWrite.keys.any((k) => k.endsWith('Dive-1146')),
        isFalse,
      );
    });

    test(
        'remote has parseable dives → walk forward instead of trusting '
        'a wildly out-of-range dcDiveNumber (regression: Petrel reset '
        'made Dive-1146 sit next to Dive-713)', () {
      final planner = SyncPlanner();
      // Subsurface already has dives 700..712 logged.
      final existing = <ExistingRemoteDive>[];
      for (var n = 700; n <= 712; n++) {
        existing.add(ExistingRemoteDive(
          folderSegments: ['2026', '04', '$n-Mon-00=00=00'],
          diveNumber: n,
          diveFileName: 'Dive-$n',
          serial: 0xCAFE0000 + n,
          recordings: [RemoteRecording(vendor: null, serial: 0xCAFE0000 + n)],
          startTime: 1700000000 + n,
          diveLines: parseSubsurfaceFile(
            'duration 30:00 min\n',
            kind: SubsurfaceFileKind.dive,
          ).lines,
        ));
      }
      // The new dive's Petrel reports dcDiveNumber=1146 (far ahead of
      // anything in Subsurface — perhaps the unit was reset, used by a
      // previous owner, or counts power-on sessions).
      final bundle = _bundle(diveId: _diveIdA);
      final bumped = SubsurfaceDiveInput(
        id: bundle.dive.id,
        dcSerial: bundle.dive.dcSerial,
        dcVendor: bundle.dive.dcVendor,
        dcProduct: bundle.dive.dcProduct,
        dcFamily: bundle.dive.dcFamily,
        dcDiveNumber: 1146,
        startTime: bundle.dive.startTime,
        durationSeconds: bundle.dive.durationSeconds,
        maxDepthMm: bundle.dive.maxDepthMm,
        diveMode: bundle.dive.diveMode,
        gfLow: bundle.dive.gfLow,
        gfHigh: bundle.dive.gfHigh,
        atmosphericPressureMbar: bundle.dive.atmosphericPressureMbar,
        waterDensity: bundle.dive.waterDensity,
        logVersion: bundle.dive.logVersion,
        dcModel: bundle.dive.dcModel,
        dcFirmware: bundle.dive.dcFirmware,
        configuredStackSeconds: bundle.dive.configuredStackSeconds,
        stackRemainingAtStartSeconds: bundle.dive.stackRemainingAtStartSeconds,
        stackRemainingAtEndSeconds: bundle.dive.stackRemainingAtEndSeconds,
      );
      final patched = CcrlogDiveBundle(
        dive: bumped,
        samples: bundle.samples,
        annotation: bundle.annotation,
        gasMixes: bundle.gasMixes,
        tanks: bundle.tanks,
        cylindersByMixIndex: bundle.cylindersByMixIndex,
        userDiveComputers: bundle.userDiveComputers,
      );

      final plan = planner.plan(
        ccrlogDives: [patched],
        remoteDives: existing,
        existingMaxDiveNumber: 712,
        existingTopLevel: const [],
        existingSites: const {},
      );

      expect(
        plan.filesToWrite.keys.any((k) => k.endsWith('/Dive-713')),
        isTrue,
        reason: 'expected Dive-713 (next after the real max), '
            'got ${plan.filesToWrite.keys.toList()}',
      );
      expect(
        plan.filesToWrite.keys.any((k) => k.endsWith('/Dive-1146')),
        isFalse,
        reason: 'must not honour dcDiveNumber=1146 when Subsurface '
            "already has 13 dives — that creates the user's reported gap",
      );
    });

    test(
        'bundles are assigned numbers in chronological order regardless of '
        "input order (regression: caller's DESC-by-start_time list "
        'produced inverted Dive-1146 May-25 vs Dive-1147 May-24)', () {
      final planner = SyncPlanner();
      // Subsurface has one existing dive so we hit the walk-forward path.
      final existing = <ExistingRemoteDive>[
        ExistingRemoteDive(
          folderSegments: ['2026', '04', '01-Mon-00=00=00'],
          diveNumber: 712,
          diveFileName: 'Dive-712',
          serial: 0xCAFE0001,
          recordings: [RemoteRecording(vendor: null, serial: 0xCAFE0001)],
          startTime: 1700000001,
          diveLines: parseSubsurfaceFile(
            'duration 30:00 min\n',
            kind: SubsurfaceFileKind.dive,
          ).lines,
        ),
      ];
      // Two new dives, 24 hours apart. The OLDER one is passed second,
      // mirroring DiveDao.getAllDives()'s ORDER BY start_time DESC.
      const earlierStart = 1700000100;
      const laterStart = earlierStart + 86400;
      final newer = _bundle(diveId: _diveIdA, startTime: laterStart);
      final older = _bundle(diveId: _diveIdB, startTime: earlierStart);

      final plan = planner.plan(
        ccrlogDives: [newer, older], // intentionally newest-first
        remoteDives: existing,
        existingMaxDiveNumber: 712,
        existingTopLevel: const [],
        existingSites: const {},
      );

      // Pull out the two new Dive-NNN files. The path prefix is the
      // UTC-derived folder, which sorts chronologically, so sorting
      // paths puts the earlier dive first.
      final divePaths = plan.filesToWrite.keys
          .where((k) =>
              k.contains('/Dive-') && !k.endsWith('Divecomputer'))
          .toList()
        ..sort();
      expect(divePaths, hasLength(2));
      int diveNumberOf(String path) =>
          int.parse(path.split('/').last.split('-').last);
      final olderNumber = diveNumberOf(divePaths.first);
      final newerNumber = diveNumberOf(divePaths.last);
      expect(olderNumber, 713,
          reason: 'older dive should get the next-after-max number');
      expect(newerNumber, 714,
          reason: 'newer dive should get the one after the older dive');
      expect(olderNumber, lessThan(newerNumber),
          reason: 'chronological ordering must be preserved regardless '
              'of bundle input order');
    });

    test('SyncPlan exposes empty abortedDives by default', () {
      final planner = SyncPlanner();
      final plan = planner.plan(
        ccrlogDives: const [],
        remoteDives: const [],
        existingMaxDiveNumber: 0,
        existingTopLevel: const [],
        existingSites: const {},
      );
      expect(plan.abortedDives, isEmpty);
      expect(plan.stats.abortedDives, 0);
    });
  });

  group('_mergeDiveLines (via plan() existing-dive branch)', () {
    test('happy path: only missing owned fields change, the rest preserved',
        () {
      final existingText = 'duration 57:30 min\n'
          'rating 0\n'
          'divemaster ""\n'
          'buddy "Alice"\n'
          'suit ""\n'
          'cylinder vol=3.0l workpressure=232.0bar description="3ℓ" o2=21%\n';
      final existing = parseSubsurfaceFile(
        existingText,
        kind: SubsurfaceFileKind.dive,
      ).lines;

      final planner = SyncPlanner();
      // gasMixes: const [] so the mapper emits no cylinder lines, matching
      // the existing fixture (which has a single cylinder we preserve verbatim).
      final bundle = _bundle(
        diveId: _diveIdA,
        annotation: _testAnnotation(rating: 5, notes: 'great viz'),
        gasMixes: const [],
      );
      final plan = planner.plan(
        ccrlogDives: [bundle],
        remoteDives: [
          ExistingRemoteDive(
            folderSegments: ['2026', '04', '19-Sun-15=18=45'],
            diveNumber: 42,
            diveFileName: 'Dive-42',
            serial: bundle.dive.dcSerial,
            recordings: [RemoteRecording(vendor: null, serial: bundle.dive.dcSerial)],
            startTime: bundle.dive.startTime,
            diveLines: existing,
          ),
        ],
        existingMaxDiveNumber: 42,
        existingTopLevel: const [],
        existingSites: const {},
      );

      // No Divecomputer file in the plan — Phase 1 never touches it for
      // existing dives.
      expect(
        plan.filesToWrite.keys
            .where((k) => k.endsWith('/Divecomputer'))
            .toList(),
        isEmpty,
      );
      // The Dive-NNN file IS in the plan.
      const divePath = '2026/04/19-Sun-15=18=45/Dive-42';
      expect(plan.filesToWrite.containsKey(divePath), isTrue);
      final out = plan.filesToWrite[divePath]!;
      // Owned lines Subsurface lacked are filled in, the rest stay:
      expect(out, contains('rating 5'));
      expect(out, contains('notes "great viz"'));
      expect(out, contains('buddy "Alice"'));
      // Non-owned line preserved verbatim:
      expect(out,
          contains('cylinder vol=3.0l workpressure=232.0bar description="3ℓ" o2=21%'));
      expect(plan.stats.updatedDives, 1);
      expect(plan.abortedDives, isEmpty);
    });

    test('foreign edit on a non-owned line is preserved verbatim, not '
        'overwritten', () {
      // Subsurface side has a user-edited cylinder. CCRLog has different
      // gasMixes for the same dive (the 2026-05-08 incident shape). The
      // merge must NOT overwrite Subsurface's cylinder.
      final existingText = 'duration 57:30 min\n'
          'rating 0\n'
          'divemaster ""\n'
          'buddy ""\n'
          'suit ""\n'
          'cylinder vol=11.1l workpressure=232.0bar description="user-edited" o2=32%\n';
      final existing = parseSubsurfaceFile(
        existingText,
        kind: SubsurfaceFileKind.dive,
      ).lines;
      final planner = SyncPlanner();
      final bundle = _bundle(
        diveId: _diveIdA,
        annotation: _testAnnotation(rating: 5),
      );
      final plan = planner.plan(
        ccrlogDives: [bundle],
        remoteDives: [
          ExistingRemoteDive(
            folderSegments: ['2026', '04', '19-Sun-15=18=45'],
            diveNumber: 42,
            diveFileName: 'Dive-42',
            serial: bundle.dive.dcSerial,
            recordings: [RemoteRecording(vendor: null, serial: bundle.dive.dcSerial)],
            startTime: bundle.dive.startTime,
            diveLines: existing,
          ),
        ],
        existingMaxDiveNumber: 42,
        existingTopLevel: const [],
        existingSites: const {},
      );
      expect(plan.abortedDives, isEmpty);
      const divePath = '2026/04/19-Sun-15=18=45/Dive-42';
      final out = plan.filesToWrite[divePath]!;
      // Owned rating change went through:
      expect(out, contains('rating 5'));
      // CRITICAL: user's cylinder edit is preserved byte-for-byte. The
      // mapper would have emitted three different cylinder lines from
      // _threeGasMixes(), but the merge dropped them and kept Subsurface's.
      expect(out, contains(
          'cylinder vol=11.1l workpressure=232.0bar description="user-edited" o2=32%'));
      expect(out, isNot(contains('vol=3.0l')));
    });

    test(
        'idempotent: re-plan on already-matching state writes nothing for '
        'existing dives', () {
      final bundle = _bundle(
        diveId: _diveIdA,
        annotation: _testAnnotation(rating: 3, notes: 'x'),
      );
      final mapper = CcrlogToSubsurfaceMapper();
      final mapped = mapper.mapDive(
        dive: bundle.dive,
        samples: bundle.samples,
        annotation: bundle.annotation,
        gasMixes: bundle.gasMixes,
        tanks: bundle.tanks,
        cylindersByMixIndex: bundle.cylindersByMixIndex,
        nextSubsurfaceDiveNumber: 42,
      );
      final planner = SyncPlanner();
      final plan = planner.plan(
        ccrlogDives: [bundle],
        remoteDives: [
          ExistingRemoteDive(
            folderSegments: ['2026', '04', '19-Sun-15=18=45'],
            diveNumber: 42,
            diveFileName: 'Dive-42',
            serial: bundle.dive.dcSerial,
            recordings: [RemoteRecording(vendor: null, serial: bundle.dive.dcSerial)],
            startTime: bundle.dive.startTime,
            diveLines: mapped.diveLines,
          ),
        ],
        existingMaxDiveNumber: 42,
        existingTopLevel: const [],
        existingSites: const {},
      );
      expect(plan.filesToWrite, isEmpty);
      expect(plan.stats.skippedDives, 1);
      expect(plan.stats.updatedDives, 0);
      expect(plan.abortedDives, isEmpty);
    });

    test(
        'incident replica: user-edited cylinder is preserved, never '
        'overwritten by CCRLog', () {
      final divText = File('test/fixtures/subsurface_incident_replica/Dive-697')
          .readAsStringSync();
      final existingLines =
          parseSubsurfaceFile(divText, kind: SubsurfaceFileKind.dive).lines;
      final planner = SyncPlanner();
      // Default bundle uses _threeGasMixes() — three cylinder lines, none
      // matching the fixture's single user-manually-tuned cylinder. The
      // merge must KEEP the user's cylinder and not let CCRLog's overwrite
      // it. (The 2026-05-08 incident was the OPPOSITE: full overwrite of
      // the on-disk Dive-NNN with CCRLog's emission.)
      // A note Subsurface lacks makes the merge write the file.
      final bundle = _bundle(
          diveId: _diveIdA, annotation: _testAnnotation(notes: 'A note'));
      final plan = planner.plan(
        ccrlogDives: [bundle],
        remoteDives: [
          ExistingRemoteDive(
            folderSegments: ['2026', '02', '08-Sun-09=43=19'],
            diveNumber: 697,
            diveFileName: 'Dive-697',
            serial: bundle.dive.dcSerial,
            recordings: [RemoteRecording(vendor: null, serial: bundle.dive.dcSerial)],
            startTime: bundle.dive.startTime,
            diveLines: existingLines,
          ),
        ],
        existingMaxDiveNumber: 697,
        existingTopLevel: const [],
        existingSites: const {},
      );

      // Divecomputer is NEVER staged for an existing dive — sample stream
      // is sacred.
      expect(
        plan.filesToWrite.keys
            .where((k) => k.contains('Divecomputer'))
            .toList(),
        isEmpty,
      );
      expect(plan.abortedDives, isEmpty);
      // The user's cylinder line survives byte-for-byte.
      final divePath = plan.filesToWrite.keys
          .firstWhere((k) => k.contains('Dive-697'));
      final out = plan.filesToWrite[divePath]!;
      expect(
        out,
        contains(
          'cylinder vol=3.0l workpressure=232.0bar description="user-manually-tuned" o2=18.0% he=23.0% use="diluent" depth=6.249m',
        ),
        reason: 'If this fails, the 2026-05-08 data-loss class of bug is back.',
      );
      // CCRLog's three default cylinders were NOT injected.
      expect(out, isNot(contains('"3L tank"')));
    });

    // Older Subsurface files often lack the divemaster / buddy / suit
    // lines the mapper always emits. On the real repository the merge
    // appended `divemaster ""` to 523 dives and `suit ""` to 436.
    test('empty owned lines the file lacks are not appended', () {
      final plan = _planAgainst(
        'duration 57:30 min\n'
        'rating 3\n',
        DiveAnnotation(
          diveId: _diveIdA,
          rating: 3,
          createdAt: DateTime.utc(2026, 5, 1),
          updatedAt: DateTime.utc(2026, 5, 1),
        ),
      );
      expect(plan.filesToWrite, isEmpty);
      expect(plan.stats.skippedDives, 1);
    });

    test('an owned line that reads the same is not rewritten for '
        'formatting', () {
      final plan = _planAgainst(
        'duration 57:30 min\n'
        'rating 7\n'
        'buddy "Adri , Bjorn Hack"\n'
        'airtemp 25°C\n'
        'weightsystem weight=2.376kg description="p-weight"\n'
        'weightsystem weight=0.0kg\n',
        DiveAnnotation(
          diveId: _diveIdA,
          // The read mapper clamps ratings to 1..5.
          rating: 5,
          buddies: const ['Adri', 'Bjorn Hack'],
          airTempC: 25,
          weights: const [
            Weight(weightKg: 2.376, description: 'p-weight'),
            Weight(weightKg: 0, description: ''),
          ],
          createdAt: DateTime.utc(2026, 5, 1),
          updatedAt: DateTime.utc(2026, 5, 1),
        ),
      );
      expect(plan.filesToWrite, isEmpty);
      expect(plan.stats.skippedDives, 1);
    });

    test('an edit made in CCRLog is pushed only where Subsurface has no '
        'value (#359)', () {
      final plan = _planAgainst(
        'duration 57:30 min\n'
        'divemaster ""\n'
        'buddy "Adri , Bjorn Hack"\n'
        'suit "Wetsuit"\n'
        'weightsystem weight=2.376kg description="p-weight"\n'
        'weightsystem weight=1.0kg description="belt"\n',
        DiveAnnotation(
          diveId: _diveIdA,
          divemaster: 'Robin',
          buddies: const ['Adri', 'Kim'],
          // suit cleared in CCRLog
          chill: 4,
          weights: const [
            Weight(weightKg: 2.376, description: 'p-weight'),
            Weight(weightKg: 1.5, description: 'belt'),
          ],
          createdAt: DateTime.utc(2026, 5, 1),
          updatedAt: DateTime.utc(2026, 5, 1),
        ),
      );
      const divePath = '2026/04/19-Sun-15=18=45/Dive-42';
      expect(plan.stats.updatedDives, 1);
      expect(plan.diveIdsPlanned, [_diveIdA]);
      expect(plan.filesToWrite.keys.where((k) => k.contains('Divecomputer')),
          isEmpty);
      expect(
        plan.filesToWrite[divePath],
        'duration 57:30 min\n'
        'divemaster "Robin"\n'
        'buddy "Adri , Bjorn Hack"\n'
        'suit "Wetsuit"\n'
        'weightsystem weight=2.376kg description="p-weight"\n'
        'weightsystem weight=1.0kg description="belt"\n'
        'chill 4\n',
      );
      expect(plan.abortedDives.single.conflictingLines,
          ['buddy', 'weightsystem']);
    });
  });

  // The writer only knows how to write Shearwater dives. A dive from
  // another brand (dc_family set, or a vendor that is set and isn't
  // Shearwater) is written only as the merge of CCRLog's own lines into a
  // dive Subsurface Cloud already has; one it doesn't have is left out.
  group('dives from other brands', () {
    test('another brand is a set dc_family, or a vendor that is set and '
        "isn't Shearwater", () {
      SubsurfaceDiveInput dive(String? vendor, int? family,
              [String? product]) =>
          _ccrPetrelDive(
              diveId: _diveIdA,
              dcVendor: vendor,
              dcProduct: product,
              dcFamily: family);
      expect(dive(null, null).isOtherBrand, isFalse);
      expect(dive('Shearwater', null, 'Petrel 3').isOtherBrand, isFalse);
      expect(dive('Divesoft', null, 'Liberty').isOtherBrand, isTrue);
      expect(dive(null, _libdcFamily).isOtherBrand, isTrue);
      expect(dive('Shearwater', _libdcFamily).isOtherBrand, isTrue);
      expect(dive('Garmin', -1).isOtherBrand, isTrue);
      // A Shearwater model line without the vendor (`model "Perdix 2"`)
      // splits as vendor 'Perdix', product '2'. As a copy it is Shearwater.
      expect(dive('Perdix', null, '2').isOtherBrand, isFalse);
      expect(dive('Peregrine', null, 'TX').isOtherBrand, isFalse);
      expect(dive('Perdix', null, 'Mk9').isOtherBrand, isTrue);
      expect(dive('Perdix', _libdcFamily, '2').isOtherBrand, isTrue);

      expect(const SubsurfaceDiveComputerInput(
              serial: 1, model: 3, dcVendor: null, dcFamily: null)
          .isOtherBrand, isFalse);
      expect(const SubsurfaceDiveComputerInput(
              serial: 1, model: 3, dcVendor: 'Shearwater', dcFamily: null)
          .isOtherBrand, isFalse);
      expect(const SubsurfaceDiveComputerInput(
              serial: 1, model: 0, dcVendor: 'Divesoft', dcFamily: null)
          .isOtherBrand, isTrue);
      expect(const SubsurfaceDiveComputerInput(
              serial: 1, model: 0, dcVendor: null, dcFamily: _libdcFamily)
          .isOtherBrand, isTrue);
    });

    test('the planner leaves out an other-brand dive that matches no remote '
        'dive, and counts it', () {
      for (final (vendor, family) in const [
        ('Divesoft', _libdcFamily),
        ('Garmin', -1),
      ]) {
        final plan = SyncPlanner().plan(
          ccrlogDives: [
            _bundle(
              diveId: _diveIdA,
              dcSerial: 1234567,
              dcVendor: vendor,
              dcFamily: family,
              annotation: _annotation(
                diveId: _diveIdA,
                siteName: 'Quarry North',
                siteLatitude: 52.12345,
                siteLongitude: 4.56789,
              ),
              userDiveComputers: [_diveComputer(serial: 0xb89641e4)],
            ),
          ],
          remoteDives: const [],
          existingMaxDiveNumber: 0,
          existingTopLevel: const [],
          existingSites: const {},
        );

        // Nothing at all: no Dive-NNN, Divecomputer, Site or 00-Subsurface.
        expect(plan.filesToWrite, isEmpty, reason: vendor);
        expect(plan.diveIdsPlanned, isEmpty, reason: vendor);
        expect(plan.stats.newDives, 0, reason: vendor);
        expect(plan.stats.updatedDives, 0, reason: vendor);
        expect(plan.stats.otherBrandDives, 1, reason: vendor);
      }
    });

    test('a refreshed other-brand copy that matches a remote dive gets its '
        'CCRLog-owned lines merged, and its Divecomputer file is '
        'byte-identical', () {
      final files = _fillable(_divesoftRepo());
      // A download refresh stores the decimal serial and sets dc_family;
      // its samples are libdivecomputer's, not the ones Subsurface wrote.
      final bundle = _divesoftCopy(
        diveId: _diveIdA,
        dcSerial: 1234567,
        dcFamily: _libdcFamily,
      );

      final plan = _planOn(files, [bundle]);
      final after = {...files, ...plan.filesToWrite};

      expect(plan.filesToWrite.keys,
          isNot(contains('$_divesoftFolder/Divecomputer')));
      expect(after['$_divesoftFolder/Divecomputer'],
          files['$_divesoftFolder/Divecomputer']);

      final diveText = plan.filesToWrite['$_divesoftFolder/Dive-412']!;
      expect(diveText,
          contains('notes "Cells 1 and 2 swapped after the dive"'));
      expect(diveText, contains('buddy "Sam, Robin"'));
      expect(diveText, isNot(contains('Written in Subsurface')));
      // The lines CCRLog doesn't own stay as Subsurface wrote them.
      expect(diveText, startsWith('duration 48:20 min\nrating 3\n'
          'divesiteid $_divesoftSiteHex\n'));
      expect(diveText, contains('o2=100.0% use="oxygen"'));
      // The nameless site it points to takes CCRLog's name.
      expect(plan.filesToWrite['01-Divesites/Site-$_divesoftSiteHex'],
          contains('name "Quarry North - Shore entry"'));
      // No Shearwater fingerprint or divecomputerid line for it.
      expect(after['00-Subsurface'], files['00-Subsurface']);

      expect(plan.stats.updatedDives, 1);
      expect(plan.stats.newDives, 0);
      expect(plan.stats.otherBrandDives, 0);
      expect(plan.diveIdsPlanned, [_diveIdA]);
    });

    test("an unrefreshed non-Shearwater copy (vendor 'Divesoft', dcFamily "
        'null) is treated by the same rule', () {
      final files = _fillable(_divesoftRepo());
      // The bootstrap stores the legacy hex reading of the Serial text.
      final matched = _divesoftCopy(diveId: _diveIdA, dcSerial: 0x1234567);
      final unmatched = _divesoftCopy(
        diveId: _diveIdB,
        dcSerial: 0x1234567,
        startTime: _divesoftStart + 86400,
      );

      final plan = _planOn(files, [matched, unmatched]);
      final after = {...files, ...plan.filesToWrite};

      expect(after['$_divesoftFolder/Divecomputer'],
          files['$_divesoftFolder/Divecomputer']);
      expect(plan.filesToWrite['$_divesoftFolder/Dive-412'],
          contains('notes "Cells 1 and 2 swapped after the dive"'));
      expect(after['00-Subsurface'], files['00-Subsurface']);
      // Nothing for the dive Subsurface Cloud doesn't have.
      expect(
        plan.filesToWrite.keys.where((k) => k.startsWith('2025/06/15-')),
        isEmpty,
      );
      expect(plan.diveIdsPlanned, [_diveIdA]);
      expect(plan.stats.updatedDives, 1);
      expect(plan.stats.newDives, 0);
      expect(plan.stats.otherBrandDives, 1);
    });

    test('a Shearwater dive next to them is planned as before', () {
      final files = _fillable(_divesoftRepo());
      final petrel = _bundle(
        diveId: _diveIdC,
        annotation: _testAnnotation(rating: 4, notes: 'Petrel dive'),
        userDiveComputers: [_diveComputer(serial: 0xb89641e4)],
      );

      final alone = _planOn(files, [petrel]);
      final mixed = _planOn(files, [
        // Earlier than the Petrel dive: if it were numbered, it would take
        // the Petrel dive's Dive-NNN.
        _divesoftCopy(
          diveId: _diveIdB,
          dcSerial: 1234567,
          dcFamily: _libdcFamily,
          startTime: _divesoftStart + 86400,
        ),
        petrel,
        _divesoftCopy(
          diveId: _diveIdA,
          dcSerial: 1234567,
          dcFamily: _libdcFamily,
        ),
      ]);

      expect(alone.filesToWrite.keys,
          contains('2026/04/19-Sun-15=18=45/Dive-413'));
      expect(alone.filesToWrite.keys, contains('00-Subsurface'));
      // Every file the Petrel dive writes is the same, byte for byte,
      // 00-Subsurface included.
      for (final entry in alone.filesToWrite.entries) {
        expect(mixed.filesToWrite[entry.key], entry.value, reason: entry.key);
      }
      // The only other writes are the matched copy's Dive-NNN and Site.
      expect(
        mixed.filesToWrite.keys
            .toSet()
            .difference(alone.filesToWrite.keys.toSet()),
        {
          '$_divesoftFolder/Dive-412',
          '01-Divesites/Site-$_divesoftSiteHex',
        },
      );
      expect(mixed.diveIdsPlanned, [_diveIdA, _diveIdC]);
      expect(mixed.stats.newDives, 1);
      expect(mixed.stats.updatedDives, 1);
      expect(mixed.stats.otherBrandDives, 1);
    });

    test("an unmatched copy with a vendor-less Shearwater model line "
        "('Perdix 2') is planned exactly as today, not left out", () {
      // `model "Perdix 2"` splits as vendor 'Perdix', product '2'. Before
      // brands were read, the planner ignored the vendor.
      SyncPlan planOf(CcrlogDiveBundle b) => SyncPlanner().plan(
            ccrlogDives: [b],
            remoteDives: const [],
            existingMaxDiveNumber: 0,
            existingTopLevel: const [],
            existingSites: const {},
          );
      final perdix = planOf(_bundle(
        diveId: _diveIdA,
        dcSerial: 0,
        dcVendor: 'Perdix',
        dcProduct: '2',
        userDiveComputers: [_diveComputer(serial: 0xb89641e4)],
      ));
      final asToday = planOf(_bundle(
        diveId: _diveIdA,
        dcSerial: 0,
        userDiveComputers: [_diveComputer(serial: 0xb89641e4)],
      ));

      expect(perdix.filesToWrite, isNotEmpty);
      expect(perdix.filesToWrite, asToday.filesToWrite);
      expect(perdix.diveIdsPlanned, [_diveIdA]);
      expect(perdix.stats.newDives, 1);
      expect(perdix.stats.otherBrandDives, 0);
    });

    test('an other-brand dive with dcSerial 0 is merged into a serial-less '
        'remote dive at the same start second, and left out at another', () {
      // A Divecomputer without a Serial is indexed under serial 0.
      final files = {
        ..._fillable(_divesoftRepo()),
        '$_divesoftFolder/Divecomputer': 'model "Divesoft Liberty"\n'
            'dctype CCR\n'
            'maxdepth 32.4m\n'
            '  0:00 0.0m 14.0°C sensor1=0.71bar sensor2=0.7bar\n'
            '  0:10 3.1m sensor1=0.74bar sensor2=0.73bar\n',
      };

      final same = _planOn(files, [
        _divesoftCopy(diveId: _diveIdA, dcSerial: 0, dcFamily: _libdcFamily),
      ]);
      expect(same.filesToWrite['$_divesoftFolder/Dive-412'],
          contains('notes "Cells 1 and 2 swapped after the dive"'));
      expect(same.filesToWrite.keys,
          isNot(contains('$_divesoftFolder/Divecomputer')));
      expect(same.stats.updatedDives, 1);
      expect(same.stats.otherBrandDives, 0);

      final another = _planOn(files, [
        _divesoftCopy(
          diveId: _diveIdA,
          dcSerial: 0,
          dcFamily: _libdcFamily,
          startTime: _divesoftStart + 1,
        ),
      ]);
      expect(another.filesToWrite, isEmpty);
      expect(another.stats.otherBrandDives, 1);
    });

    test('a matched other-brand dive never runs the Divecomputer line '
        'builder', () {
      // Empty cell columns under a sample count of 4: the Divecomputer
      // line builder reads them and throws. The Dive-NNN lines don't.
      final broken = _twoCellSampleSet(diveId: _diveIdA).withoutCells();
      expect(
        () => CcrlogToSubsurfaceMapper().mapDive(
          dive: _ccrPetrelDive(diveId: _diveIdA),
          samples: broken,
          annotation: null,
          gasMixes: const [],
          tanks: const [],
          cylindersByMixIndex: const {},
          nextSubsurfaceDiveNumber: 1,
        ),
        throwsRangeError,
      );

      final plan = _planOn(_fillable(_divesoftRepo()), [
        _divesoftCopy(
          diveId: _diveIdA,
          dcSerial: 1234567,
          dcFamily: _libdcFamily,
          samples: broken,
        ),
      ]);
      expect(plan.filesToWrite['$_divesoftFolder/Dive-412'],
          contains('notes "Cells 1 and 2 swapped after the dive"'));
      expect(plan.stats.updatedDives, 1);
    });

    // A libdivecomputer download keys onto Subsurface's own copy of the
    // same dive (wall-clock start, decimal serial). CCRLog holds no buddy,
    // suit or divemaster for it, and must not blank Subsurface's.
    test('a download with no annotation that matches a remote dive writes '
        'nothing, and its buddy and suit stay', () {
      final files = _divesoftRepo();

      final plan = _planOn(files, [_divesoftDownload(diveId: _diveIdB)]);
      final after = {...files, ...plan.filesToWrite};

      expect(plan.filesToWrite, isEmpty);
      expect(after['$_divesoftFolder/Dive-412'], contains('buddy "Sam"\n'));
      expect(after['$_divesoftFolder/Dive-412'],
          contains('suit "Fourth Element Argonaut"\n'));
      expect(plan.diveIdsPlanned, isEmpty);
      expect(plan.stats.skippedDives, 1);
      expect(plan.stats.updatedDives, 0);
      expect(plan.stats.otherBrandDives, 0);
    });

    test('a download with a note and no buddy merges the note and keeps '
        'buddy and suit', () {
      final now = DateTime.utc(2026, 11, 17);
      final plan = _planOn(_fillable(_divesoftRepo(), buddy: false), [
        _divesoftDownload(
          diveId: _diveIdB,
          annotation: DiveAnnotation(
            diveId: _diveIdB,
            notes: 'Logged on the boat',
            createdAt: now,
            updatedAt: now,
          ),
        ),
      ]);

      final diveText = plan.filesToWrite['$_divesoftFolder/Dive-412']!;
      expect(diveText, contains('notes "Logged on the boat"\n'));
      expect(diveText, contains('buddy "Sam"\n'));
      expect(diveText, contains('suit "Fourth Element Argonaut"\n'));
      expect(diveText, contains('divemaster ""\n'));
      expect(diveText, contains('rating 3\n'));
      expect(plan.stats.updatedDives, 1);
    });

    test('a copy and a download of the same remote dive: nothing is written '
        'and both are listed, in either order (#361)', () {
      final files = _fillable(_divesoftRepo());
      final copy = _divesoftCopy(diveId: _diveIdA, dcSerial: 0x1234567);
      final download = _divesoftDownload(diveId: _diveIdB);

      for (final bundles in [
        [copy, download],
        [download, copy],
      ]) {
        final plan = _planOn(files, bundles);
        expect(plan.filesToWrite, isEmpty);
        expect(plan.diveIdsPlanned, isEmpty);
        expect(plan.abortedDives.map((d) => (d.dive.id, d.reason)).toSet(), {
          (_diveIdA, AbortReason.ambiguousMatch),
          (_diveIdB, AbortReason.ambiguousMatch),
        });
        expect(plan.stats.abortedDives, 2);
        expect(plan.stats.otherBrandDives, 0);
      }
    });

    test("a Shearwater dive's values in Subsurface are kept too, against "
        'empty and different ones (#359)', () {
      final plan = _planAgainst(
        'duration 57:30 min\n'
        'rating 2\n'
        'divemaster ""\n'
        'buddy "Sam"\n'
        'suit "Fourth Element Argonaut"\n'
        'notes "Written in Subsurface"\n',
        _testAnnotation(notes: 'Petrel note'),
      );

      expect(plan.filesToWrite, isEmpty);
      expect(plan.abortedDives.single.conflictingLines, ['notes']);
    });

    test('a dive computer from another brand gets no divecomputerid line', () {
      final plan = SyncPlanner().plan(
        ccrlogDives: [
          _bundle(
            diveId: _diveIdA,
            userDiveComputers: [
              _diveComputer(serial: 0xb89641e4),
              const SubsurfaceDiveComputerInput(
                serial: 1234567,
                model: 0,
                dcVendor: 'Divesoft',
                dcFamily: _libdcFamily,
              ),
              const SubsurfaceDiveComputerInput(
                serial: 0x7654321,
                model: 13,
                dcVendor: 'Heinrichs Weikamp',
                dcFamily: null,
              ),
            ],
          ),
        ],
        remoteDives: const [],
        existingMaxDiveNumber: 0,
        existingTopLevel: const [],
        existingSites: const {},
      );

      final idLines = plan.filesToWrite['00-Subsurface']!
          .split('\n')
          .where((l) => l.startsWith('divecomputerid'))
          .toList();
      expect(idLines, hasLength(1));
      expect(idLines.single, contains('serial="b89641e4"'));
    });
  });

  // #384: an early build added a second Dive-NNN, numbered 1145 down to
  // 712, to 434 dive folders dated up to 2023. Numbering from the highest
  // number anywhere then put every new dive at 1146 and up.
  group('numbering new dives (#384)', () {
    String folderOf(DateTime t) {
      const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
      String two(int n) => n.toString().padLeft(2, '0');
      return '${t.year}/${two(t.month)}/${two(t.day)}-${days[t.weekday - 1]}'
          '-${two(t.hour)}=${two(t.minute)}=${two(t.second)}';
    }

    const dc = 'model "Shearwater Petrel 3"\nkeyvalue "Serial" "a1a1a1a1"\n';

    /// Dives 1..711 up to 2023, with [copies] the copies 1145..712 beside
    /// 434 of them, and dives 712..720 from 2026.
    Map<String, String> logbook({required bool copies}) {
      final files = <String, String>{};
      for (var n = 1; n <= 711; n++) {
        final folder = folderOf(
            DateTime.utc(2004, 4, 25, 10).add(Duration(days: n * 10)));
        files['$folder/Dive-$n'] = 'duration 40:00 min\n';
        files['$folder/Divecomputer'] = dc;
        if (copies && n > 711 - 434) {
          files['$folder/Dive-${712 + 711 - n}'] = 'duration 40:00 min\n';
        }
      }
      for (var n = 712; n <= 720; n++) {
        final folder = folderOf(
            DateTime.utc(2026, 1, 3, 10).add(Duration(days: (n - 712) * 7)));
        files['$folder/Dive-$n'] = 'duration 40:00 min\n';
        files['$folder/Divecomputer'] = dc;
      }
      return files;
    }

    int numberOf(SyncPlan plan, String folder) => int.parse(plan
        .filesToWrite.keys
        .firstWhere((k) => k.startsWith('$folder/Dive-'))
        .split('-')
        .last);

    test('a new dive follows the latest dive by date, not the highest '
        'number', () {
      final files = logbook(copies: false)
        // An orphan far past the logbook, as #384's copies were.
        ..['2020/01/01-Wed-10=00=01/Dive-1145'] = 'duration 40:00 min\n';
      // The fixture's last 2026 dive is dated before the new one.
      expect(files.keys.where((k) => k.startsWith('2026/04/')), isEmpty);
      final plan = _planOn(files, [_bundle(diveId: _diveIdA)]);
      expect(numberOf(plan, '2026/04/19-Sun-15=18=45'), 721);
    });

    test('numbers in doubled folders stay reserved: the walk forward from '
        '720 passes the copies 721..1145 and takes 1146', () {
      final plan = _planOn(logbook(copies: true), [_bundle(diveId: _diveIdA)]);
      expect(numberOf(plan, '2026/04/19-Sun-15=18=45'), 1146);
    });

    test('a doubled folder is no anchor, but every spelling of its number '
        'is reserved', () {
      final plan = _planOn({
        '2026/01/01-Thu-10=00=00/Dive-41': 'duration 40:00 min\n',
        '2026/01/01-Thu-10=00=00/Divecomputer': dc,
        '2026/02/01-Sun-10=00=00/Dive-042': 'duration 40:00 min\n',
        '2026/02/01-Sun-10=00=00/Dive-42': 'duration 40:00 min\n',
        '2026/02/01-Sun-10=00=00/Divecomputer': dc,
      }, [_bundle(diveId: _diveIdA)]);
      expect(numberOf(plan, '2026/04/19-Sun-15=18=45'), 43);
    });

    test("the lower number in a doubled folder is reserved too", () {
      final plan = _planOn({
        '2026/01/01-Thu-10=00=00/Dive-41': 'duration 40:00 min\n',
        '2026/01/01-Thu-10=00=00/Divecomputer': dc,
        '2026/02/01-Sun-10=00=00/Dive-42': 'duration 40:00 min\n',
        '2026/02/01-Sun-10=00=00/Dive-50': 'duration 40:00 min\n',
        '2026/02/01-Sun-10=00=00/Divecomputer': dc,
      }, [_bundle(diveId: _diveIdA)]);
      expect(numberOf(plan, '2026/04/19-Sun-15=18=45'), 43);
    });

    test('a number in a folder without a readable Divecomputer is reserved',
        () {
      final snap = RemoteSnapshot.fromFiles({
        '2026/01/01-Thu-10=00=00/Dive-41': 'duration 40:00 min\n',
        '2026/01/01-Thu-10=00=00/Divecomputer': dc,
        '2026/02/01-Sun-10=00=00/Dive-42': 'duration 40:00 min\n',
      });
      final plan = SyncPlanner().plan(
        ccrlogDives: [_bundle(diveId: _diveIdA)],
        remoteDives: snap.remoteDives,
        existingMaxDiveNumber: snap.existingMaxDiveNumber,
        existingTopLevel: snap.existingTopLevel,
        existingSites: snap.existingSites,
        existingPaths: snap.existingPaths,
      );
      expect(numberOf(plan, '2026/04/19-Sun-15=18=45'), 43);
    });

    test('two new dives in one push get consecutive numbers by date', () {
      final plan = _planOn(logbook(copies: false), [
        _bundle(diveId: _diveIdB, startTime: 1776611925 + 86400),
        _bundle(diveId: _diveIdA),
      ]);
      expect(numberOf(plan, '2026/04/19-Sun-15=18=45'), 721);
      expect(numberOf(plan, '2026/04/20-Mon-15=18=45'), 722);
    });

    test('a new dive dated before later dives follows the one before it',
        () {
      final plan = _planOn({
        '2026/01/01-Thu-10=00=00/Dive-10': 'duration 40:00 min\n',
        '2026/01/01-Thu-10=00=00/Divecomputer': dc,
        '2026/06/01-Mon-10=00=00/Dive-20': 'duration 40:00 min\n',
        '2026/06/01-Mon-10=00=00/Divecomputer': dc,
      }, [_bundle(diveId: _diveIdA)]);
      expect(numberOf(plan, '2026/04/19-Sun-15=18=45'), 11);
    });
  });

  group('a folder with more than one Dive file (#384)', () {
    const folder = '2026/04/19-Sun-15=18=45';
    const dc = 'model "Shearwater Petrel 3"\nkeyvalue "Serial" "b89641e4"\n';
    final files = {
      '$folder/Dive-481': 'duration 57:30 min\n',
      '$folder/Dive-1145': 'duration 57:30 min\n',
      '$folder/Divecomputer': dc,
    };

    test('is reported and not written to', () {
      final plan = _planOn(files, [
        _bundle(diveId: _diveIdA, annotation: _testAnnotation(notes: 'x')),
      ]);
      expect(plan.filesToWrite.keys.where((k) => k.startsWith(folder)),
          isEmpty);
      expect(plan.diveIdsPlanned, isEmpty);
      final aborted = plan.abortedDives.single;
      expect(aborted.reason, AbortReason.multipleDiveFiles);
      expect(aborted.conflictingLines, ['Dive-481', 'Dive-1145']);

      final spelled = _planOn({
        '$folder/Dive-042': 'duration 57:30 min\n',
        '$folder/Dive-42': 'duration 57:30 min\n',
        '$folder/Divecomputer': dc,
      }, [
        _bundle(diveId: _diveIdA, annotation: _testAnnotation(notes: 'x')),
      ]);
      expect(spelled.filesToWrite.keys.where((k) => k.startsWith(folder)),
          isEmpty);
      expect(spelled.abortedDives.single.conflictingLines,
          ['Dive-042', 'Dive-42']);
      expect(plan.stats.abortedDives, 1);
    });

    test('still counts as the dive, so it is not pushed again as new', () {
      final plan = _planOn(files, [_bundle(diveId: _diveIdA)]);
      expect(plan.stats.newDives, 0);
      expect(plan.filesToWrite.keys.where((k) => k.contains('/Dive-')),
          isEmpty);
    });
  });

  // #359: until sync remembers the last synced state it can't tell which
  // side changed, so a push fills in what Subsurface lacks and keeps
  // everything it has.
  group('keeps what Subsurface has (#359)', () {
    const folder = '2026/04/19-Sun-15=18=45';
    const edited = 'duration 57:30 min\n'
        'rating 2\n'
        'airtemp 20.0°C\n'
        'tags "cave"\n'
        'divemaster "Kim"\n'
        'buddy "Jo"\n'
        'suit "Drysuit"\n'
        'notes "Edited in Subsurface"\n'
        'weightsystem description="belt"\n';

    DiveAnnotation ours() => DiveAnnotation(
          diveId: _diveIdA,
          rating: 5,
          airTempC: 25,
          tags: const ['wreck'],
          divemaster: 'Robin',
          buddies: const ['Sam'],
          notes: 'Older note',
          weights: const [Weight(weightKg: 2, description: 'plate')],
          createdAt: DateTime.utc(2026, 5, 1),
          updatedAt: DateTime.utc(2026, 5, 1),
        );

    test('empty values blank nothing, and report nothing', () {
      for (final a in [null, _testAnnotation(rating: 2)]) {
        final plan = _planAgainst(edited, a ?? _testAnnotation());
        expect(plan.filesToWrite, isEmpty);
        expect(plan.abortedDives, isEmpty);
        expect(plan.diveIdsPlanned, isEmpty);
      }
    });

    test('different values are kept and reported by name', () {
      final plan = _planAgainst(edited, ours());
      expect(plan.filesToWrite, isEmpty);
      expect(plan.diveIdsPlanned, isEmpty);
      expect(plan.abortedDives.single.reason,
          AbortReason.keptSubsurfaceValue);
      expect(plan.abortedDives.single.conflictingLines, [
        'rating', 'airtemp', 'tags', 'divemaster', 'buddy', 'notes',
        'weightsystem',
      ]);
    });

    // Subsurface reads a weight with strtod and ignores the unit, so
    // `weight=2.3` is 2300 g there and in our importer (#466).
    group('a weight without a kg suffix (#466)', () {
      DiveAnnotation withWeights(List<Weight> weights) => DiveAnnotation(
            diveId: _diveIdA,
            weights: weights,
            createdAt: DateTime.utc(2026, 5, 1),
            updatedAt: DateTime.utc(2026, 5, 1),
          );

      test('equal to ours is no difference', () {
        final plan = _planAgainst(
          'duration 57:30 min\n'
          'weightsystem weight=2.3 description="p-weight"\n',
          withWeights(const [Weight(weightKg: 2.3, description: 'p-weight')]),
        );
        expect(plan.filesToWrite, isEmpty);
        expect(plan.abortedDives, isEmpty);
      });

      test('different from ours is kept and reported', () {
        final plan = _planAgainst(
          'duration 57:30 min\n'
          'weightsystem weight=2.3 description="p-weight"\n',
          withWeights(const [Weight(weightKg: 3, description: 'p-weight')]),
        );
        expect(plan.filesToWrite, isEmpty);
        expect(plan.abortedDives.single.reason,
            AbortReason.keptSubsurfaceValue);
        expect(plan.abortedDives.single.conflictingLines, ['weightsystem']);
      });

      test('that we lack is reported next to one we share', () {
        final plan = _planAgainst(
          'duration 57:30 min\n'
          'weightsystem weight=2.3 description="p-weight"\n'
          'weightsystem weight=1.0kg description="belt"\n',
          withWeights(const [Weight(weightKg: 1, description: 'belt')]),
        );
        expect(plan.filesToWrite, isEmpty);
        expect(plan.abortedDives.single.reason,
            AbortReason.keptSubsurfaceValue);
        expect(plan.abortedDives.single.conflictingLines, ['weightsystem']);
      });
    });

    test('what Subsurface lacks is filled in, next to a kept value', () {
      final plan = _planAgainst(
        'duration 57:30 min\n'
        'rating 0\n'
        'divemaster ""\n'
        'buddy "Jo"\n'
        'notes ""\n',
        ours(),
      );
      final out = plan.filesToWrite['$folder/Dive-42']!;
      expect(out, contains('rating 5\n'));
      expect(out, contains('divemaster "Robin"\n'));
      expect(out, contains('buddy "Jo"\n'));
      expect(out, contains('notes "Older note"\n'));
      expect(out, contains('weightsystem weight=2'));
      expect(plan.diveIdsPlanned, [_diveIdA]);
      expect(plan.abortedDives.single.conflictingLines, ['buddy']);
    });

    Map<String, String?> repo({String? dc, String? dive}) => {
          '$folder/Dive-42': dive ?? 'duration 57:30 min\nrating 3\n',
          '$folder/Divecomputer': dc,
        };

    const planOn = _planOnPaths;

    test('a Divecomputer with our signature and a bookmark is left alone',
        () {
      final start = DateTime.utc(2026, 4, 19, 15, 18, 45)
              .millisecondsSinceEpoch ~/
          1000;
      final snap = RemoteSnapshot.fromFiles(repo(
          dc: 'model "Shearwater Petrel 3"\n'
              'keyvalue "Serial" "b89641e4"\n'
              'event 0:00 type=20 value=1100 name="SP change"\n'
              'event 5:00 type=8 name="bookmark"\n'));
      final plan = SyncPlanner().plan(
        ccrlogDives: [
          _bundle(diveId: _diveIdA, startTime: start, gasMixes: const []),
        ],
        remoteDives: [
          snap.remoteDives.first,
        ],
        existingMaxDiveNumber: 42,
        existingTopLevel: const [],
        existingSites: const {},
        existingPaths: snap.existingPaths,
      );
      expect(plan.filesToWrite.keys.where((k) => k.endsWith('Divecomputer')),
          isEmpty);
    });

    test('a new dive never writes into a folder the remote has', () {
      for (final dc in <String?>[
        'model "Shearwater Petrel 3"\nkeyvalue "Serial" "11111111"\n',
        null, // unreadable
      ]) {
        final plan = planOn(repo(dc: dc), [_bundle(diveId: _diveIdA)]);
        expect(plan.filesToWrite.keys.where((k) => k.startsWith(folder)),
            isEmpty);
        expect(plan.abortedDives.single.reason,
            AbortReason.divecomputerProtected);
        expect(plan.diveIdsPlanned, isEmpty);
      }
    });

    test('a dive Subsurface keeps in a trip folder is not added again', () {
      final plan = planOn({
        '2026/04/18-Dahab/19-Sun-15=18=45/Dive-42': 'duration 57:30 min\n',
        '2026/04/18-Dahab/19-Sun-15=18=45/Divecomputer':
            'model "Shearwater Petrel 3"\nkeyvalue "Serial" "b89641e4"\n',
      }, [_bundle(diveId: _diveIdA)]);
      expect(plan.filesToWrite.keys.where((k) => k.contains('/Dive-')),
          isEmpty);
      expect(plan.stats.skippedDives, 1);
      expect(plan.abortedDives, isEmpty);
    });

    test('a Dive file under another spelling of its number is written there',
        () {
      final plan = planOn({
        '$folder/Dive-042': 'duration 57:30 min\n',
        '$folder/Divecomputer':
            'model "Shearwater Petrel 3"\nkeyvalue "Serial" "b89641e4"\n',
      }, [
        _bundle(diveId: _diveIdA, annotation: _testAnnotation(notes: 'x')),
      ]);
      expect(plan.filesToWrite.keys.where((k) => k.contains('/Dive')),
          ['$folder/Dive-042']);
      expect(plan.filesToWrite['$folder/Dive-042'], contains('notes "x"'));
      expect(plan.abortedDives, isEmpty);
    });

    test('a repeated line: an empty one is not filled next to a value', () {
      final plan = _planAgainst(
        'duration 57:30 min\nnotes ""\nnotes "Remote edit"\n',
        _testAnnotation(notes: 'Ours'),
      );
      expect(plan.filesToWrite, isEmpty);
      expect(plan.abortedDives.single.conflictingLines, ['notes']);

      final hidden = _planAgainst(
        'duration 57:30 min\nnotes "Ours"\nnotes "Remote edit"\n',
        _testAnnotation(notes: 'Ours'),
      );
      expect(hidden.filesToWrite, isEmpty);
      expect(hidden.abortedDives.single.conflictingLines, ['notes']);
    });

    test('a site other than the one the remote dive points to is reported',
        () {
      final plan = _planAgainst(
        'duration 57:30 min\ndivesiteid $_shoreHex\n',
        _annotation(
          diveId: _diveIdA,
          siteName: 'Quarry North - Platform',
          siteLatitude: 52.12345,
          siteLongitude: 4.56789,
        ),
        existingSites: _sharedGpsSites(),
      );
      expect(plan.abortedDives.single.conflictingLines, ['site name']);
    });

    test('two new dives in one folder: the second is not written', () {
      final plan = planOn({}, [
        _bundle(diveId: _diveIdA),
        _bundle(diveId: _diveIdB, dcSerial: 0x1234),
      ]);
      expect(plan.diveIdsPlanned, [_diveIdA]);
      expect(plan.abortedDives.single.reason,
          AbortReason.divecomputerProtected);
    });

    CcrlogDiveBundle atSite() => _bundle(
          diveId: _diveIdA,
          annotation: _annotation(
            diveId: _diveIdA,
            siteName: 'Om Sid',
            siteLatitude: 28.420550,
            siteLongitude: 34.457473,
          ),
        );

    test('a site renamed in Subsurface keeps its name and position', () {
      final plan = planOn({
        '01-Divesites/Site-0a0b0c0d': 'name "Om Sid"\ngps 28.420550 34.457473\n',
      }, [atSite()]);
      expect(plan.filesToWrite.keys.where((k) => k.startsWith('01-')), isEmpty);

      final hash = planOn({}, [atSite()])
          .filesToWrite
          .keys
          .firstWhere((k) => k.startsWith('01-'));
      final renamed =
          planOn({hash: 'name "The Wall"\ngps 1.0 2.0\n'}, [atSite()]);
      expect(renamed.filesToWrite, isNot(contains(hash)));
      expect(renamed.abortedDives.single.conflictingLines,
          ['site name', 'site position']);
      expect(renamed.diveIdsPlanned, [_diveIdA]);
    });

    test('a file that is there but unreadable is never replaced', () {
      final hash = planOn({}, [atSite()])
          .filesToWrite
          .keys
          .firstWhere((k) => k.startsWith('01-'));
      final plan = planOn({hash: null, '00-Subsurface': null}, [atSite()]);
      expect(plan.filesToWrite, isNot(contains(hash)));
      expect(plan.filesToWrite, isNot(contains('00-Subsurface')));
    });
  });

  // The planner reserves the folder and the mapper names it: if they differ,
  // a dive is written where no free folder was checked (#486).
  group('planner and mapper name the same folder (#486)', () {
    final cases = <(DateTime, int, String)>[
      // One week, so every weekday name is covered.
      (DateTime.utc(2026, 4, 13, 9, 38, 45), 705, '2026/04/13-Mon-09=38=45'),
      (DateTime.utc(2026, 4, 14, 9, 38, 45), 705, '2026/04/14-Tue-09=38=45'),
      (DateTime.utc(2026, 4, 15, 9, 38, 45), 705, '2026/04/15-Wed-09=38=45'),
      (DateTime.utc(2026, 4, 16, 9, 38, 45), 705, '2026/04/16-Thu-09=38=45'),
      (DateTime.utc(2026, 4, 17, 9, 38, 45), 705, '2026/04/17-Fri-09=38=45'),
      (DateTime.utc(2026, 4, 18, 9, 38, 45), 705, '2026/04/18-Sat-09=38=45'),
      (DateTime.utc(2026, 4, 19, 9, 38, 45), 705, '2026/04/19-Sun-09=38=45'),
      // Single digits everywhere, and dive numbers of other lengths.
      (DateTime.utc(2026, 1, 2, 3, 4, 5), 1, '2026/01/02-Fri-03=04=05'),
      (DateTime.utc(2026, 1, 2, 3, 4, 5), 12345, '2026/01/02-Fri-03=04=05'),
      // Midnight, and the seconds around New Year.
      (DateTime.utc(2026, 4, 1), 705, '2026/04/01-Wed-00=00=00'),
      (DateTime.utc(2025, 12, 31, 23, 59, 59), 7, '2025/12/31-Wed-23=59=59'),
      (DateTime.utc(2026), 8, '2026/01/01-Thu-00=00=00'),
      // Leap day, a time in the European DST gap, and the epoch and before.
      (DateTime.utc(2024, 2, 29, 12), 705, '2024/02/29-Thu-12=00=00'),
      (DateTime.utc(2026, 3, 29, 2, 30), 705, '2026/03/29-Sun-02=30=00'),
      (DateTime.utc(1970), 705, '1970/01/01-Thu-00=00=00'),
      (DateTime.utc(1969, 12, 31, 23, 59, 59), 705, '1969/12/31-Wed-23=59=59'),
    ];
    for (final (start, number, folder) in cases) {
      test('$folder, dive $number', () {
        final bundle = _bundle(
          diveId: _diveIdA,
          startTime: start.millisecondsSinceEpoch ~/ 1000,
        );
        final mapped = CcrlogToSubsurfaceMapper().mapDive(
          dive: bundle.dive,
          samples: bundle.samples,
          annotation: null,
          gasMixes: bundle.gasMixes,
          tanks: const [],
          cylindersByMixIndex: const {},
          nextSubsurfaceDiveNumber: number,
        );
        expect(mapped.folderSegments.join('/'), folder);

        // Numbers follow the last remote dive, a day before this one.
        final plan = SyncPlanner().plan(
          ccrlogDives: [bundle],
          remoteDives: [
            ExistingRemoteDive(
              folderSegments: ['1960', '01', '01-Fri-00=00=00'],
              diveNumber: number - 1,
              diveFileName: 'Dive-${number - 1}',
              serial: 1,
              recordings: [RemoteRecording(vendor: null, serial: 1)],
              startTime: bundle.dive.startTime - 86400,
              diveLines: parseSubsurfaceFile('duration 30:00 min\n',
                      kind: SubsurfaceFileKind.dive)
                  .lines,
            ),
          ],
          existingMaxDiveNumber: number - 1,
          existingTopLevel: const [],
          existingSites: const {},
        );
        expect(plan.filesToWrite.keys,
            containsAll(['$folder/Dive-$number', '$folder/Divecomputer']));
      });
    }
  });

  group('folder names and matching (#361)', () {
    const folder = '2026/04/19-Sun-15=18=45';
    const start = 1776611925;
    const petrel = 'model "Shearwater Petrel 3"\n'
        'keyvalue "Serial" "b89641e4"\n';
    const dive = 'duration 57:30 min\nbuddy ""\n';

    Map<String, String?> at(String folder, String file, [String? dc = petrel]) =>
        {'$folder/$file': dive, '$folder/Divecomputer': dc};

    CcrlogDiveBundle withBuddy({
      String id = _diveIdA,
      int startTime = start,
      int dcSerial = 0xb89641e4,
      String? dcVendor,
      int? parserVersion,
      List<SubsurfaceDiveComputerInput>? computers,
    }) =>
        _bundle(
          diveId: id,
          startTime: startTime,
          dcSerial: dcSerial,
          dcVendor: dcVendor,
          parserVersion: parserVersion,
          userDiveComputers: computers,
          annotation: DiveAnnotation(
            diveId: id,
            buddies: const ['Sam'],
            siteName: 'Om Sid',
            siteLatitude: 28.42055,
            siteLongitude: 34.457473,
            createdAt: DateTime.utc(2026, 5, 1),
            updatedAt: DateTime.utc(2026, 5, 1),
          ),
        );

    LocalDiveKey other({bool deleted = false, int startTime = start}) =>
        LocalDiveKey(
            id: _diveIdC,
            vendor: 'Shearwater',
            serial: 0xb89641e4,
            startTime: startTime,
            deleted: deleted);

    Iterable<String> diveFiles(SyncPlan plan) =>
        plan.filesToWrite.keys.where((k) => RegExp(r'^\d{4}/').hasMatch(k));

    void filledIn(SyncPlan plan, String path) {
      expect(diveFiles(plan), [path]);
      expect(plan.filesToWrite[path], contains('buddy "Sam"'));
      expect(plan.stats.updatedDives, 1);
      expect(plan.stats.newDives, 0);
      expect(plan.abortedDives, isEmpty);
    }

    void declined(SyncPlan plan) {
      expect(diveFiles(plan), isEmpty);
      expect(plan.diveIdsPlanned, isEmpty);
      expect(plan.abortedDives.single.reason,
          AbortReason.divecomputerProtected);
    }

    test('a dive in a trip gets its missing buddy filled in, in its own '
        'folder', () {
      const trip = '2026/04/18-Dahab/19-Sun-15=18=45';
      filledIn(_planOnPaths(at(trip, 'Dive-705'), [withBuddy()]),
          '$trip/Dive-705');
    });

    test('a dive in a trip filed under another month is filled in there', () {
      const trip = '2026/04/30-Dahab/05-01-Fri-08=00=00';
      final startTime =
          DateTime.utc(2026, 5, 1, 8).millisecondsSinceEpoch ~/ 1000;
      filledIn(
          _planOnPaths(
              at(trip, 'Dive-706'), [withBuddy(startTime: startTime)]),
          '$trip/Dive-706');
    });

    test('a folder with ~hex is filled in there', () {
      filledIn(_planOnPaths(at('$folder~1a2b', 'Dive-705'), [withBuddy()]),
          '$folder~1a2b/Dive-705');
    });

    test('an unnumbered dive is written to Dive', () {
      filledIn(
          _planOnPaths(at(folder, 'Dive'), [withBuddy()]), '$folder/Dive');
    });

    test('Dive-042 is written to Dive-042', () {
      filledIn(_planOnPaths(at(folder, 'Dive-042'), [withBuddy()]),
          '$folder/Dive-042');
    });

    test('a folder in a trip with two Dive files is reported, not written, '
        'and not pushed again (#384)', () {
      const trip = '2026/04/18-Dahab/19-Sun-15=18=45';
      final plan = _planOnPaths(
          {...at(trip, 'Dive'), ...at(trip, 'Dive-705')}, [withBuddy()]);
      expect(diveFiles(plan), isEmpty);
      expect(plan.diveIdsPlanned, isEmpty);
      final aborted = plan.abortedDives.single;
      expect(aborted.reason, AbortReason.multipleDiveFiles);
      expect(aborted.conflictingLines, ['Dive', 'Dive-705']);
    });

    test('a Dive file that is empty is still not replaced, under any name',
        () {
      for (final name in ['Dive', 'Dive-042', 'Dive-705']) {
        for (final text in [null, '']) {
          final plan = _planOnPaths(
              {'$folder/$name': text, '$folder/Divecomputer': petrel},
              [withBuddy()]);
          expect(plan.filesToWrite, isEmpty);
          expect(plan.abortedDives.single.reason,
              AbortReason.foreignEditConflict);
        }
      }
    });

    test('a dive 40 s apart is filled in, not pushed as new', () {
      for (final gap in [40, -40]) {
        filledIn(
            _planOnPaths(at(folder, 'Dive-705'),
                [withBuddy(startTime: start + gap, dcVendor: 'Shearwater')]),
            '$folder/Dive-705');
      }
    });

    test("a dive's second recording is enough to fill it in", () {
      filledIn(
          _planOnPaths({
            '$folder/Dive-705': dive,
            '$folder/Divecomputer-001':
                'model "Divesoft Liberty"\nkeyvalue "Serial" "77"\n',
            '$folder/Divecomputer-002': petrel,
          }, [
            withBuddy()
          ]),
          '$folder/Dive-705');
    });

    test('an unnumbered dive counts as 0 for numbering', () {
      final plan = _planOnPaths(
          at('2026/01/01-Thu-10=00=00', 'Dive'), [withBuddy()]);
      expect(diveFiles(plan), ['$folder/Dive-1', '$folder/Divecomputer']);
    });

    test('a new dive is numbered past the dives in trips', () {
      final plan = _planOnPaths(
          at('2026/01/01-Aruba/01-Thu-10=00=00', 'Dive-800'), [withBuddy()]);
      expect(diveFiles(plan), ['$folder/Dive-801', '$folder/Divecomputer']);
    });

    test('two local copies of one remote: nothing written, both '
        'ambiguousMatch', () {
      final computers = [_diveComputer(serial: 0xb89641e4)];
      final plan = _planOnPaths(
          {...at(folder, 'Dive-705'), '00-Subsurface': 'version 3\n'}, [
        withBuddy(computers: computers),
        withBuddy(id: _diveIdB, computers: computers),
      ]);
      // No Dive file, site, fingerprint or divecomputerid.
      expect(plan.filesToWrite, isEmpty);
      expect(plan.diveIdsPlanned, isEmpty);
      expect(
          plan.abortedDives.map((d) => (d.dive.id, d.reason)), unorderedEquals([
        (_diveIdA, AbortReason.ambiguousMatch),
        (_diveIdB, AbortReason.ambiguousMatch),
      ]));
      expect(plan.stats.abortedDives, 2);
    });

    test('two remotes that could be one local: nothing written, listed', () {
      final plan = _planOnPaths({
        ...at(folder, 'Dive-705'),
        ...at('2026/04/18-Dahab/19-Sun-15=18=45', 'Dive-706'),
      }, [
        withBuddy(computers: [_diveComputer(serial: 0xb89641e4)])
      ]);
      expect(plan.filesToWrite, isEmpty);
      expect(plan.abortedDives.single.reason, AbortReason.ambiguousMatch);
    });

    test('nothing of an ambiguous dive next to one that is written', () {
      final plan = _planOnPaths(at(folder, 'Dive-705'), [
        withBuddy(computers: [_diveComputer(serial: 0xb89641e4)]),
        withBuddy(id: _diveIdB),
        _bundle(diveId: _diveIdC, startTime: start + 86400, dcSerial: 0x77),
      ]);
      expect(plan.diveIdsPlanned, [_diveIdC]);
      expect(plan.filesToWrite.keys,
          unorderedEquals([...diveFiles(plan), '00-Subsurface']));
      expect(diveFiles(plan).every((k) => k.startsWith('2026/04/20-')), isTrue);
      expect(plan.filesToWrite['00-Subsurface'],
          isNot(contains('divecomputerid')));
      expect(plan.filesToWrite['00-Subsurface'],
          isNot(contains('diveid=aaaaaaaa')));
    });

    test('two copies when one is deleted: the other is listed as '
        'ambiguousMatch, the deleted one is not', () {
      final plan = _planOnPaths(at(folder, 'Dive-705'), [withBuddy()],
          otherLocalDives: [other(deleted: true)]);
      expect(plan.filesToWrite, isEmpty);
      expect(plan.abortedDives.single.dive.id, _diveIdA);
      expect(plan.abortedDives.single.reason, AbortReason.ambiguousMatch);
    });

    test('two copies when one has no samples yet: the same', () {
      final plan = _planOnPaths(at(folder, 'Dive-705'), [withBuddy()],
          otherLocalDives: [other()]);
      expect(plan.filesToWrite, isEmpty);
      expect(plan.abortedDives.single.dive.id, _diveIdA);
      expect(plan.abortedDives.single.reason, AbortReason.ambiguousMatch);
    });

    test('another local dive of another remote changes nothing', () {
      filledIn(
          _planOnPaths(at(folder, 'Dive-705'), [withBuddy()],
              otherLocalDives: [other(startTime: start + 3600)]),
          '$folder/Dive-705');
    });

    test('a null vendor is Shearwater on a download, unknown on a copy', () {
      // 40 s apart, so the vendors have to be equal.
      final files = at(folder, 'Dive-705',
          'model "Divesoft Liberty"\nkeyvalue "Serial" "1234"\n');
      SyncPlan plan(int? parserVersion) => _planOnPaths(files, [
            withBuddy(
                startTime: start + 40,
                dcSerial: 1234,
                parserVersion: parserVersion)
          ]);
      expect(plan(1).stats.newDives, 1);
      filledIn(plan(-1), '$folder/Dive-705');
      filledIn(plan(null), '$folder/Dive-705');
    });

    test('a new dive whose exact second is taken by an unreadable folder is '
        'declined', () {
      for (final f in [
        folder,
        '$folder~1a2b',
        '2026/04/18-Dahab/19-Sun-15=18=45',
        '2026/03/30-Dahab/04-19-Sun-15=18=45',
      ]) {
        declined(_planOnPaths(at(f, 'Dive-705', null), [withBuddy()]));
        declined(_planOnPaths({'$f/Dive-705': dive}, [withBuddy()]));
        declined(_planOnPaths({'$f/Divecomputer': petrel}, [withBuddy()]));
        declined(_planOnPaths({'$f/Pictures/a.jpg': null}, [withBuddy()]));
      }
    });

    test('a new dive whose exact second is taken by another recording is '
        'declined, whatever the folder is called', () {
      const otherDc = 'model "Shearwater Petrel 3"\n'
          'keyvalue "Serial" "11111111"\n';
      declined(_planOnPaths(
          at('2026/03/30-Dahab/04-19-Sun-15=18=45', 'Dive-705', otherDc),
          [withBuddy()]));
    });

    test('a new dive in a folder under an odd trip name is declined', () {
      declined(_planOnPaths(
          at('2026/04/Dahab/19-Sun-15=18=45', 'Dive-705', null),
          [withBuddy()]));
    });

    test('a new dive within 60 s of a folder without a usable recording is '
        'declined', () {
      const otherDc = 'model "Shearwater Petrel 3"\n'
          'keyvalue "Serial" "11111111"\n';
      final folders = <Map<String, String?>>[
        at(folder, 'Dive-705', null),
        at(folder, 'Dive-705', ''),
        {'$folder/Dive-705': dive},
        {'$folder/Dive-705': null, '$folder/Divecomputer': null},
        // Some readable, some not.
        {...at(folder, 'Dive-705', otherDc), '$folder/Divecomputer-001': null},
        {
          '$folder/Dive-705': dive,
          '$folder/Divecomputer-001': null,
          '$folder/Divecomputer-002': otherDc,
        },
      ];
      for (final files in folders) {
        for (final gap in [40, -40, 60, -60]) {
          declined(
              _planOnPaths(files, [withBuddy(startTime: start + gap)]));
        }
        expect(
            _planOnPaths(files, [withBuddy(startTime: start + 61)])
                .stats
                .newDives,
            1);
      }
      // A readable recording of another computer is simply another dive.
      expect(
          _planOnPaths(at(folder, 'Dive-705', otherDc),
                  [withBuddy(startTime: start + 40)])
              .stats
              .newDives,
          1);
    });

    test('a match 40 s away is not filled in when a folder without a usable '
        'recording is in the window', () {
      const neighbour = '2026/04/19-Sun-15=19=25';
      const otherDc = 'model "Shearwater Petrel 3"\n'
          'keyvalue "Serial" "11111111"\n';
      final unusable = <Map<String, String?>>[
        at(folder, 'Dive-705', null),
        at(folder, 'Dive-705', ''),
        {'$folder/Dive-705': dive},
        {...at(folder, 'Dive-705', otherDc), '$folder/Divecomputer-001': null},
      ];
      for (final files in unusable) {
        // The local dive is at the unreadable folder's second; the readable
        // dive of the same computer starts 40 s later.
        final plan = _planOnPaths(
            {...files, ...at(neighbour, 'Dive-706')}, [withBuddy()]);
        expect(diveFiles(plan), isEmpty);
        expect(plan.diveIdsPlanned, isEmpty);
        expect(plan.abortedDives.single.reason, AbortReason.ambiguousMatch);
      }
      // Within the window, not only at the exact second.
      final near = _planOnPaths({
        ...at('2026/04/19-Sun-15=18=25', 'Dive-705', null),
        ...at(neighbour, 'Dive-706'),
      }, [withBuddy()]);
      expect(diveFiles(near), isEmpty);
      expect(near.abortedDives.single.reason, AbortReason.ambiguousMatch);
    });

    test('an exact match is filled in beside a folder without a usable '
        'recording', () {
      filledIn(
          _planOnPaths({
            ...at(folder, 'Dive-705'),
            ...at('2026/04/19-Sun-15=19=25', 'Dive-706', null),
          }, [withBuddy()]),
          '$folder/Dive-705');
    });

    test("a match 40 s away is filled in when only its own folder has an "
        "unreadable recording", () {
      filledIn(
          _planOnPaths({
            ...at(folder, 'Dive-705'),
            '$folder/Divecomputer-001': null,
          }, [withBuddy(startTime: start + 40, dcVendor: 'Shearwater')]),
          '$folder/Dive-705');
    });
  });
}

/// As [_planOn], with the paths of [files] too, as the orchestrator does.
SyncPlan _planOnPaths(
  Map<String, String?> files,
  List<CcrlogDiveBundle> bundles, {
  List<LocalDiveKey> otherLocalDives = const [],
}) {
  final snap = RemoteSnapshot.fromFiles(files);
  return SyncPlanner().plan(
    ccrlogDives: bundles,
    remoteDives: snap.remoteDives,
    existingMaxDiveNumber: snap.existingMaxDiveNumber,
    existingTopLevel: snap.existingTopLevel,
    existingSites: snap.existingSites,
    existingPaths: snap.existingPaths,
    otherLocalDives: otherLocalDives,
  );
}

/// Plan [bundles] against the remote repository [files].
SyncPlan _planOn(Map<String, String> files, List<CcrlogDiveBundle> bundles) {
  final snap = RemoteSnapshot.fromFiles(files);
  return SyncPlanner().plan(
    ccrlogDives: bundles,
    remoteDives: snap.remoteDives,
    existingMaxDiveNumber: snap.existingMaxDiveNumber,
    existingTopLevel: snap.existingTopLevel,
    existingSites: snap.existingSites,
  );
}

// ── other-brand fixture ──────────────────────────────────────────────

/// Any set `dc_family`; the planner only reads whether one is set.
const _libdcFamily = 7;

/// A Divesoft Liberty dive on Subsurface Cloud, written out in the form
/// Subsurface's git writer gives one (there is no real Divesoft repository
/// among the fixtures yet). Its `Serial` is decimal text that also reads as
/// hex, and it has `SP change` events: the two things the planner's
/// Divecomputer rewrite for CCRLog-written files looks for.
const _divesoftFolder = '2025/06/14-Sat-10=12=30';
const _divesoftStart = 1749895950; // 2025-06-14T10:12:30Z
const _divesoftSiteHex = '5e1f0a77';

/// [files] with the fields [_divesoftCopy] differs in left blank, so the
/// merge has something to fill in.
Map<String, String> _fillable(Map<String, String> files, {bool buddy = true}) =>
    files.map((path, text) {
      var t = text
          .replaceAll('notes "Written in Subsurface"', 'notes ""')
          .replaceAll('name "Quarry North"', 'name ""');
      if (buddy) t = t.replaceAll('buddy "Sam"', 'buddy ""');
      return MapEntry(path, t);
    });

Map<String, String> _divesoftRepo() => {
      '00-Subsurface': 'version 3\n'
          'divecomputerid "Divesoft Liberty" deviceid=7a3c91e2 '
          'serial="1234567"\n'
          'fingerprint model=3b9f4a21 serial=0012d687 deviceid=7a3c91e2 '
          'diveid=4f2b8d10 data="5a1c33e0"\n',
      '01-Divesites/Site-$_divesoftSiteHex': 'name "Quarry North"\n'
          'description ""\n'
          'notes ""\n'
          'gps 52.123450 4.567890\n',
      '$_divesoftFolder/Dive-412': 'duration 48:20 min\n'
          'rating 3\n'
          'divesiteid $_divesoftSiteHex\n'
          'divemaster ""\n'
          'buddy "Sam"\n'
          'suit "Fourth Element Argonaut"\n'
          'notes "Written in Subsurface"\n'
          'cylinder vol=3.0l workpressure=200.0bar description="3ℓ 200 bar" '
          'o2=21.0% he=35.0% use="diluent"\n'
          'cylinder vol=3.0l workpressure=200.0bar description="3ℓ 200 bar" '
          'o2=100.0% use="oxygen"\n',
      '$_divesoftFolder/Divecomputer': 'model "Divesoft Liberty"\n'
          'deviceid 7a3c91e2\n'
          'diveid 4f2b8d10\n'
          'dctype CCR\n'
          'numberofoxygensensors 2\n'
          'maxdepth 32.4m\n'
          'meandepth 18.712m\n'
          'watertemp 9.0°C\n'
          'surfacepressure 1.012bar\n'
          'salinity 1030g/l\n'
          'keyvalue "Serial" "1234567"\n'
          'keyvalue "FW Version" "1.11.6"\n'
          'event 0:00 type=25 flags=6 name="gaschange" cylinder=0 '
          'o2=21.0% he=35.0%\n'
          'event 0:00 type=20 value=700 name="SP change"\n'
          'event 0:30 type=20 value=1300 name="SP change"\n'
          '  0:00 0.0m 14.0°C sensor1=0.71bar sensor2=0.7bar po2=0.7bar\n'
          '  0:10 3.1m sensor1=0.74bar sensor2=0.73bar\n'
          '  0:20 6.4m 13.0°C sensor1=0.78bar sensor2=0.77bar\n'
          '  0:30 9.8m sensor1=1.21bar sensor2=1.2bar po2=1.3bar\n'
          '  0:40 12.0m sensor1=1.29bar sensor2=1.3bar\n',
    };

/// CCRLog's copy of the [_divesoftRepo] dive with a new note, a second
/// buddy and a renamed site. Its samples are not the ones in the remote
/// Divecomputer file.
CcrlogDiveBundle _divesoftCopy({
  required String diveId,
  required int dcSerial,
  int? dcFamily,
  int startTime = _divesoftStart,
  SampleSet? samples,
}) {
  final now = DateTime.utc(2026, 11, 17);
  return _bundle(
    diveId: diveId,
    startTime: startTime,
    dcSerial: dcSerial,
    dcVendor: 'Divesoft',
    dcFamily: dcFamily,
    gasMixes: const [],
    samples: samples ?? _twoCellSampleSet(diveId: diveId),
    annotation: DiveAnnotation(
      diveId: diveId,
      notes: 'Cells 1 and 2 swapped after the dive',
      buddies: const ['Sam', 'Robin'],
      rating: 3,
      suit: 'Fourth Element Argonaut',
      siteName: 'Quarry North - Shore entry',
      siteLatitude: 52.12345,
      siteLongitude: 4.56789,
      createdAt: now,
      updatedAt: now,
    ),
    userDiveComputers: [
      _diveComputer(serial: 0xb89641e4),
      SubsurfaceDiveComputerInput(
        serial: dcSerial,
        model: 0,
        dcVendor: 'Divesoft',
        dcFamily: dcFamily,
      ),
    ],
  );
}

extension on SampleSet {
  /// This set with empty cell columns, shorter than [SampleSet.sampleCount].
  SampleSet withoutCells() => SampleSet(
        diveId: diveId,
        sampleCount: sampleCount,
        sampleIntervalMs: sampleIntervalMs,
        depthMeters: depthMeters,
        temperatureCelsius: temperatureCelsius,
        ppo2Bar: ppo2Bar,
        cellMv0: Float32List(0),
        cellMv1: Float32List(0),
        cellMv2: Float32List(0),
        setpointBar: setpointBar,
        cns: cns,
        decoStopDepthMeters: decoStopDepthMeters,
        decoTimeSeconds: decoTimeSeconds,
        ttsSeconds: ttsSeconds,
        gasMixIndex: gasMixIndex,
        statusFlags: statusFlags,
      );
}

/// A libdivecomputer download of the [_divesoftRepo] dive that never came
/// from Subsurface: decimal serial, the same wall-clock start, and an
/// annotation only when the diver wrote one in CCRLog.
CcrlogDiveBundle _divesoftDownload({
  required String diveId,
  DiveAnnotation? annotation,
}) =>
    _bundle(
      diveId: diveId,
      startTime: _divesoftStart,
      dcSerial: 1234567,
      dcVendor: 'Divesoft',
      dcProduct: 'Liberty',
      dcFamily: _libdcFamily,
      samples: _twoCellSampleSet(diveId: diveId),
      annotation: annotation,
      userDiveComputers: [
        const SubsurfaceDiveComputerInput(
          serial: 1234567,
          model: 0,
          dcVendor: 'Divesoft',
          dcFamily: _libdcFamily,
        ),
      ],
    );

/// Two cells and a 1.3 bar setpoint, unlike the samples in the
/// [_divesoftRepo] Divecomputer file.
SampleSet _twoCellSampleSet({required String diveId}) {
  const n = 4;
  return SampleSet(
    diveId: diveId,
    sampleCount: n,
    sampleIntervalMs: 5000,
    depthMeters: Float32List.fromList([0.0, 4.2, 8.9, 13.5]),
    temperatureCelsius: Float32List.fromList(List.filled(n, 11.0)),
    ppo2Bar: Float32List.fromList(List.filled(n, 1.28)),
    cellMv0: Float32List.fromList(List.filled(n, 61.0)),
    cellMv1: Float32List.fromList(List.filled(n, 60.5)),
    cellMv2: Float32List(n),
    setpointBar: Float32List.fromList(List.filled(n, 1.3)),
    cns: Float32List(n),
    decoStopDepthMeters: Float32List(n),
    decoTimeSeconds: Int32List(n),
    ttsSeconds: Int32List(n),
    gasMixIndex: Uint8List(n),
    statusFlags: Uint8List(n),
  );
}

/// Two distinct Subsurface sites at the exact same coordinates, as a real
/// repository has them.
const _shoreHex = 'aaaa0001';
const _platformHex = 'aaaa0002';
Map<String, List<SsLine>> _sharedGpsSites() => {
      _shoreHex: parseSubsurfaceFile(
        'name "Quarry North - Shore entry"\n'
        'description ""\n'
        'notes ""\n'
        'gps 52.123450 4.567890\n',
        kind: SubsurfaceFileKind.site,
      ).lines,
      _platformHex: parseSubsurfaceFile(
        'name "Quarry North - Platform"\n'
        'description ""\n'
        'notes ""\n'
        'gps 52.123450 4.567890\n',
        kind: SubsurfaceFileKind.site,
      ).lines,
    };

/// Plan one existing dive whose Dive-NNN on the remote is [existingText],
/// with [annotation] as CCRLog's annotation and no cylinders.
SyncPlan _planAgainst(
  String existingText,
  DiveAnnotation annotation, {
  Map<String, List<SsLine>> existingSites = const {},
}) {
  final bundle = _bundle(
    diveId: _diveIdA,
    annotation: annotation,
    gasMixes: const [],
  );
  return SyncPlanner().plan(
    ccrlogDives: [bundle],
    remoteDives: [
      ExistingRemoteDive(
        folderSegments: ['2026', '04', '19-Sun-15=18=45'],
        diveNumber: 42,
        diveFileName: 'Dive-42',
        serial: bundle.dive.dcSerial,
        recordings: [RemoteRecording(vendor: null, serial: bundle.dive.dcSerial)],
        startTime: bundle.dive.startTime,
        diveLines: parseSubsurfaceFile(
          existingText,
          kind: SubsurfaceFileKind.dive,
        ).lines,
      ),
    ],
    existingMaxDiveNumber: 42,
    existingTopLevel: const [],
    existingSites: existingSites,
  );
}

// ── helpers ──────────────────────────────────────────────────────────

// First 8 chars of these ids must be distinct — the mapper's
// fingerprint key uses `diveid=${id.substring(0, 8)}`, so two bundles
// with the same prefix collapse into one fingerprint.
const _diveIdA = 'aaaaaaaa-1111-2222-3333-444444444444';
const _diveIdB = 'bbbbbbbb-1111-2222-3333-444444444444';
const _diveIdC = 'cccccccc-1111-2222-3333-444444444444';

CcrlogDiveBundle _bundle({
  required String diveId,
  int startTime = 1776611925,
  DiveAnnotation? annotation,
  List<SubsurfaceDiveComputerInput>? userDiveComputers,
  List<DiveGasMix>? gasMixes,
  int dcSerial = 0xb89641e4,
  String? dcVendor,
  String? dcProduct,
  int? dcFamily,
  int? parserVersion,
  SampleSet? samples,
}) {
  final dive = _ccrPetrelDive(
      diveId: diveId,
      startTime: startTime,
      dcSerial: dcSerial,
      dcVendor: dcVendor,
      dcProduct: dcProduct,
      dcFamily: dcFamily,
      parserVersion: parserVersion);
  return CcrlogDiveBundle(
    dive: dive,
    samples: samples ?? _smallSampleSet(diveId: diveId),
    annotation: annotation,
    gasMixes: gasMixes ?? _threeGasMixes(),
    tanks: const [],
    cylindersByMixIndex: const {},
    userDiveComputers: userDiveComputers ?? const [],
  );
}

SubsurfaceDiveInput _ccrPetrelDive({
  required String diveId,
  int startTime = 1776611925,
  int dcSerial = 0xb89641e4,
  String? dcVendor,
  String? dcProduct,
  int? dcFamily,
  int? parserVersion,
}) {
  return SubsurfaceDiveInput(
    id: diveId,
    dcSerial: dcSerial,
    dcVendor: dcVendor,
    dcProduct: dcProduct,
    dcFamily: dcFamily,
    parserVersion: parserVersion,
    dcDiveNumber: 705,
    startTime: startTime,
    durationSeconds: 3450,
    maxDepthMm: 18000,
    diveMode: 0,
    gfLow: 50,
    gfHigh: 95,
    atmosphericPressureMbar: 1013,
    waterDensity: 1025,
    logVersion: 17,
    dcModel: 3,
    dcFirmware: 0xa3,
    configuredStackSeconds: 25200,
    stackRemainingAtStartSeconds: 10847,
    stackRemainingAtEndSeconds: 7347,
  );
}

SubsurfaceDiveComputerInput _diveComputer({required int serial}) {
  return SubsurfaceDiveComputerInput(
    serial: serial,
    model: 3,
    nickname: 'Petrel 3',
    dcVendor: 'Shearwater',
    dcFamily: null,
  );
}

DiveAnnotation _testAnnotation({int? rating, String? notes}) =>
    DiveAnnotation(
      diveId: _diveIdA,
      rating: rating,
      notes: notes,
      createdAt: DateTime.utc(2026, 5, 1),
      updatedAt: DateTime.utc(2026, 5, 1),
    );

DiveAnnotation _annotation({
  required String diveId,
  String? siteName,
  double? siteLatitude,
  double? siteLongitude,
}) {
  final now = DateTime.fromMillisecondsSinceEpoch(0);
  return DiveAnnotation(
    diveId: diveId,
    siteName: siteName,
    siteLatitude: siteLatitude,
    siteLongitude: siteLongitude,
    createdAt: now,
    updatedAt: now,
  );
}

List<DiveGasMix> _threeGasMixes() => [
      DiveGasMix(oxygenPercent: 18, heliumPercent: 23, isDiluent: true),
      DiveGasMix(oxygenPercent: 50, heliumPercent: 0, isDiluent: false),
      DiveGasMix(oxygenPercent: 99, heliumPercent: 0, isDiluent: false),
    ];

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
