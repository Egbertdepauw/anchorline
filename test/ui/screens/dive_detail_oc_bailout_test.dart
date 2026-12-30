import 'dart:io';

import 'package:ccrlogger/data/db/database.dart' hide DiveAnnotation;
import 'package:ccrlogger/data/db/dive_annotations_dao.dart';
import 'package:ccrlogger/data/db/dive_dao.dart';
import 'package:ccrlogger/data/db/equipment_dao.dart';
import 'package:ccrlogger/shearwater/parser/dive_parser.dart';
import 'package:ccrlogger/ui/notifiers/settings_notifier.dart';
import 'package:ccrlogger/ui/screens/dive_detail_screen.dart';
import 'package:ccrlogger/ui/widgets/bailout_section.dart';
import 'package:ccrlogger/ui/widgets/dive_bailout_carry_section.dart';
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:subsurface_core/shearwater/parser/dive_converter.dart';
import 'package:subsurface_core/shearwater/parser/hardware.dart';

import '../../_helpers/powersync_test_helper.dart';

/// #407: on an open-circuit dive there is no loop to bail out from, so the
/// bailout check and the Bailout carry section are not built at all.
void main() {
  Future<void> pump(WidgetTester tester, {required int diveMode}) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await tester.runAsync(() async {
      final ps = await openPowerSyncForTest();
      final session = FakeSessionSource()..setUserId('u');
      final dao = DiveDao(db, ps, session);
      final data = File('test/fixtures/dives/dive_718.bin').readAsBytesSync();
      final parsed =
          ShearwaterDiveParser(model: ShearwaterModel.petrel3).parse(data);
      await dao.importDive(
          converted: DiveConverter.convert(
            parsed: parsed,
            dcSerial: 0xB89641E4,
            dcDiveNumber: 718,
            dcModel: ShearwaterModel.petrel3,
          ),
          rawBlob: data,
          parserVersion: 1);
      final id = (await dao.getAllDives()).first.id;
      await ps.execute('UPDATE dives SET dive_mode = ? WHERE id = ?',
          [diveMode, id]);
      final dive = (await dao.getAllDives()).first;
      final samples = (await dao.getSamples(id))!;
      await tester.pumpWidget(MaterialApp(
        home: DiveDetailScreen(
          dive: dive,
          preloadedSamples: samples,
          dao: dao,
          annotationsDao: DiveAnnotationsDao(ps, session),
          equipmentDao: EquipmentDao(db, ps, session),
          settingsNotifier: SettingsNotifier(),
        ),
      ));
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await tester.pump();
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pump();
  }

  /// The carry section lives on the Equipment tab, which builds lazily.
  Future<void> openEquipmentTab(WidgetTester tester) async {
    await tester.tap(find.text('Equipment'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.pump();
  }

  // 1 = OC technical, 6 = OC recreational, 12 = Avelo (OC).
  for (final mode in [1, 6, 12]) {
    testPowerSyncWidgets('open-circuit dive (mode $mode) shows neither section',
        (tester) async {
      await pump(tester, diveMode: mode);
      expect(find.byType(BailoutSection, skipOffstage: false), findsNothing);
      await openEquipmentTab(tester);
      expect(find.byType(DiveBailoutCarrySection, skipOffstage: false),
          findsNothing);
      await unmount(tester);
    });
  }

  for (final mode in [0, 4, 5]) {
    testPowerSyncWidgets('rebreather dive (mode $mode) shows both sections',
        (tester) async {
      await pump(tester, diveMode: mode);
      expect(find.byType(BailoutSection, skipOffstage: false), findsWidgets);
      await openEquipmentTab(tester);
      expect(find.byType(DiveBailoutCarrySection, skipOffstage: false),
          findsOneWidget);
      await unmount(tester);
    });
  }

  // Not provably open circuit: gauge and ppO2 can sit on a rebreather, so
  // nothing is hidden there.
  for (final mode in [2, 3, 7, 99]) {
    testPowerSyncWidgets('mode $mode is not hidden', (tester) async {
      await pump(tester, diveMode: mode);
      await openEquipmentTab(tester);
      expect(find.byType(DiveBailoutCarrySection, skipOffstage: false),
          findsOneWidget);
      await unmount(tester);
    });
  }
}
