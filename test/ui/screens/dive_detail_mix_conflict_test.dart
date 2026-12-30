import 'dart:convert';
import 'dart:io';

import 'package:ccrlogger/data/db/database.dart' hide DiveAnnotation;
import 'package:ccrlogger/data/db/dive_annotations_dao.dart';
import 'package:ccrlogger/data/db/dive_dao.dart';
import 'package:ccrlogger/data/db/equipment_dao.dart';
import 'package:ccrlogger/shearwater/parser/dive_parser.dart';
import 'package:ccrlogger/ui/notifiers/settings_notifier.dart';
import 'package:ccrlogger/ui/screens/dive_detail_screen.dart';
import 'package:ccrlogger/ui/widgets/bailout_section.dart';
import 'package:ccrlogger/analysis/bailout/bailout_result.dart';
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;
import 'package:subsurface_core/shearwater/parser/dive_converter.dart';
import 'package:subsurface_core/shearwater/parser/hardware.dart';

import '../../_helpers/powersync_test_helper.dart';

/// #434: one cylinder linked to two different mixes. Which one is in it isn't
/// known, so the bailout check counts neither and says so.
void main() {
  Future<void> pump(WidgetTester tester, {required bool conflict}) async {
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
      const mixes = [
        DiveGasMix(oxygenPercent: 50, heliumPercent: 0, isDiluent: false),
        DiveGasMix(oxygenPercent: 21, heliumPercent: 0, isDiluent: false),
      ];
      await ps.execute(
          'UPDATE dives SET dive_mode = 0, gas_mixes_json = ? WHERE id = ?',
          [jsonEncode([for (final m in mixes) m.toJson()]), id]);
      final equipment = EquipmentDao(db, ps, session);
      Future<String> cylinder(String label) async {
        await equipment.addCylinder(
            label: label,
            role: 'bailout',
            volumeLiters: 7,
            workingPressureBar: 200);
        return (await equipment.listCylinders())
            .firstWhere((c) => c.label == label)
            .id;
      }

      final a = await cylinder('Bottle A');
      final b = await cylinder('Bottle B');
      await equipment.setDiveCylinders(id, [
        (gasMixIndex: 0, cylinderId: a),
        (gasMixIndex: 1, cylinderId: conflict ? a : b),
      ]);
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

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.pump();
  }

  BailoutSection section(WidgetTester tester) => tester.widget<BailoutSection>(
      find.byType(BailoutSection, skipOffstage: false));

  testPowerSyncWidgets('two mixes on one cylinder: not counted, and named',
      (tester) async {
    await pump(tester, conflict: true);
    final s = section(tester);
    expect(s.mixConflictCylinders, ['Bottle A']);
    expect(s.result!.scenario, BailoutScenario.standardGases);
    expect(
        find.textContaining('Bottle A is linked to two different mixes',
            skipOffstage: false),
        findsOneWidget);
    await unmount(tester);
  });

  testPowerSyncWidgets('two mixes on two cylinders: both counted, no banner',
      (tester) async {
    await pump(tester, conflict: false);
    final s = section(tester);
    expect(s.mixConflictCylinders, isEmpty);
    expect(s.result!.scenario, BailoutScenario.tanksDefined);
    expect(
        find.textContaining('two different mixes', skipOffstage: false),
        findsNothing);
    await unmount(tester);
  });
}
