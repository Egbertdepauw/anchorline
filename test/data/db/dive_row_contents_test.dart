import 'dart:convert';
import 'dart:typed_data';

import 'package:ccrlogger/data/db/database.dart';
import 'package:ccrlogger/data/db/dive_dao.dart';
import 'package:ccrlogger/sync/cloud/dives_powersync_migrator.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:powersync/powersync.dart';
import 'package:subsurface_core/data/models/dive.dart' as model;
import 'package:subsurface_core/data/models/dive_event.dart';
import 'package:subsurface_core/data/models/sample_set.dart';
import 'package:subsurface_core/data/sample_codec/event_codec.dart';
import 'package:subsurface_core/data/sample_codec/sample_codec.dart';
import 'package:subsurface_core/shearwater/parser/dive_converter.dart';
import 'package:subsurface_core/shearwater/parser/constants.dart';
import 'package:subsurface_core/shearwater/parser/hardware.dart';
import 'package:subsurface_core/shearwater/parser/parsed_dive.dart'
    show TankUsage;

import '../../_helpers/powersync_test_helper.dart';

/// Pins every column the import, the refresh and the legacy migration write
/// (#487). Each field has its own value, so two swapped columns show up.

const _id = 'd1';
const _startSeconds = 1700000000;

DateTime _utc(int ms) => DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);

/// A dive with every field set. [n] shifts the values, so `_dive(1)` differs
/// from `_dive(0)` in every column a refresh replaces.
ConvertedDive _dive(int n, {bool brand = true}) {
  Float32List f(double v) => Float32List.fromList([v + n, v + n + 0.5]);
  return ConvertedDive(
    dive: model.Dive(
      id: _id,
      dcSerial: 101 + n,
      dcDiveNumber: 201 + n,
      startTime: _utc((_startSeconds + n) * 1000 + 700),
      endTime: _utc((_startSeconds + n + 3000 + n) * 1000 + 900),
      utcOffsetMinutes: 60 + n,
      duration: Duration(seconds: 2900 + n),
      maxDepthMeters: 45.6784 + n,
      diveMode: DiveMode.values[n],
      decoModel: DecoModel.values[n + 1],
      gfLow: 30 + n,
      gfHigh: 70 + n,
      atmosphericPressureMbar: 1001 + n,
      waterDensityKgM3: 1021 + n,
      logVersion: 14 + n,
      dcModel: ShearwaterModel.values[n + 2],
      gasMixes: [
        model.DiveGasMix(
            oxygenPercent: 18 + n, heliumPercent: 45, isDiluent: true),
      ],
      tanks: [
        model.DiveTank(
          slot: 0,
          usage: TankUsage.diluent,
          name: 'DIL',
          serial: 42 + n,
          beginPressureBar: 200,
          endPressureBar: 150.5,
          pressureMaxBar: 232,
          pressureReserveBar: 50,
        ),
      ],
      sampleIntervalMs: 10000 + n,
      sensorCalibration: [0.021 + n, 0.022, 0.023],
      configuredStackSeconds: 10800 + n,
      stackRemainingAtStartSeconds: 9000 + n,
      stackRemainingAtEndSeconds: 6000 + n,
      dcVendor: brand ? 'Vendor$n' : null,
      dcProduct: brand ? 'Product$n' : null,
      dcFamily: 7,
      dcModelCode: 11 + n,
      dcFingerprint: brand ? 'abc$n' : null,
    ),
    samples: SampleSet(
      diveId: _id,
      sampleCount: 2,
      sampleIntervalMs: 10000,
      depthMeters: f(1),
      temperatureCelsius: f(2),
      ppo2Bar: f(3),
      cellMv0: f(4),
      cellMv1: f(5),
      cellMv2: f(6),
      setpointBar: f(7),
      cns: f(8),
      decoStopDepthMeters: f(9),
      decoTimeSeconds: Int32List.fromList([10 + n, 11]),
      ttsSeconds: Int32List.fromList([12 + n, 13]),
      gasMixIndex: Uint8List.fromList([0, n]),
      statusFlags: Uint8List.fromList([3 + n, 4]),
      tankPressuresBar: [f(14)],
      cellPpo2Bar: [f(15), f(16), f(17)],
    ),
    events: [DiveEvent(timeMs: 1000 + n, type: DiveEventType.bookmark)],
  );
}

/// The `dives` columns that hold the content of `_dive(n)`, without serial,
/// dive number, fingerprint and the times.
Map<String, Object?> _diveContent(int n) => {
      'utc_offset_minutes': 60 + n,
      'duration_seconds': 2900 + n,
      'max_depth_mm': 45678 + 1000 * n,
      'dive_mode': DiveMode.values[n].value,
      'deco_model': DecoModel.values[n + 1].value,
      'gf_low': 30 + n,
      'gf_high': 70 + n,
      'atmospheric_pressure_mbar': 1001 + n,
      'water_density': 1021 + n,
      'log_version': 14 + n,
      'dc_model': n + 2,
      'dc_firmware': null,
      'dc_vendor': 'Vendor$n',
      'dc_product': 'Product$n',
      'dc_family': 7,
      'dc_model_code': 11 + n,
      'sample_interval_ms': 10000 + n,
      'gas_mixes_json': '[{"o2":${18 + n},"he":45,"dil":true}]',
      'tanks_json': jsonEncode([
        {
          'slot': 0,
          'usage': TankUsage.diluent.index,
          'name': 'DIL',
          'serial': 42 + n,
          'beginBar': 200.0,
          'endBar': 150.5,
          'maxBar': 232,
          'reserveBar': 50,
        }
      ]),
      'sensor_calibration_json': jsonEncode([0.021 + n, 0.022, 0.023]),
      'configured_stack_seconds': 10800 + n,
      'stack_remaining_at_start_seconds': 9000 + n,
      'stack_remaining_at_end_seconds': 6000 + n,
    };

/// The `dive_samples` columns that hold the samples and events of `_dive(n)`.
Map<String, Object?> _sampleContent(int n) {
  final c = _dive(n);
  final b = SampleCodec.encode(c.samples);
  return {
    'sample_count': 2,
    'depth_blob': base64Encode(b['depth']!),
    'temperature_blob': base64Encode(b['temperature']!),
    'ppo2_blob': base64Encode(b['ppo2']!),
    'cell_mv0_blob': base64Encode(b['cellMv0']!),
    'cell_mv1_blob': base64Encode(b['cellMv1']!),
    'cell_mv2_blob': base64Encode(b['cellMv2']!),
    'setpoint_blob': base64Encode(b['setpoint']!),
    'cns_blob': base64Encode(b['cns']!),
    'deco_depth_blob': base64Encode(b['decoDepth']!),
    'deco_time_blob': base64Encode(b['decoTime']!),
    'tts_blob': base64Encode(b['tts']!),
    'gas_mix_idx_blob': base64Encode(b['gasMixIdx']!),
    'status_blob': base64Encode(b['status']!),
    'tank_pressures_blob': base64Encode(b['tankPressures']!),
    'cell_ppo2_blob': base64Encode(b['cellPpo2']!),
    'events_blob': base64Encode(EventCodec.encode(c.events)!),
  };
}

void main() {
  late AppDatabase db;
  late DiveDao dao;
  late PowerSyncDatabase ps;
  late FakeSessionSource session;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final rig = await openDiveDaoForTest(db);
    dao = rig.dao;
    ps = rig.ps;
    session = rig.session;
  });

  Future<Map<String, Object?>> row(String table) async =>
      Map.of(await ps.get('SELECT * FROM $table WHERE id = ?', [_id]));

  Future<ImportOutcome> import(ConvertedDive c, int version) => dao.importDive(
      converted: c, rawBlob: Uint8List(0), parserVersion: version);

  /// Runs [write] and returns a matcher for a clock value taken during it.
  Future<Matcher> during(Future<void> Function() write,
      {int unitMs = 1}) async {
    int now() => DateTime.now().millisecondsSinceEpoch ~/ unitMs;
    final before = now();
    await write();
    return inInclusiveRange(before, now());
  }

  test('an import writes every dives and dive_samples column', () async {
    final nowSeconds =
        await during(() => import(_dive(0), 5), unitMs: 1000);

    expect(await row('dives'), {
      'id': _id,
      'owner_id': 'test-user',
      'dc_serial': 101,
      'dc_dive_number': 201,
      'start_time': _startSeconds,
      'end_time': _startSeconds + 3000,
      ..._diveContent(0),
      'dc_fingerprint': 'abc0',
      'parser_version': 5,
      'imported_at': nowSeconds,
      'subsurface_uploaded_at': null,
      'deleted_at': null,
      'match_candidates_json': null,
      'version': 1,
      'sync_status': 0,
    });
    final samples = await row('dive_samples');
    expect(samples, {
      'id': _id,
      'owner_id': 'test-user',
      ..._sampleContent(0),
      'parser_version': 5,
      'dc_family': 7,
      'created_at': isA<int>(),
      'updated_at': samples['created_at'],
      'version': 1,
      'sync_status': 0,
    });
    // Milliseconds here, seconds in dives.imported_at.
    expect((samples['created_at'] as int) ~/ 1000, nowSeconds);
  });

  test('a refresh from a download replaces the content and keeps the rest',
      () async {
    await import(_dive(0), 5);
    await ps.execute(
        'UPDATE dives SET imported_at = 77, subsurface_uploaded_at = 88, '
        "deleted_at = 99, match_candidates_json = '[\"x\"]', dc_firmware = 93 "
        'WHERE id = ?',
        [_id]);
    await ps.execute(
        'UPDATE dive_samples SET created_at = 1, updated_at = 1 WHERE id = ?',
        [_id]);

    late ImportOutcome outcome;
    final nowMs =
        await during(() async => outcome = await import(_dive(1), 6));
    expect(outcome, ImportOutcome.refreshed);

    expect(await row('dives'), {
      'id': _id,
      'owner_id': 'test-user',
      'dc_serial': 102,
      'dc_dive_number': 202,
      'start_time': _startSeconds,
      'end_time': _startSeconds + 3001,
      ..._diveContent(1),
      'dc_firmware': 93,
      'dc_fingerprint': 'abc1',
      'parser_version': 6,
      'imported_at': 77,
      'subsurface_uploaded_at': 88,
      'deleted_at': 99,
      'match_candidates_json': '["x"]',
      'version': 2,
      'sync_status': 0,
    });
    expect(await row('dive_samples'), {
      'id': _id,
      'owner_id': 'test-user',
      ..._sampleContent(1),
      'parser_version': 6,
      'dc_family': 7,
      'created_at': 1,
      'updated_at': nowMs,
      'version': 2,
      'sync_status': 0,
    });
  });

  test('a re-parse keeps serial, number and fingerprint, and a missing '
      'samples row is inserted whole', () async {
    await import(_dive(0), 5);
    await ps.execute('DELETE FROM dive_samples WHERE id = ?', [_id]);

    late ImportOutcome outcome;
    final nowMs = await during(() async => outcome =
        await dao.refreshFromRawBlob(
            diveId: _id, converted: _dive(1), parserVersion: 6));
    expect(outcome, ImportOutcome.refreshed);

    final dive = await row('dives');
    expect(dive['dc_serial'], 101);
    expect(dive['dc_dive_number'], 201);
    expect(dive['dc_fingerprint'], 'abc0');
    expect({for (final k in _diveContent(1).keys) k: dive[k]}, _diveContent(1));
    expect(await row('dive_samples'), {
      'id': _id,
      'owner_id': 'test-user',
      ..._sampleContent(1),
      'parser_version': 6,
      'dc_family': 7,
      'created_at': nowMs,
      'updated_at': nowMs,
      'version': 1,
      'sync_status': 0,
    });
  });

  test('a refresh does not erase brand and fingerprint with NULL', () async {
    await import(_dive(0), 5);
    expect(await import(_dive(1, brand: false), 6), ImportOutcome.refreshed);

    final dive = await row('dives');
    expect(dive['dc_vendor'], 'Vendor0');
    expect(dive['dc_product'], 'Product0');
    expect(dive['dc_fingerprint'], 'abc0');
  });

  test('sub-second times: an import truncates start and end apart, a refresh '
      'adds the truncated length to the stored start', () async {
    // Today's behaviour (#487): with a start at .700 and an end at .200 the
    // two give an end_time one second apart. The readers deliver whole-second
    // starts, where they agree.
    final d = _dive(0);
    ConvertedDive at(int startMs, int endMs) => ConvertedDive(
          dive: model.Dive(
            id: _id,
            dcSerial: d.dive.dcSerial,
            dcDiveNumber: d.dive.dcDiveNumber,
            startTime: _utc(startMs),
            endTime: _utc(endMs),
            duration: d.dive.duration,
            maxDepthMeters: d.dive.maxDepthMeters,
            diveMode: d.dive.diveMode,
            decoModel: d.dive.decoModel,
            gfLow: d.dive.gfLow,
            gfHigh: d.dive.gfHigh,
            atmosphericPressureMbar: d.dive.atmosphericPressureMbar,
            waterDensityKgM3: d.dive.waterDensityKgM3,
            logVersion: d.dive.logVersion,
            dcModel: d.dive.dcModel,
            gasMixes: d.dive.gasMixes,
            sampleIntervalMs: d.dive.sampleIntervalMs,
          ),
          samples: d.samples,
        );
    final c = at(_startSeconds * 1000 + 700, (_startSeconds + 100) * 1000 + 200);

    await import(c, 5);
    expect((await row('dives'))['end_time'], _startSeconds + 100);
    await import(c, 6);
    expect((await row('dives'))['end_time'], _startSeconds + 99);
  });

  test('the legacy migration copies every column a legacy row can hold',
      () async {
    Uint8List blob(int v) => Uint8List.fromList([v, v + 1]);
    await db.into(db.dives).insert(DivesCompanion.insert(
          id: _id,
          dcSerial: 1,
          dcDiveNumber: 2,
          startTime: 3,
          endTime: 4,
          utcOffsetMinutes: const Value(5),
          durationSeconds: 6,
          maxDepthMm: 7,
          diveMode: 8,
          decoModel: 9,
          gfLow: const Value(10),
          gfHigh: const Value(11),
          atmosphericPressureMbar: 12,
          waterDensity: 13,
          logVersion: 14,
          dcModel: 15,
          dcFirmware: const Value(16),
          sampleIntervalMs: 17,
          gasMixesJson: '[18]',
          tanksJson: const Value('[19]'),
          sensorCalibrationJson: const Value('[20]'),
          configuredStackSeconds: const Value(21),
          stackRemainingAtStartSeconds: const Value(22),
          stackRemainingAtEndSeconds: const Value(23),
          rawBlob: blob(24),
          parserVersion: 25,
          importedAt: 26,
          subsurfaceUploadedAt: const Value(27),
          deletedAt: const Value(28),
        ));
    await db.into(db.diveSamples).insert(DiveSamplesCompanion.insert(
          diveId: _id,
          sampleCount: 2,
          depthBlob: blob(31),
          temperatureBlob: blob(32),
          ppo2Blob: blob(33),
          cellMv0Blob: blob(34),
          cellMv1Blob: blob(35),
          cellMv2Blob: blob(36),
          setpointBlob: blob(37),
          cnsBlob: blob(38),
          decoDepthBlob: blob(39),
          decoTimeBlob: blob(40),
          ttsBlob: blob(41),
          gasMixIdxBlob: blob(42),
          statusBlob: blob(43),
          tankPressuresBlob: Value(blob(44)),
        ));

    final nowMs = await during(
        () => DivesPowerSyncMigrator(db, ps, session).migrate());

    expect(await row('dives'), {
      'id': _id,
      'owner_id': 'test-user',
      'dc_serial': 1,
      'dc_dive_number': 2,
      'start_time': 3,
      'end_time': 4,
      'utc_offset_minutes': 5,
      'duration_seconds': 6,
      'max_depth_mm': 7,
      'dive_mode': 8,
      'deco_model': 9,
      'gf_low': 10,
      'gf_high': 11,
      'atmospheric_pressure_mbar': 12,
      'water_density': 13,
      'log_version': 14,
      'dc_model': 15,
      'dc_firmware': 16,
      // The legacy tables were no longer written when these came in.
      'dc_vendor': null,
      'dc_product': null,
      'dc_family': null,
      'dc_model_code': null,
      'dc_fingerprint': null,
      'match_candidates_json': null,
      'sample_interval_ms': 17,
      'gas_mixes_json': '[18]',
      'tanks_json': '[19]',
      'sensor_calibration_json': '[20]',
      'configured_stack_seconds': 21,
      'stack_remaining_at_start_seconds': 22,
      'stack_remaining_at_end_seconds': 23,
      'parser_version': 25,
      'imported_at': 26,
      'subsurface_uploaded_at': 27,
      'deleted_at': 28,
      'version': 1,
      'sync_status': 0,
    });
    String b64(int v) => base64Encode(blob(v));
    expect(await row('dive_samples'), {
      'id': _id,
      'owner_id': 'test-user',
      'sample_count': 2,
      'depth_blob': b64(31),
      'temperature_blob': b64(32),
      'ppo2_blob': b64(33),
      'cell_mv0_blob': b64(34),
      'cell_mv1_blob': b64(35),
      'cell_mv2_blob': b64(36),
      'setpoint_blob': b64(37),
      'cns_blob': b64(38),
      'deco_depth_blob': b64(39),
      'deco_time_blob': b64(40),
      'tts_blob': b64(41),
      'gas_mix_idx_blob': b64(42),
      'status_blob': b64(43),
      'tank_pressures_blob': b64(44),
      'cell_ppo2_blob': null,
      'events_blob': null,
      // The dive's own version. It was NULL until #506, and the server only
      // protects a samples row that has a version.
      'parser_version': 25,
      'dc_family': null,
      'created_at': nowMs,
      'updated_at': nowMs,
      'version': 1,
      'sync_status': 0,
    });
    final queued = [
      for (final r in await ps.getAll('SELECT data FROM ps_crud ORDER BY id'))
        (jsonDecode(r['data'] as String) as Map)['data'] as Map,
    ];
    // The upload payload names no NULL column, so listing one changes nothing.
    expect(queued.first.containsKey('dc_vendor'), isFalse);
    expect(queued.last.containsKey('dc_family'), isFalse);
  });
}
