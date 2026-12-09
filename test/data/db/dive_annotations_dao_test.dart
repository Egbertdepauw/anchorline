import 'dart:io';

import 'package:ccrlogger/data/db/dive_annotations_dao.dart';
import 'package:subsurface_core/data/models/annotation.dart';
import 'package:ccrlogger/sync/cloud/powersync_schema.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:powersync/powersync.dart' hide SyncStatus;

import '../../_helpers/powersync_test_helper.dart';

DiveAnnotation _blank(String diveId) {
  final now = DateTime.now();
  return DiveAnnotation(
    diveId: diveId,
    createdAt: now,
    updatedAt: now,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmpDir;
  late PowerSyncDatabase db;
  late DiveAnnotationsDao dao;

  setUp(() async {
    tmpDir = await Directory.systemTemp.createTemp('ccrlogger_psync_');
    db = PowerSyncDatabase(
      schema: appSchema,
      path: p.join(tmpDir.path, 'powersync.db'),
    );
    await db.initialize();
    dao = DiveAnnotationsDao(db, FakeSessionSource());
  });

  tearDown(() async {
    await db.close();
    if (await tmpDir.exists()) {
      await tmpDir.delete(recursive: true);
    }
  });

  group('annotation CRUD', () {
    test('get returns null for an unannotated dive', () async {
      expect(await dao.get('dive_x'), isNull);
    });

    test('upsert + get round-trips all fields', () async {
      final now = DateTime.now();
      final a = DiveAnnotation(
        diveId: 'dive_a',
        siteName: 'Black Lagoon',
        siteLatitude: 51.92345,
        siteLongitude: 4.47812,
        notes: 'good viz',
        buddies: ['Alex', 'Sam'],
        tags: ['drysuit', 'training'],
        rating: 4,
        conditions: '8m viz, no current',
        createdAt: now,
        updatedAt: now,
      );
      await dao.upsert(a);
      final got = (await dao.get('dive_a'))!;
      expect(got.siteName, 'Black Lagoon');
      expect(got.siteLatitude, closeTo(51.92345, 1e-5));
      expect(got.siteLongitude, closeTo(4.47812, 1e-5));
      expect(got.notes, 'good viz');
      expect(got.buddies, ['Alex', 'Sam']);
      expect(got.tags, ['drysuit', 'training']);
      expect(got.rating, 4);
      expect(got.conditions, '8m viz, no current');
    });

    test('upsert + get round-trips Information-tab fields '
        '(env ratings, temps, weights)', () async {
      final now = DateTime.now();
      final a = DiveAnnotation(
        diveId: 'dive_info',
        rating: 3,
        visibility: 5,
        wavesize: 3,
        current: 4,
        surge: 4,
        chill: 5,
        airTempC: 24.0,
        waterTempC: 22.0,
        weights: const [
          Weight(weightKg: 1.5, description: 'onder standaard'),
          Weight(weightKg: 2.0, description: 'backplate'),
        ],
        createdAt: now,
        updatedAt: now,
      );
      await dao.upsert(a);
      final got = (await dao.get('dive_info'))!;

      expect(got.rating, 3);
      expect(got.visibility, 5);
      expect(got.wavesize, 3);
      expect(got.current, 4);
      expect(got.surge, 4);
      expect(got.chill, 5);
      expect(got.airTempC, closeTo(24.0, 1e-6));
      expect(got.waterTempC, closeTo(22.0, 1e-6));

      expect(got.weights, hasLength(2));
      expect(got.weights[0].weightKg, closeTo(1.5, 1e-6));
      expect(got.weights[0].description, 'onder standaard');
      expect(got.weights[1].weightKg, closeTo(2.0, 1e-6));
      expect(got.weights[1].description, 'backplate');
    });

    test('upsert with empty weights list stores null in column', () async {
      final now = DateTime.now();
      await dao.upsert(DiveAnnotation(
        diveId: 'dive_no_weights',
        weights: const [],
        createdAt: now,
        updatedAt: now,
      ));
      final row = await db.get(
        'SELECT weights_json FROM dive_annotations WHERE dive_id = ?',
        ['dive_no_weights'],
      );
      expect(row['weights_json'], isNull);
      // And the model round-trips as an empty list (not null).
      final got = (await dao.get('dive_no_weights'))!;
      expect(got.weights, isEmpty);
    });

    test('Information-tab fields default to null/empty when omitted',
        () async {
      final now = DateTime.now();
      await dao.upsert(DiveAnnotation(
        diveId: 'dive_blank',
        createdAt: now,
        updatedAt: now,
      ));
      final got = (await dao.get('dive_blank'))!;
      expect(got.visibility, isNull);
      expect(got.wavesize, isNull);
      expect(got.current, isNull);
      expect(got.surge, isNull);
      expect(got.chill, isNull);
      expect(got.airTempC, isNull);
      expect(got.waterTempC, isNull);
      expect(got.weights, isEmpty);
    });

    test('upsert sets created_at/updated_at to sane millis-since-epoch',
        () async {
      final before = DateTime.now().millisecondsSinceEpoch;
      await dao.upsert(_blank('dive_t'));
      final got = (await dao.get('dive_t'))!;
      final after = DateTime.now().millisecondsSinceEpoch;
      expect(got.createdAt.millisecondsSinceEpoch,
          greaterThanOrEqualTo(before - 1));
      expect(got.updatedAt.millisecondsSinceEpoch,
          inInclusiveRange(before - 1, after + 1));
    });

    test('upsert is idempotent on diveId and bumps version', () async {
      await dao
          .upsert(_blank('dive_b').copyWith(siteName: const Patch('first')));
      final v1 = (await dao.get('dive_b'))!.version;

      await dao
          .upsert(_blank('dive_b').copyWith(siteName: const Patch('second')));
      final got = (await dao.get('dive_b'))!;

      expect(got.siteName, 'second');
      expect(got.version, greaterThan(v1));
    });

    test('upsert keeps an existing owner and claims an ownerless row',
        () async {
      final session = FakeSessionSource();
      final owned = DiveAnnotationsDao(db, session);
      Future<String?> ownerOf(String id) async => (await db.get(
          'SELECT owner_id FROM dive_annotations WHERE dive_id = ?',
          [id]))['owner_id'] as String?;
      for (final id in ['an1', 'an2', 'an3']) {
        await owned.upsert(_blank(id));
      }
      await db.execute(
          'UPDATE dive_annotations SET owner_id = ? WHERE dive_id IN (?, ?)',
          ['uid-a', 'an1', 'an2']);

      session.setUserId('uid-b');
      await owned.upsert(_blank('an1').copyWith(siteName: const Patch('x')));
      session.clear();
      await owned.upsert(_blank('an2').copyWith(siteName: const Patch('x')));
      session.setUserId('uid-b');
      await owned.upsert(_blank('an3').copyWith(siteName: const Patch('x')));

      expect(await ownerOf('an1'), 'uid-a');
      expect(await ownerOf('an2'), 'uid-a');
      expect(await ownerOf('an3'), 'uid-b');
    });

    test('upsert without session leaves owner_id null in local DB', () async {
      await dao.upsert(_blank('dive_no_owner'));
      final row = await db.get(
          'SELECT owner_id FROM dive_annotations WHERE dive_id = ?',
          ['dive_no_owner']);
      expect(row['owner_id'], isNull);
    });
  });

  group('overhead switch (#417)', () {
    test('round-trips null, true and false', () async {
      await dao.upsert(_blank('n'));
      await dao.upsert(_blank('t').copyWith(overhead: const Patch(true)));
      await dao.upsert(_blank('f').copyWith(overhead: const Patch(false)));
      expect((await dao.get('n'))!.overhead, isNull);
      expect((await dao.get('t'))!.overhead, isTrue);
      expect((await dao.get('f'))!.overhead, isFalse);

      // The update path too: change each of them.
      await dao.upsert(
          (await dao.get('n'))!.copyWith(overhead: const Patch(true)));
      await dao.upsert(
          (await dao.get('t'))!.copyWith(overhead: const Patch(false)));
      await dao.upsert(
          (await dao.get('f'))!.copyWith(overhead: const Patch(null)));
      expect((await dao.get('n'))!.overhead, isTrue);
      expect((await dao.get('t'))!.overhead, isFalse);
      expect((await dao.get('f'))!.overhead, isNull);
    });

    Future<void> dive(String id, int start, {bool deleted = false}) =>
        db.execute(
          'INSERT INTO dives (id, start_time, deleted_at) VALUES (?, ?, ?)',
          [id, start, deleted ? 1 : null],
        );

    Future<void> ann(String id, String? site, bool? overhead,
        {bool deleted = false}) {
      var a = _blank(id).copyWith(
        siteName: Patch(site),
        overhead: Patch(overhead),
      );
      if (deleted) a = a.copyWith(deletedAt: Patch(DateTime.now()));
      return dao.upsert(a);
    }

    test('own value wins, set or not', () async {
      await dive('d1', 100);
      await dive('d2', 200);
      await ann('d1', 'Ressel', true);
      await ann('d2', 'Ressel', false);
      expect(await dao.effectiveOverhead('d2'), isFalse);
    });

    test('inherits from the latest earlier dive at the site; skips NULLs',
        () async {
      await dive('a', 100);
      await dive('b', 200);
      await dive('c', 300);
      await dive('d', 400);
      await dive('later', 900);
      await ann('a', 'Ressel', false);
      await ann('b', 'ressel ', true);
      await ann('c', 'Ressel', null); // never set: skipped
      await ann('d', ' RESSEL', null); // the dive asked about
      await ann('later', 'Ressel', false); // later: ignored
      expect(await dao.effectiveOverhead('d'), isTrue);
    });

    test('other sites, deleted annotations and deleted dives are ignored',
        () async {
      await dive('o', 100);
      await dive('x', 200);
      await dive('y', 300, deleted: true);
      await dive('z', 400);
      await ann('o', 'Landenouse', true);
      await ann('x', 'Ressel', true, deleted: true);
      await ann('y', 'Ressel', true);
      await ann('z', 'Ressel', null);
      expect(await dao.effectiveOverhead('z'), isFalse);
    });

    test('no site, no annotation or no dive row gives false', () async {
      await dive('p', 100);
      await dive('q', 200);
      await ann('p', 'Ressel', true);
      await ann('q', null, null);
      expect(await dao.effectiveOverhead('q'), isFalse);
      await ann('q', '  ', null);
      expect(await dao.effectiveOverhead('q'), isFalse);
      expect(await dao.effectiveOverhead('missing'), isFalse);
      await ann('nodive', 'Ressel', null);
      expect(await dao.effectiveOverhead('nodive'), isFalse);
    });
  });

  group('batch lookups', () {
    test('getAnnotationsForDives returns a map keyed by diveId', () async {
      final now = DateTime.now();
      await dao.upsert(DiveAnnotation(
          diveId: 'd1', siteName: 'A', createdAt: now, updatedAt: now));
      await dao.upsert(DiveAnnotation(
          diveId: 'd2', siteName: 'B', createdAt: now, updatedAt: now));

      final map = await dao.getAnnotationsForDives(['d1', 'd2', 'unknown']);
      expect(map.keys.toSet(), {'d1', 'd2'});
      expect(map['d1']!.siteName, 'A');
      expect(map['d2']!.siteName, 'B');
    });

    test('getAnnotationsForDives is empty for empty input', () async {
      expect(await dao.getAnnotationsForDives(const []), isEmpty);
    });
  });

  group('distinct lookups', () {
    test('distinctSiteNames / distinctBuddies / distinctTags', () async {
      final now = DateTime.now();
      await dao.upsert(DiveAnnotation(
        diveId: 'd1',
        siteName: 'Site A',
        buddies: ['Alex'],
        tags: ['drysuit'],
        createdAt: now,
        updatedAt: now,
      ));
      await dao.upsert(DiveAnnotation(
        diveId: 'd2',
        siteName: 'Site B',
        buddies: ['Alex', 'Sam'],
        tags: ['training', 'drysuit'],
        createdAt: now,
        updatedAt: now,
      ));

      expect((await dao.distinctSiteNames())..sort(), ['Site A', 'Site B']);
      expect((await dao.distinctBuddies())..sort(), ['Alex', 'Sam']);
      expect((await dao.distinctTags())..sort(), ['drysuit', 'training']);
    });
  });

  group('site coords lookup', () {
    test('getLatestSiteCoords returns most-recent stored coords', () async {
      final now = DateTime.now();
      await dao.upsert(DiveAnnotation(
        diveId: 'd1',
        siteName: 'Lagoon',
        siteLatitude: 51.0,
        siteLongitude: 4.0,
        createdAt: now.subtract(const Duration(days: 1)),
        updatedAt: now.subtract(const Duration(days: 1)),
      ));
      // Sleep briefly so the second upsert's updated_at is strictly later.
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await dao.upsert(DiveAnnotation(
        diveId: 'd2',
        siteName: 'Lagoon',
        siteLatitude: 52.5,
        siteLongitude: 5.5,
        createdAt: now,
        updatedAt: now,
      ));
      final got = await dao.getLatestSiteCoords('Lagoon');
      expect(got?.lat, closeTo(52.5, 1e-5));
      expect(got?.lon, closeTo(5.5, 1e-5));
    });

    test('getLatestSiteCoords returns null for unknown site', () async {
      expect(await dao.getLatestSiteCoords('Nowhere'), isNull);
    });

    test('distinctSiteCoords dedups by 5dp and keeps named/unnamed entries',
        () async {
      final now = DateTime.now();
      await dao.upsert(DiveAnnotation(
        diveId: 'd1',
        siteName: 'Lagoon',
        siteLatitude: 51.92345,
        siteLongitude: 4.47812,
        createdAt: now.subtract(const Duration(days: 1)),
        updatedAt: now.subtract(const Duration(days: 1)),
      ));
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await dao.upsert(DiveAnnotation(
        diveId: 'd2',
        siteName: 'Lagoon',
        siteLatitude: 51.923451, // collapses to 51.92345 at 5dp
        siteLongitude: 4.478124,
        createdAt: now,
        updatedAt: now,
      ));
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await dao.upsert(DiveAnnotation(
        diveId: 'd3',
        siteName: null,
        siteLatitude: 52.5,
        siteLongitude: 5.5,
        createdAt: now,
        updatedAt: now,
      ));

      final got = await dao.distinctSiteCoords();
      expect(got, hasLength(2));
      // Named entry sorts first; null-named entry last.
      expect(got[0].siteName, 'Lagoon');
      expect(got[0].lat, closeTo(51.92345, 1e-5));
      expect(got[0].lon, closeTo(4.47812, 1e-5));
      expect(got[1].siteName, isNull);
      expect(got[1].lat, closeTo(52.5, 1e-5));
      expect(got[1].lon, closeTo(5.5, 1e-5));
    });

    test('distinctSiteCoords skips coordless rows', () async {
      final now = DateTime.now();
      await dao.upsert(DiveAnnotation(
        diveId: 'd1',
        siteName: 'No coords',
        createdAt: now,
        updatedAt: now,
      ));
      expect(await dao.distinctSiteCoords(), isEmpty);
    });
  });
}
