import 'dart:io';
import 'package:ccrlogger/data/db/database.dart';
import 'package:ccrlogger/data/db/dive_dao.dart';
import 'package:subsurface_core/shearwater/parser/dive_converter.dart';
import 'package:ccrlogger/shearwater/parser/dive_parser.dart';
import 'package:subsurface_core/shearwater/parser/hardware.dart';
import 'package:ccrlogger/ui/notifiers/dive_detail_notifier.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../_helpers/host_time_zone.dart';
import '../../_helpers/powersync_test_helper.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late DiveDao dao;
  late Dive diveRow;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    dao = (await openDiveDaoForTest(db)).dao;
    final data = File('test/fixtures/dives/dive_718.bin').readAsBytesSync();
    final parser = ShearwaterDiveParser(model: ShearwaterModel.petrel3);
    final parsed = parser.parse(data);
    final converted = DiveConverter.convert(
        parsed: parsed,
        dcSerial: 0xB89641E4,
        dcDiveNumber: 718,
        dcModel: ShearwaterModel.petrel3);
    await dao.importDive(converted: converted, rawBlob: data, parserVersion: 1);
    final dives = await dao.getAllDives();
    diveRow = dives.first;
  });

  tearDown(() async {
    await db.close();
  });

  test('loadSamples populates samples', () async {
    final notifier = DiveDetailNotifier(dive: diveRow, dao: dao);
    await notifier.loadSamples();
    expect(notifier.samples, isNotNull);
    expect(notifier.samples!.sampleCount, greaterThan(0));
    notifier.dispose();
  });

  test('setCrosshairIndex and clearCrosshair notify', () async {
    final notifier = DiveDetailNotifier(dive: diveRow, dao: dao);
    await notifier.loadSamples();
    var notified = false;
    notifier.addListener(() => notified = true);
    notifier.setCrosshairIndex(42);
    expect(notifier.crosshairIndex, equals(42));
    expect(notified, isTrue);
    notified = false;
    notifier.clearCrosshair();
    expect(notifier.crosshairIndex, isNull);
    expect(notified, isTrue);
    notifier.dispose();
  });

  // A cell installed the day after a late-evening dive was not in the loop on
  // that dive, in any time zone.
  for (final zone in [kEastZone, kWestZone]) {
    test('active cells follow the dive\'s calendar date in ${zone.tz}',
        () async {
      forceTimeZone(zone);
      final rig = await openEquipmentDaoForTest(db);
      // 2026-06-14 on the diver's clock, stored as UTC.
      final evening = diveRow.copyWith(
          startTime:
              DateTime.utc(2026, 6, 14, 23, 30).millisecondsSinceEpoch ~/ 1000);
      await rig.dao.addCell(slot: 1, installedDate: DateTime(2026, 6, 14));
      await rig.dao.addCell(slot: 2, installedDate: DateTime(2026, 6, 15));

      final notifier = DiveDetailNotifier(
          dive: evening, dao: dao, equipmentDao: rig.dao);
      await notifier.loadSamples();

      expect(notifier.activeCells.keys, [1]);
      notifier.dispose();
    }, skip: kNoForcedZone);
  }
}
