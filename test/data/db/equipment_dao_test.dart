import 'dart:convert';
import 'dart:typed_data';

import 'package:ccrlogger/data/db/database.dart';
import 'package:ccrlogger/data/db/equipment_dao.dart';
import 'package:ccrlogger/data/models/equipment.dart';
import 'package:subsurface_core/data/sample_codec/column_packer.dart';
import 'package:subsurface_core/shearwater/parser/hardware.dart'
    show kShearwaterVendor;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:powersync/powersync.dart' show PowerSyncDatabase;

import '../../_helpers/host_time_zone.dart';
import '../../_helpers/powersync_test_helper.dart';

AppDatabase _db() => AppDatabase(NativeDatabase.memory());

/// Inserts a Dives row + a DiveSamples row whose per-channel blobs hold
/// the supplied Float32 series. All other channels are filled with
/// zero-blobs of the same length. Returns the dive id.
/// Inserts a dive + dive_samples row into PowerSync (where dives/samples live
/// since Phase 2.5 — NOT the Drift tables). Sample blobs are base64-encoded
/// gzipped Float32, matching how DiveDao stores them. Only the columns the
/// cell aggregation reads are populated. Returns the dive id.
Future<String> _insertDiveWithSamples(
  PowerSyncDatabase ps, {
  required String id,
  required int dcSerial,
  required DateTime startTime,
  required List<double> depthM,
  required List<double> cellMv0,
  required List<double> cellMv1,
  required List<double> cellMv2,
}) async {
  final n = depthM.length;
  assert(cellMv0.length == n && cellMv1.length == n && cellMv2.length == n);

  String packB64(List<double> xs) =>
      base64Encode(ColumnPacker.packFloat32(Float32List.fromList(xs)));

  await _insertBareDive(ps, id: id, dcSerial: dcSerial, startTime: startTime);
  await ps.execute(
    'INSERT INTO dive_samples '
    '(id, sample_count, depth_blob, cell_mv0_blob, cell_mv1_blob, '
    ' cell_mv2_blob) VALUES (?, ?, ?, ?, ?, ?)',
    [id, n, packB64(depthM), packB64(cellMv0), packB64(cellMv1),
      packB64(cellMv2)],
  );
  return id;
}

/// Inserts a minimal dives row into PowerSync (the columns the cell-window
/// query reads, plus enough to be a valid row).
Future<void> _insertBareDive(
  PowerSyncDatabase ps, {
  required String id,
  required int dcSerial,
  required DateTime startTime,
  String? dcVendor,
  int durationSeconds = 60,
  DateTime? deletedAt,
}) async {
  final startSec = startTime.millisecondsSinceEpoch ~/ 1000;
  await ps.execute(
    'INSERT INTO dives (id, dc_serial, dc_dive_number, start_time, end_time, '
    'duration_seconds, max_depth_mm, dive_mode, deco_model, '
    'atmospheric_pressure_mbar, water_density, log_version, dc_model, '
    'sample_interval_ms, gas_mixes_json, parser_version, imported_at, '
    'dc_vendor, deleted_at) '
    'VALUES (?, ?, 1, ?, ?, ?, 0, 0, 0, 1013, 1030, 1, ?, 10000, ?, 1, 0, ?, ?)',
    [id, dcSerial, startSec, startSec + 3600, durationSeconds, 0xB407, '[]',
      dcVendor, deletedAt == null ? null : deletedAt.millisecondsSinceEpoch ~/ 1000],
  );
}

void main() {
  late AppDatabase db;
  late EquipmentDao dao;
  late PowerSyncDatabase ps;
  late EquipmentDaoTestRig rig;

  setUp(() async {
    db = _db();
    rig = await openEquipmentDaoForTest(db);
    dao = rig.dao;
    ps = rig.ps;
  });

  tearDown(() async {
    await db.close();
  });

  group('DiveComputers', () {
    test('upsertDiveComputer inserts a new row', () async {
      await dao.upsertDiveComputer(
        vendor: kShearwaterVendor,
        serial: 0xB89641E4,
        model: 0xB407,
        firmwareVersion: 103,
      );
      final list = await dao.listDiveComputers();
      expect(list, hasLength(1));
      expect(list.single.serial, 0xB89641E4);
      expect(list.single.nickname, isNull);
    });

    test('upsertDiveComputer is idempotent on serial and preserves nickname',
        () async {
      await dao.upsertDiveComputer(
        vendor: kShearwaterVendor,
        serial: 1,
        model: 0xB407,
        firmwareVersion: 103,
      );
      final inserted = (await dao.listDiveComputers()).single;
      await dao.setComputerNickname(inserted.id, 'Top deck');

      // Second upsert with same serial should not clobber nickname.
      await dao.upsertDiveComputer(
        vendor: kShearwaterVendor,
        serial: 1,
        model: 0xB407,
        firmwareVersion: 104,
      );

      final list = await dao.listDiveComputers();
      expect(list, hasLength(1));
      expect(list.single.nickname, 'Top deck');
      expect(list.single.firmwareVersion, 104); // firmware does update
    });

    test('recentImportsForComputer returns recent dives sorted desc', () async {
      await dao.upsertDiveComputer(vendor: kShearwaterVendor, serial: 0xAA, model: 0xB407);

      // Dives live in PowerSync since Phase 2.5 (the Drift `dives` table is
      // empty at runtime), so seed them there via the shared helper.
      await _insertBareDive(ps,
          id: 'd1',
          dcSerial: 0xAA,
          startTime: DateTime.fromMillisecondsSinceEpoch(1000 * 1000));
      await _insertBareDive(ps,
          id: 'd2',
          dcSerial: 0xAA,
          startTime: DateTime.fromMillisecondsSinceEpoch(5000 * 1000));

      final recent = await dao.recentImportsForComputer(
          vendor: kShearwaterVendor, serial: 0xAA, limit: 10);
      expect(recent.map((d) => d.id).toList(), ['d2', 'd1']);
    });

    test('same serial under two vendors gives two rows', () async {
      final a = await dao.upsertDiveComputer(
          vendor: kShearwaterVendor, serial: 0x2a, model: 0xB407);
      final b = await dao.upsertDiveComputer(
          vendor: 'Divesoft', serial: 0x2a, model: 13);
      expect(a, isNot(b));
      expect(await dao.listDiveComputers(), hasLength(2));
      expect(
          (await dao.getDiveComputer(vendor: 'Divesoft', serial: 0x2a))!.id, b);
      expect(
          (await dao.getDiveComputer(vendor: kShearwaterVendor, serial: 0x2a))!
              .id,
          a);
    });

    test('a Shearwater computer keeps its dc_<hex> id', () async {
      final id = await dao.upsertDiveComputer(
          vendor: kShearwaterVendor, serial: 0xB89641E4, model: 0xB407);
      expect(id, 'dc_b89641e4');
      expect(EquipmentDao.diveComputerId(kShearwaterVendor, 0xB89641E4),
          'dc_b89641e4');
    });

    test('a non-Shearwater id carries the vendor slug', () async {
      expect(EquipmentDao.diveComputerId('Heinrichs Weikamp', 0x2a),
          'dc_heinrichsweikamp_2a');
      final id = await dao.upsertDiveComputer(
          vendor: 'Heinrichs Weikamp', serial: 0x2a, model: 13);
      expect(id, 'dc_heinrichsweikamp_2a');
    });

    test(
        'a row written by an old build (dc_vendor NULL) is found by a '
        'Shearwater upsert', () async {
      await ps.execute(
        'INSERT INTO dive_computers (id, owner_id, serial, model, '
        'created_at, updated_at, version, sync_status) '
        "VALUES ('dc_77', 'u', 119, 46087, 1, 1, 1, 0)",
      );
      final id = await dao.upsertDiveComputer(
          vendor: kShearwaterVendor,
          product: 'Petrel 3',
          serial: 119,
          model: 46087,
          family: 1,
          modelCode: 5);
      expect(id, 'dc_77');
      expect(await dao.listDiveComputers(), hasLength(1));
      final row =
          await ps.get("SELECT dc_vendor FROM dive_computers WHERE id = 'dc_77'");
      expect(row['dc_vendor'], kShearwaterVendor);
      expect(
          (await dao.getDiveComputer(vendor: kShearwaterVendor, serial: 119))!
              .dcProduct,
          'Petrel 3');
    });

    test('getDiveComputer maps NULL brand columns from an old build',
        () async {
      await ps.execute(
        'INSERT INTO dive_computers (id, owner_id, serial, model, '
        'created_at, updated_at, version, sync_status) '
        "VALUES ('dc_1', 'u', 1, 46087, 1, 1, 1, 0)",
      );
      final dc =
          (await dao.getDiveComputer(vendor: kShearwaterVendor, serial: 1))!;
      expect(dc.dcVendor, isNull);
      expect(dc.dcProduct, isNull);
      expect(dc.dcFamily, isNull);
      expect(dc.dcModelCode, isNull);
    });

    test('getDiveComputer maps all four brand columns when set', () async {
      await dao.upsertDiveComputer(
          vendor: 'Divesoft',
          product: 'Freedom',
          serial: 5,
          model: 13,
          family: 7,
          modelCode: 9);
      final dc = (await dao.getDiveComputer(vendor: 'Divesoft', serial: 5))!;
      expect(dc.dcVendor, 'Divesoft');
      expect(dc.dcProduct, 'Freedom');
      expect(dc.dcFamily, 7);
      expect(dc.dcModelCode, 9);
    });

    test('recentImportsForComputer for Shearwater includes NULL dc_vendor',
        () async {
      await _insertBareDive(ps,
          id: 'old',
          dcSerial: 0xAA,
          startTime: DateTime.fromMillisecondsSinceEpoch(1000 * 1000));
      await _insertBareDive(ps,
          id: 'sw',
          dcSerial: 0xAA,
          dcVendor: kShearwaterVendor,
          startTime: DateTime.fromMillisecondsSinceEpoch(2000 * 1000));
      await _insertBareDive(ps,
          id: 'other',
          dcSerial: 0xAA,
          dcVendor: 'Divesoft',
          startTime: DateTime.fromMillisecondsSinceEpoch(3000 * 1000));
      final sw = await dao.recentImportsForComputer(
          vendor: kShearwaterVendor, serial: 0xAA);
      expect(sw.map((d) => d.id).toList(), ['sw', 'old']);
      final ds =
          await dao.recentImportsForComputer(vendor: 'Divesoft', serial: 0xAA);
      expect(ds.map((d) => d.id).toList(), ['other']);
    });
  });

  group('OxygenCells', () {
    test('addCell + listCells round-trip', () async {
      final id = await dao.addCell(slot: 1, label: 'R-22D #001', installedDate: DateTime(2025, 1, 1));
      final cells = await dao.listCells();
      expect(cells, hasLength(1));
      expect(cells.single.id, id);
      expect(cells.single.slot, 1);
      expect(cells.single.label, 'R-22D #001');
    });

    test('listCells sorts active first then retired by retiredDate desc', () async {
      final a = await dao.addCell(slot: 1, label: 'old', installedDate: DateTime(2024, 1, 1));
      final b = await dao.addCell(slot: 2, label: 'active', installedDate: DateTime(2025, 1, 1));
      await dao.retireCell(a, retiredAt: DateTime(2024, 6, 1));

      final cells = await dao.listCells();
      expect(cells.map((c) => c.id).toList(), [b, a]);
    });

    test('deleteCellIfUnused succeeds when no dives overlap', () async {
      final id = await dao.addCell(slot: 1, label: 'unused', installedDate: DateTime(2030, 1, 1));
      final ok = await dao.deleteCellIfUnused(id);
      expect(ok, isTrue);
      expect(await dao.listCells(), isEmpty);
    });

    test('deleteCellIfUnused refuses when a dive falls in the cell window',
        () async {
      await dao.upsertDiveComputer(vendor: kShearwaterVendor, serial: 0xAA, model: 0xB407);
      await _insertBareDive(ps,
          id: 'd1', dcSerial: 0xAA, startTime: DateTime(2025, 6, 1));
      final id = await dao.addCell(slot: 1, installedDate: DateTime(2025, 1, 1));
      final ok = await dao.deleteCellIfUnused(id);
      expect(ok, isFalse);
      expect(await dao.listCells(), hasLength(1));
    });

    test('addCell throws SlotInUseException when slot already has active cell',
        () async {
      await dao.addCell(slot: 2, label: 'first');
      expect(
        () => dao.addCell(slot: 2, label: 'second'),
        throwsA(isA<SlotInUseException>()),
      );
    });

    test('updateCell throws SlotInUseException when target slot is occupied',
        () async {
      await dao.addCell(slot: 1, label: 'a');
      final b = await dao.addCell(slot: 2, label: 'b');
      expect(
        () => dao.updateCell(b, slot: 1),
        throwsA(isA<SlotInUseException>()),
      );
    });

    test('updateCell allows moving into a slot held only by a retired cell',
        () async {
      final retired = await dao.addCell(
        slot: 1,
        label: 'retired',
        installedDate: DateTime(2024, 1, 1),
      );
      await dao.retireCell(retired, retiredAt: DateTime(2024, 6, 1));
      final fresh = await dao.addCell(slot: 2, label: 'fresh');
      // Should not throw.
      await dao.updateCell(fresh, slot: 1);
      final updated = await dao.getCell(fresh);
      expect(updated!.slot, 1);
    });

    test('updateCell on same id with same slot does not throw', () async {
      final id = await dao.addCell(slot: 3, label: 'x');
      // Slot is unchanged → guard skipped; no exception.
      await dao.updateCell(id, label: 'renamed');
      final updated = await dao.getCell(id);
      expect(updated!.label, 'renamed');
    });

    test('deleteCellIfUnused allows delete when both dates are null (no window)',
        () async {
      await dao.upsertDiveComputer(vendor: kShearwaterVendor, serial: 0xAA, model: 0xB407);
      await db.into(db.dives).insert(DivesCompanion.insert(
        id: 'd2',
        dcSerial: 0xAA,
        dcDiveNumber: 2,
        startTime: DateTime(2025, 6, 1).millisecondsSinceEpoch ~/ 1000,
        endTime:
            DateTime(2025, 6, 1).millisecondsSinceEpoch ~/ 1000 + 3600,
        durationSeconds: 3600,
        maxDepthMm: 0,
        diveMode: 0,
        decoModel: 0,
        atmosphericPressureMbar: 1013,
        waterDensity: 1030,
        logVersion: 1,
        dcModel: 0xB407,
        sampleIntervalMs: 10000,
        gasMixesJson: '[]',
        rawBlob: Uint8List(0),
        parserVersion: 1,
        importedAt: 0,
      ));
      final id = await dao.addCell(slot: 1); // no installedDate
      final ok = await dao.deleteCellIfUnused(id);
      expect(ok, isTrue);
    });
  });

  // A cell's installed date is a real instant (local midnight of the picked
  // day); dives.start_time is the diver's clock stored as UTC.
  group('cell window and dive dates across time zones', () {
    for (final zone in [kEastZone, kWestZone]) {
      test('follow the dive\'s calendar date in ${zone.tz}', () async {
        forceTimeZone(zone);
        final cellId =
            await dao.addCell(slot: 1, installedDate: DateTime(2026, 6, 15));
        for (final (id, start) in [
          ('evening-before', DateTime.utc(2026, 6, 14, 23, 30)),
          ('early-on-the-day', DateTime.utc(2026, 6, 15, 0, 30)),
        ]) {
          await _insertDiveWithSamples(
            ps,
            id: id,
            dcSerial: 0xAA,
            startTime: start,
            depthM: [0.5, 20],
            cellMv0: [10, 40],
            cellMv1: [10, 40],
            cellMv2: [10, 40],
          );
        }

        final series = await dao.surfaceMvSeriesForCell(cellId);

        expect(series.map((p) => p.diveId), ['early-on-the-day']);
        // The chart prints the local fields of this value.
        expect(series.single.date, DateTime(2026, 6, 15, 0, 30));
      }, skip: kNoForcedZone);
    }
  });

  group('surfaceMvSeriesForCell', () {
    test('returns mean of cellMv samples below 1.0m, voted-out filtered',
        () async {
      final cellId = await dao.addCell(
        slot: 1,
        label: 'test',
        installedDate: DateTime(2025, 1, 1),
      );
      // Slot 1 → cellMv0 column.
      await _insertDiveWithSamples(
        ps,
        id: 'dive_a',
        dcSerial: 1,
        startTime: DateTime(2025, 6, 1),
        depthM: [0.0, 0.5, 5.0, 0.5, 0.0],
        cellMv0: [10.0, 11.0, 50.0, 12.0, 9.0], // surface samples avg = 10.5
        cellMv1: [0, 0, 0, 0, 0],
        cellMv2: [0, 0, 0, 0, 0],
      );

      final series = await dao.surfaceMvSeriesForCell(cellId);
      expect(series, hasLength(1));
      expect(series.single.mv, closeTo(10.5, 0.01));
      expect(series.single.diveId, 'dive_a');
    });

    test('5.0 mV is a reading, 1.0 m is no longer the surface',
        () async {
      final cellId = await dao.addCell(
        slot: 1,
        label: 'test',
        installedDate: DateTime(2025, 1, 1),
      );
      // Slot 1 → cellMv0 column.
      await _insertDiveWithSamples(
        ps,
        id: 'dive_a',
        dcSerial: 1,
        startTime: DateTime(2025, 6, 1),
        depthM: [0.0, 0.5, 1.0],
        cellMv0: [5.0, 4.9, 40.0],
        cellMv1: [0.0, 0.0, 0.0],
        cellMv2: [0.0, 0.0, 0.0],
      );

      final series = await dao.surfaceMvSeriesForCell(cellId);
      expect(series, hasLength(1));
      expect(series.single.mv, 5.0);
      expect(series.single.diveId, 'dive_a');
    });

    test('omits dives outside the cell window', () async {
      final cellId = await dao.addCell(
        slot: 1,
        label: 't',
        installedDate: DateTime(2025, 1, 1),
      );
      await dao.retireCell(cellId, retiredAt: DateTime(2025, 3, 1));

      await _insertDiveWithSamples(
        ps,
        id: 'dive_outside',
        dcSerial: 1,
        startTime: DateTime(2025, 6, 1),
        depthM: [0.0],
        cellMv0: [10.0],
        cellMv1: [0],
        cellMv2: [0],
      );

      expect(await dao.surfaceMvSeriesForCell(cellId), isEmpty);
    });

    test('omits dives whose surface samples are all voted-out', () async {
      final cellId = await dao.addCell(
        slot: 1,
        label: 't',
        installedDate: DateTime(2025, 1, 1),
      );
      await _insertDiveWithSamples(
        ps,
        id: 'dive_vo',
        dcSerial: 1,
        startTime: DateTime(2025, 6, 1),
        depthM: [0.0, 0.5, 0.0],
        cellMv0: [2.0, 3.0, 1.0], // all below 5 mV → treated as voted-out
        cellMv1: [0, 0, 0],
        cellMv2: [0, 0, 0],
      );

      expect(await dao.surfaceMvSeriesForCell(cellId), isEmpty);
    });
  });

  group('ScrubberSessions', () {
    test('addScrubberSession + listScrubberSessions round-trip', () async {
      final id = await dao.addScrubberSession(
        startedDate: DateTime(2025, 1, 1),
        mediaType: 'Sofnolime 797',
        notes: 'fresh',
      );
      final list = await dao.listScrubberSessions();
      expect(list.single.id, id);
      expect(list.single.mediaType, 'Sofnolime 797');
    });

    test('deleteScrubberSession keeps an existing owner and claims an '
        'ownerless row', () async {
      Future<String?> ownerOf(String id) async => (await ps.get(
          'SELECT owner_id FROM scrubber_sessions WHERE id = ?',
          [id]))['owner_id'] as String?;
      final a = await dao.addScrubberSession(startedDate: DateTime(2024, 1, 1));
      final b = await dao.addScrubberSession(startedDate: DateTime(2024, 2, 1));
      final c = await dao.addScrubberSession(startedDate: DateTime(2024, 3, 1));
      await ps.execute(
          'UPDATE scrubber_sessions SET owner_id = ? WHERE id IN (?, ?)',
          ['uid-a', a, b]);
      await ps.execute(
          'UPDATE scrubber_sessions SET owner_id = NULL WHERE id = ?', [c]);

      rig.session.setUserId('uid-b');
      await dao.deleteScrubberSession(a);
      rig.session.clear();
      await dao.deleteScrubberSession(b);
      rig.session.setUserId('uid-b');
      await dao.deleteScrubberSession(c);

      expect(await ownerOf(a), 'uid-a');
      expect(await ownerOf(b), 'uid-a');
      expect(await ownerOf(c), 'uid-b');
    });

    test('listScrubberSessions sorts active first then by date desc', () async {
      final old = await dao.addScrubberSession(startedDate: DateTime(2024, 1, 1));
      final active = await dao.addScrubberSession(startedDate: DateTime(2025, 1, 1));
      await dao.closeScrubberSession(old, endedAt: DateTime(2024, 6, 1));

      final list = await dao.listScrubberSessions();
      expect(list.map((s) => s.id).toList(), [active, old]);
    });

    test('applyScrubberEvents is no-op when scrubberResetAt is null', () async {
      final initial = await dao.listScrubberSessions();
      await dao.applyScrubberEvents(scrubberResetAt: null, dcSerial: 1);
      expect(await dao.listScrubberSessions(), initial);
    });

    test('applyScrubberEvents closes open session and opens a new one', () async {
      final open = await dao.addScrubberSession(startedDate: DateTime(2025, 1, 1));
      await dao.applyScrubberEvents(
        scrubberResetAt: DateTime(2025, 6, 1),
        dcSerial: 1,
      );

      final all = await dao.listScrubberSessions();
      expect(all, hasLength(2));
      final closed = all.firstWhere((s) => s.id == open);
      final fresh = all.firstWhere((s) => s.id != open);

      expect(closed.totalMinutes, isNotNull);
      expect(fresh.startedDate, DateTime(2025, 6, 1).millisecondsSinceEpoch);
    });

    test('applyScrubberEvents-closed session has accumulated minutes from dives in window',
        () async {
      final open = await dao.addScrubberSession(startedDate: DateTime(2025, 1, 1));

      // Dives live in PowerSync (the Drift `dives` table is legacy and only
      // read by the one-off migrator). Two 30-minute dives in the open
      // session's window → 60 total minutes.
      await _insertBareDive(ps,
          id: 'd1', dcSerial: 1, startTime: DateTime(2025, 2, 1),
          durationSeconds: 30 * 60);
      await _insertBareDive(ps,
          id: 'd2', dcSerial: 1, startTime: DateTime(2025, 3, 1),
          durationSeconds: 30 * 60);

      await dao.applyScrubberEvents(
        scrubberResetAt: DateTime(2025, 6, 1),
        dcSerial: 1,
      );

      final all = await dao.listScrubberSessions();
      final closed = all.firstWhere((s) => s.id == open);
      expect(closed.totalMinutes, 60);
    });

    // Regression (#267): the scrubber session detail screen showed 0 minutes
    // because accumulatedMinutesForSession read the legacy Drift `dives`
    // table, which is empty on every install since dives moved to PowerSync.
    test('accumulatedMinutesForSession sums PowerSync dives in the half-open '
        'window [session start, next session start)', () async {
      final session =
          await dao.addScrubberSession(startedDate: DateTime(2025, 1, 1));
      await dao.addScrubberSession(startedDate: DateTime(2025, 6, 1));

      Future<void> dive(String id, DateTime start, int minutes,
              {DateTime? deletedAt}) =>
          _insertBareDive(ps,
              id: id, dcSerial: 1, startTime: start,
              durationSeconds: minutes * 60, deletedAt: deletedAt);

      // Counted: starts exactly at the session start (inclusive bound)…
      await dive('at_start', DateTime.utc(2025, 1, 1), 20);
      // …and inside the window.
      await dive('inside', DateTime.utc(2025, 3, 1), 45);
      // Not counted: before the session started.
      await dive('before', DateTime.utc(2024, 12, 31), 100);
      // Not counted: starts exactly at the next session (exclusive bound).
      await dive('at_next', DateTime.utc(2025, 6, 1), 200);
      // Not counted: soft-deleted.
      await dive('deleted', DateTime.utc(2025, 4, 1), 300,
          deletedAt: DateTime(2025, 5, 1));

      expect(await dao.accumulatedMinutesForSession(session), 65);
    });

    test('accumulatedMinutesForSession uses endBoundOverride as the exclusive '
        'end', () async {
      final session =
          await dao.addScrubberSession(startedDate: DateTime(2025, 1, 1));
      await _insertBareDive(ps,
          id: 'early', dcSerial: 1, startTime: DateTime.utc(2025, 2, 1),
          durationSeconds: 30 * 60);
      await _insertBareDive(ps,
          id: 'late', dcSerial: 1, startTime: DateTime.utc(2025, 3, 1),
          durationSeconds: 40 * 60);

      // Open-ended session: every later dive counts.
      expect(await dao.accumulatedMinutesForSession(session), 70);
      // Closing at the second dive's start excludes it.
      expect(
        await dao.accumulatedMinutesForSession(session,
            endBoundOverride: DateTime(2025, 3, 1)),
        30,
      );
    });

    test('closing a pack stores its end, and later dives do not count (#503)',
        () async {
      final pack =
          await dao.addScrubberSession(startedDate: DateTime(2025, 1, 1));
      expect((await dao.getScrubberSession(pack))!.endedDate, isNull);
      await _insertBareDive(ps,
          id: 'before-end', dcSerial: 1, startTime: DateTime.utc(2025, 2, 1),
          durationSeconds: 30 * 60);
      final endedAt = DateTime(2025, 3, 1);
      await dao.closeScrubberSession(pack, endedAt: endedAt);
      await _insertBareDive(ps,
          id: 'after-end', dcSerial: 1, startTime: DateTime.utc(2025, 4, 1),
          durationSeconds: 40 * 60);

      expect((await dao.getScrubberSession(pack))!.endedDate,
          endedAt.millisecondsSinceEpoch);
      expect(await dao.accumulatedMinutesForSession(pack), 30);

      // Imported after the pack was ended, dived before it.
      await _insertBareDive(ps,
          id: 'late-import', dcSerial: 1, startTime: DateTime.utc(2025, 2, 2),
          durationSeconds: 20 * 60);
      expect(await dao.accumulatedMinutesForSession(pack), 50);
    });

    // Pack dates are real instants; dives.start_time is the diver's clock
    // stored as UTC. One dive on each side of both bounds.
    for (final zone in [kEastZone, kWestZone]) {
      Future<String> packWithDivesAroundItsBounds() async {
        final pack =
            await dao.addScrubberSession(startedDate: DateTime(2026, 6, 15, 8));
        for (final (id, start, minutes) in [
          ('before-fill', DateTime.utc(2026, 6, 15, 7, 30), 100),
          ('after-fill', DateTime.utc(2026, 6, 15, 8, 30), 20),
          ('before-end', DateTime.utc(2026, 6, 20, 7, 30), 45),
          ('after-end', DateTime.utc(2026, 6, 20, 8, 30), 200),
        ]) {
          await _insertBareDive(ps,
              id: id, dcSerial: 1, startTime: start,
              durationSeconds: minutes * 60);
        }
        return pack;
      }

      test('pack time up to the next pack follows the diver\'s clock in '
          '${zone.tz}', () async {
        forceTimeZone(zone);
        final pack = await packWithDivesAroundItsBounds();
        await dao.addScrubberSession(startedDate: DateTime(2026, 6, 20, 8));

        expect(await dao.accumulatedMinutesForSession(pack), 65);
      }, skip: kNoForcedZone);

      test('closing a pack stores the time on the diver\'s clock in '
          '${zone.tz}', () async {
        forceTimeZone(zone);
        final pack = await packWithDivesAroundItsBounds();
        await dao.closeScrubberSession(pack,
            endedAt: DateTime(2026, 6, 20, 8));

        expect((await dao.getScrubberSession(pack))!.totalMinutes, 65);
      }, skip: kNoForcedZone);
    }
  });

  group('Cylinders', () {
    test('addCylinder + listCylinders round-trip', () async {
      final id = await dao.addCylinder(
        label: 'AL40 stage',
        role: CylinderRole.bailout,
        bailoutOrder: 1,
        volumeLiters: 5.7,
        workingPressureBar: 207,
      );
      final list = await dao.listCylinders();
      expect(list, hasLength(1));
      expect(list.single.id, id);
      expect(list.single.role, 'bailout');
      expect(list.single.bailoutOrder, 1);
    });

    test('updateCylinder clears bailoutOrder when role changes away from bailout',
        () async {
      final id = await dao.addCylinder(
        label: 'BO1',
        role: CylinderRole.bailout,
        bailoutOrder: 1,
        volumeLiters: 5.0,
        workingPressureBar: 200,
      );
      await dao.updateCylinder(id, role: CylinderRole.diluent);
      final updated = (await dao.listCylinders()).single;
      expect(updated.role, 'diluent');
      expect(updated.bailoutOrder, isNull);
    });

    test('seedStandardCcrCylinders inserts O2, Diluent, Bailout #1', () async {
      await dao.seedStandardCcrCylinders();
      final list = await dao.listCylinders();
      expect(list.map((c) => c.role).toSet(),
          {'oxygen', 'diluent', 'bailout'});
      final bailout = list.firstWhere((c) => c.role == 'bailout');
      expect(bailout.bailoutOrder, 1);
    });

    test('addCylinder gives same-role cylinders added back to back distinct ids',
        () async {
      // Twenty inserts so at least two land in one millisecond (#287).
      final ids = <String>[
        for (var i = 0; i < 20; i++)
          await dao.addCylinder(
            label: 'S$i',
            role: CylinderRole.stage,
            bailoutOrder: i + 1,
            volumeLiters: 11.1,
            workingPressureBar: 207,
          ),
      ];
      expect(ids.toSet(), hasLength(20));
      expect(await dao.listCylinders(), hasLength(20));
    });

    test('addCylinder rejects unknown role', () async {
      expect(
        () => dao.addCylinder(
          label: 'x',
          role: 'rocket-fuel',
          volumeLiters: 1,
          workingPressureBar: 200,
        ),
        throwsArgumentError,
      );
    });
  });

  group('PressureMappings', () {
    test('setPressureMapping inserts and round-trips', () async {
      await dao.setPressureMapping(
        diveComputerId: 'dc1',
        channelIndex: 0,
        cylinderId: 'cyl_a',
      );
      final list = await dao.listPressureMappings('dc1');
      expect(list, hasLength(1));
      expect(list.single.cylinderId, 'cyl_a');
    });

    test('setPressureMapping updates existing row', () async {
      await dao.setPressureMapping(
        diveComputerId: 'dc1',
        channelIndex: 0,
        cylinderId: 'cyl_a',
      );
      await dao.setPressureMapping(
        diveComputerId: 'dc1',
        channelIndex: 0,
        cylinderId: 'cyl_b',
      );
      final list = await dao.listPressureMappings('dc1');
      expect(list, hasLength(1));
      expect(list.single.cylinderId, 'cyl_b');
    });

    test('setPressureMapping accepts null (unmapped)', () async {
      await dao.setPressureMapping(
        diveComputerId: 'dc1',
        channelIndex: 0,
        cylinderId: 'cyl_a',
      );
      await dao.setPressureMapping(
        diveComputerId: 'dc1',
        channelIndex: 0,
        cylinderId: null,
      );
      final list = await dao.listPressureMappings('dc1');
      expect(list.single.cylinderId, isNull);
    });
  });
}
