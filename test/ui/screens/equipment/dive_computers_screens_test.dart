import 'dart:io';
import 'dart:typed_data';

import 'package:ccrlogger/data/db/database.dart';
import 'package:ccrlogger/data/db/dive_dao.dart';
import 'package:ccrlogger/data/db/equipment_dao.dart';
import 'package:ccrlogger/shearwater/parser/dive_parser.dart';
import 'package:ccrlogger/ui/screens/equipment/dive_computer_detail_screen.dart';
import 'package:ccrlogger/ui/screens/equipment/dive_computers_list_screen.dart';
import 'package:ccrlogger/ui/util/format.dart';
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:subsurface_core/shearwater/parser/dive_converter.dart';
import 'package:subsurface_core/shearwater/parser/hardware.dart';

import '../../../_helpers/host_time_zone.dart';
import '../../../_helpers/libdc_fixture_dives.dart';
import '../../../_helpers/powersync_test_helper.dart';

/// The Dive Computers screens show what the computer reported: a Shearwater
/// by its hardware ID and hex serial as always, another brand by the
/// identity descriptor stored at import and its decimal serial.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const shearwaterSerial = 0xB89641E4;
  const petrel3HardwareId = 0xB407;
  const divesoftSerial = 1234567; // divesoftCcrDive()'s serial.

  Future<({EquipmentDao dao, DiveDao diveDao, EquipmentDaoTestRig rig})>
      openRig(WidgetTester tester, AppDatabase db) async {
    late final EquipmentDaoTestRig rig;
    await tester.runAsync(() async {
      rig = await openEquipmentDaoForTest(db);
    });
    return (
      dao: rig.dao,
      diveDao: DiveDao(db, rig.ps, rig.session),
      rig: rig,
    );
  }

  Future<void> pumpScreen(WidgetTester tester, Widget screen) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(MaterialApp(home: screen));
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
  }

  // Recent imports show the diver's own clock, whatever the device's zone.
  for (final zone in [kEastZone, kWestZone]) {
    testWidgets('a recent import keeps its date and time in ${zone.tz}',
        (tester) async {
      forceTimeZone(zone);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final r = await openRig(tester, db);
      await tester.runAsync(() async {
        await r.dao.upsertDiveComputer(
          vendor: kShearwaterVendor,
          product: 'Petrel 3',
          serial: shearwaterSerial,
          model: petrel3HardwareId,
          firmwareVersion: 103,
        );
        // Only the columns the recent-imports row is built from.
        await r.rig.ps.execute(
          'INSERT INTO dives (id, dc_serial, dc_dive_number, start_time, '
          'end_time, duration_seconds, max_depth_mm, dive_mode, deco_model, '
          'atmospheric_pressure_mbar, water_density, log_version, dc_model, '
          'sample_interval_ms, gas_mixes_json, parser_version, imported_at) '
          'VALUES (?, ?, 1, ?, ?, 60, 0, 0, 0, 1013, 1030, 1, ?, 10000, ?, '
          '1, 0)',
          [
            'late',
            shearwaterSerial,
            DateTime.utc(2026, 6, 14, 23, 30).millisecondsSinceEpoch ~/ 1000,
            DateTime.utc(2026, 6, 14, 23, 31).millisecondsSinceEpoch ~/ 1000,
            petrel3HardwareId,
            '[]',
          ],
        );
      });
      final dc = (await tester.runAsync(() => r.dao.listDiveComputers()))!;

      await pumpScreen(
          tester, DiveComputerDetailScreen(dao: r.dao, id: dc.single.id));

      expect(find.text('14 Jun 2026 · 23:30'), findsOneWidget);
    }, skip: kNoForcedZone != null);
  }

  group('list', () {
    testWidgets('a Shearwater row keeps its model and hex serial ending',
        (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final r = await openRig(tester, db);
      await tester.runAsync(() async {
        await r.dao.upsertDiveComputer(
          vendor: kShearwaterVendor,
          product: 'Petrel 3',
          serial: shearwaterSerial,
          model: petrel3HardwareId,
          firmwareVersion: 103,
        );
        // A row from a build before libdivecomputer: no vendor at all.
        await r.rig.ps.execute(
          'INSERT INTO dive_computers '
          '(id, owner_id, serial, model, firmware_version, '
          'created_at, updated_at, version, sync_status) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
          ['dc_1234abcd', 'test-user', 0x1234ABCD, petrel3HardwareId, 98,
            0, 0, 1, 0],
        );
      });

      await pumpScreen(tester, DiveComputersListScreen(dao: r.dao));

      expect(find.text('Petrel 3 · …41e4'), findsOneWidget);
      expect(find.text('Petrel 3 · …abcd'), findsOneWidget);
      expect(find.textContaining('FW 103 · '), findsOneWidget);
      expect(find.textContaining('Unknown'), findsNothing);
    });

    testWidgets('every Shearwater hardware model keeps its name',
        (tester) async {
      // One hardware ID per model; 0 stands for an ID no model has.
      const names = {
        0x0101: 'Predator',
        0x0404: 'Petrel',
        0x0505: 'Petrel 2',
        0xB407: 'Petrel 3',
        0x0606: 'NERD',
        0x0E0D: 'NERD 2',
        0x0707: 'Perdix',
        0x0C0D: 'Perdix AI',
        0x704C: 'Perdix 2',
        0x0F0F: 'Teric',
        0x1512: 'Peregrine',
        0x1712: 'Peregrine TX',
        0xC0E0: 'Tern',
        0x0000: 'Unknown',
      };
      expect(names.keys.map(modelFromHardware), ShearwaterModel.values.toSet());
      // Tall enough for the lazy list to build every row.
      tester.view.physicalSize = const Size(800, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final r = await openRig(tester, db);
      await tester.runAsync(() async {
        for (final (i, hardwareId) in names.keys.indexed) {
          await r.dao.upsertDiveComputer(
            vendor: kShearwaterVendor,
            product: 'Shearwater',
            serial: 0x1000 + i,
            model: hardwareId,
          );
        }
      });

      await pumpScreen(tester, DiveComputersListScreen(dao: r.dao));

      for (final (i, name) in names.values.indexed) {
        final tail = (0x1000 + i).toRadixString(16);
        expect(find.text('$name · …$tail'), findsOneWidget);
      }
    });

    testWidgets(
        'another brand shows the stored brand and model and its decimal '
        'serial ending', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final r = await openRig(tester, db);
      await tester.runAsync(() async {
        await r.dao.upsertDiveComputer(
          vendor: 'Divesoft',
          product: 'Liberty',
          serial: divesoftSerial,
          model: 0,
          firmwareVersion: 7,
          family: kFixtureFamilyDivesoft,
          modelCode: 1,
        );
        // A serial shorter than the ending shows whole.
        await r.dao.upsertDiveComputer(
          vendor: 'Ratio',
          product: 'iX3M 2021 Tech+',
          serial: 42,
          model: 0,
          family: kFixtureFamilyRatio,
        );
      });

      await pumpScreen(tester, DiveComputersListScreen(dao: r.dao));

      expect(find.text('Divesoft Liberty · …4567'), findsOneWidget);
      expect(find.text('Ratio iX3M 2021 Tech+ · 42'), findsOneWidget);
      expect(find.textContaining('FW 7 · '), findsOneWidget);
      expect(find.textContaining('Unknown'), findsNothing);
      // The hex reading of the decimal serial must not show.
      expect(find.textContaining('d687'), findsNothing);
    });
  });

  group('detail', () {
    testWidgets(
        'a Shearwater keeps its hex serial, raw model and dive numbers',
        (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final r = await openRig(tester, db);
      late final String id;
      late final Dive dive;
      await tester.runAsync(() async {
        final data =
            File('test/fixtures/dives/dive_716.bin').readAsBytesSync();
        final parsed =
            ShearwaterDiveParser(model: ShearwaterModel.petrel3).parse(data);
        await r.diveDao.importDive(
          converted: DiveConverter.convert(
            parsed: parsed,
            dcSerial: shearwaterSerial,
            dcDiveNumber: 716,
            dcModel: ShearwaterModel.petrel3,
          ),
          rawBlob: data,
          parserVersion: 1,
        );
        dive = (await r.diveDao.getAllDives()).single;
        id = await r.dao.upsertDiveComputer(
          vendor: kShearwaterVendor,
          product: 'Petrel 3',
          serial: shearwaterSerial,
          model: petrel3HardwareId,
          firmwareVersion: 103,
        );
      });

      await pumpScreen(tester, DiveComputerDetailScreen(dao: r.dao, id: id));

      expect(find.text('Serial: B89641E4'), findsOneWidget);
      expect(find.text('Model: $petrel3HardwareId'), findsOneWidget);
      expect(find.text('Firmware: 103'), findsOneWidget);
      expect(find.text('Dive #716'), findsOneWidget);
      expect(find.text(formatDateTime(dive.startTime)), findsOneWidget);
    });

    testWidgets(
        'another brand shows its decimal serial, brand and model, and dates '
        'without a dive number', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final r = await openRig(tester, db);
      late final String id;
      late final Dive dive;
      await tester.runAsync(() async {
        await r.diveDao.importDive(
          converted: divesoftCcrDive(),
          rawBlob: Uint8List(0),
          parserVersion: 1,
        );
        dive = (await r.diveDao.getAllDives()).single;
        id = await r.dao.upsertDiveComputer(
          vendor: 'Divesoft',
          product: 'Liberty',
          serial: divesoftSerial,
          model: 0,
          firmwareVersion: 7,
          family: kFixtureFamilyDivesoft,
          modelCode: 1,
        );
      });

      await pumpScreen(tester, DiveComputerDetailScreen(dao: r.dao, id: id));

      expect(find.text('Serial: 1234567'), findsOneWidget);
      expect(find.text('Model: Divesoft Liberty'), findsOneWidget);
      expect(find.text('Model: 0'), findsNothing);
      expect(find.text('Firmware: 7'), findsOneWidget);
      // The dive is listed by its start alone, never as "Dive #0".
      expect(dive.dcDiveNumber, 0);
      expect(find.text(formatDateTime(dive.startTime)), findsOneWidget);
      expect(find.textContaining('Dive #'), findsNothing);
      expect(find.text('No imports yet'), findsNothing);
    });
  });
}
