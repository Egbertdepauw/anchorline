import 'package:ccrlogger/data/db/database.dart';
import 'package:ccrlogger/data/db/equipment_dao.dart';
import 'package:ccrlogger/data/models/equipment.dart';
import 'package:ccrlogger/ui/screens/equipment/cylinder_detail_screen.dart';
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../_helpers/powersync_test_helper.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<EquipmentDao> openDao(WidgetTester tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    late final EquipmentDaoTestRig rig;
    await tester.runAsync(() async {
      rig = await openEquipmentDaoForTest(db);
    });
    return rig.dao;
  }

  /// The screen for a new cylinder, or for a stored 3 L / 200 bar one.
  Future<void> openScreen(WidgetTester tester, EquipmentDao dao,
      {bool stored = false}) async {
    await tester.runAsync(() async {
      final id = stored
          ? await dao.addCylinder(
              label: 'Dil',
              role: CylinderRole.diluent,
              volumeLiters: 3,
              workingPressureBar: 200,
            )
          : null;
      await tester.pumpWidget(
          MaterialApp(home: CylinderDetailScreen(dao: dao, id: id)));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pump();
  }

  Future<void> typeVolume(WidgetTester tester, String text) =>
      tester.enterText(find.widgetWithText(TextField, 'Volume (L)'), text);

  Future<List<Cylinder>> save(WidgetTester tester, EquipmentDao dao) async {
    late final List<Cylinder> stored;
    await tester.runAsync(() async {
      await tester.tap(find.byIcon(Icons.check));
      await Future<void>.delayed(const Duration(milliseconds: 200));
      stored = await dao.listCylinders();
    });
    await tester.pump();
    return stored;
  }

  testWidgets('a malformed volume saves no new cylinder', (tester) async {
    final dao = await openDao(tester);
    await openScreen(tester, dao);
    await typeVolume(tester, '1,2,3');

    expect(await save(tester, dao), isEmpty);
    expect(find.text('Not saved: check Volume (L)'), findsOneWidget);
    expect(find.text('Saved'), findsNothing);
  });

  testWidgets('a malformed volume leaves a stored cylinder untouched',
      (tester) async {
    final dao = await openDao(tester);
    await openScreen(tester, dao, stored: true);
    await typeVolume(tester, '1,2,3');

    final stored = await save(tester, dao);
    expect(stored.single.volumeLiters, 3);
    expect(stored.single.version, 1);
    expect(find.text('Not saved: check Volume (L)'), findsOneWidget);
  });

  testWidgets('a comma-decimal volume is saved', (tester) async {
    final dao = await openDao(tester);
    await openScreen(tester, dao, stored: true);
    await typeVolume(tester, '11,1');

    expect((await save(tester, dao)).single.volumeLiters, 11.1);
  });
}
