import 'dart:typed_data';

import 'package:ccrlogger/data/db/database.dart';
import 'package:ccrlogger/sync/cloud/ccrlogger_backend_connector.dart';
import 'package:ccrlogger/sync/cloud/dives_powersync_migrator.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:powersync/powersync.dart';

import '../../_helpers/powersync_test_helper.dart';

final _legacyBlob = Uint8List.fromList([1, 2, 3]);
final _newerBlob = Uint8List.fromList([9, 8, 7, 6]);

class _RecordingUploader implements SupabaseRestUploader {
  final upserts = <String, Map<String, dynamic>>{};

  @override
  Future<void> upsert(String table, Map<String, dynamic> data) async =>
      upserts[table] = data;

  @override
  Future<void> update(String table, String id, Map<String, dynamic> data) =>
      throw StateError('unexpected update of $table');

  @override
  Future<void> delete(String table, String id) =>
      throw StateError('unexpected delete from $table');
}

void main() {
  late AppDatabase db;
  late PowerSyncDatabase ps;
  late DivesPowerSyncMigrator migrator;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    ps = await openPowerSyncForTest();
    migrator = DivesPowerSyncMigrator(
        db, ps, FakeSessionSource()..setUserId('test-user'));
  });

  /// A dive as a pre-2.5 build stored it: metadata, samples and raw blob all
  /// in the legacy Drift tables.
  Future<void> insertLegacyDive(String id,
      {bool withSamples = true, int parserVersion = 1}) async {
    await db.into(db.dives).insert(DivesCompanion.insert(
          id: id,
          dcSerial: 1,
          dcDiveNumber: 1,
          startTime: 1000,
          endTime: 2000,
          durationSeconds: 1000,
          maxDepthMm: 10000,
          diveMode: 0,
          decoModel: 0,
          atmosphericPressureMbar: 1013,
          waterDensity: 1025,
          logVersion: 17,
          dcModel: 0,
          sampleIntervalMs: 10000,
          gasMixesJson: '[]',
          rawBlob: _legacyBlob,
          parserVersion: parserVersion,
          importedAt: 1000,
        ));
    if (!withSamples) return;
    final empty = Uint8List(0);
    await db.into(db.diveSamples).insert(DiveSamplesCompanion.insert(
          diveId: id,
          sampleCount: 0,
          depthBlob: empty,
          temperatureBlob: empty,
          ppo2Blob: empty,
          cellMv0Blob: empty,
          cellMv1Blob: empty,
          cellMv2Blob: empty,
          setpointBlob: empty,
          cnsBlob: empty,
          decoDepthBlob: empty,
          decoTimeBlob: empty,
          ttsBlob: empty,
          gasMixIdxBlob: empty,
          statusBlob: empty,
          tankPressuresBlob: const Value(null),
        ));
  }

  Future<Map<String, Uint8List>> storedBlobs() async => {
        for (final r in await db.select(db.diveRawBlobs).get())
          r.diveId: r.rawBlob,
      };

  Future<List<String>> psIds(String table) async => [
        for (final r in await ps.getAll('SELECT id FROM $table ORDER BY id'))
          r['id'] as String,
      ];

  test('a first run copies dive, samples and raw blob', () async {
    await insertLegacyDive('d1');
    await insertLegacyDive('d2');

    expect(await migrator.migrate(), 2);

    expect(await psIds('dives'), ['d1', 'd2']);
    expect(await psIds('dive_samples'), ['d1', 'd2']);
    expect(await storedBlobs(), {'d1': _legacyBlob, 'd2': _legacyBlob});
    expect(await db.select(db.dives).get(), hasLength(2),
        reason: 'the legacy tables stay');
    expect(await db.select(db.diveSamples).get(), hasLength(2));
  });

  // A download, and a Subsurface copy.
  for (final version in [1, -1]) {
    test('the upload of a migrated dive carries parser version $version in '
        'both rows', () async {
      await insertLegacyDive('d1', parserVersion: version);
      await migrator.migrate();

      final uploader = _RecordingUploader();
      await CcrloggerBackendConnector.forTesting(
        sessions: FakeSessionSource()..setUserId('test-user'),
        uploader: uploader,
      ).uploadData(ps);

      // The server's keep_newer_samples trigger protects a samples row only
      // by its own version (#506).
      expect(uploader.upserts['dives']!['parser_version'], version);
      expect(uploader.upserts['dive_samples']!['parser_version'], version);
    });
  }

  test('a run stopped before the blob write is completed by the next one',
      () async {
    await insertLegacyDive('d1');
    await migrator.migrate();
    // What a kill between the PowerSync commit and the blob write leaves.
    await db.delete(db.diveRawBlobs).go();

    expect(await migrator.migrate(), 0, reason: 'the dive itself is there');

    expect(await storedBlobs(), {'d1': _legacyBlob});
    expect(await psIds('dives'), ['d1']);
  });

  test('a second run changes nothing', () async {
    await insertLegacyDive('d1');
    await migrator.migrate();
    final crud = await ps.getAll('SELECT * FROM ps_crud');

    expect(await migrator.migrate(), 0);

    expect(await storedBlobs(), {'d1': _legacyBlob});
    expect(await ps.getAll('SELECT * FROM ps_crud'), crud,
        reason: 'nothing new is queued for upload');
  });

  test('a newer local blob is kept, whether or not the dive was migrated',
      () async {
    await insertLegacyDive('d1');
    await db.into(db.diveRawBlobs).insert(
        DiveRawBlobsCompanion.insert(diveId: 'd1', rawBlob: _newerBlob));

    expect(await migrator.migrate(), 1);
    expect(await storedBlobs(), {'d1': _newerBlob});

    expect(await migrator.migrate(), 0);
    expect(await storedBlobs(), {'d1': _newerBlob});
  });

  test('the blob of a legacy dive without samples is kept too', () async {
    await insertLegacyDive('d1', withSamples: false);

    expect(await migrator.migrate(), 0);

    expect(await psIds('dives'), isEmpty);
    expect(await storedBlobs(), {'d1': _legacyBlob});
  });

  test('a failing blob write does not stop the dive or the launch', () async {
    await insertLegacyDive('d1');
    await db.customStatement('DROP TABLE dive_raw_blobs');

    expect(await migrator.migrate(), 1);
    expect(await psIds('dives'), ['d1']);

    await db.createMigrator().createTable(db.diveRawBlobs);
    expect(await migrator.migrate(), 0);
    expect(await storedBlobs(), {'d1': _legacyBlob},
        reason: 'the next launch retries');
  });
}
