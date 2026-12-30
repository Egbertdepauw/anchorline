import 'package:ccrlogger/data/db/database.dart';
import 'package:ccrlogger/data/db/dive_annotations_dao.dart';
import 'package:ccrlogger/data/db/dive_dao.dart';
import 'package:ccrlogger/data/models/equipment.dart';
import 'package:ccrlogger/ui/notifiers/settings_notifier.dart';
import 'package:ccrlogger/ui/screens/equipment/cell_detail_screen.dart';
import 'package:ccrlogger/ui/screens/equipment/cylinder_detail_screen.dart';
import 'package:ccrlogger/ui/screens/equipment/dive_computer_detail_screen.dart';
import 'package:ccrlogger/ui/screens/equipment/scrubber_session_detail_screen.dart';
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../_helpers/powersync_test_helper.dart';

const _pollInterval = Duration(milliseconds: 20);
const _maxPolls = 250;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;

  Future<EquipmentDaoTestRig> openRig(WidgetTester tester) async {
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    return (await tester.runAsync(() => openEquipmentDaoForTest(db)))!;
  }

  Widget cellScreen(EquipmentDaoTestRig rig, String id) => CellDetailScreen(
        dao: rig.dao,
        diveDao: DiveDao(db, rig.ps, rig.session),
        annotationsDao: DiveAnnotationsDao(rig.ps, rig.session),
        settingsNotifier: SettingsNotifier(),
        id: id,
      );

  /// Pushes [screen], so it has a back button. Nothing the screen reads from
  /// the database arrives until [pumpUntil] lets real time pass.
  Future<void> push(WidgetTester tester, Widget screen) async {
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(MaterialApp(
      navigatorKey: navigator,
      home: const Text('list'),
    ));
    navigator.currentState!.push(MaterialPageRoute(builder: (_) => screen));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> pumpUntil(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < _maxPolls && finder.evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(_pollInterval));
      await tester.pump();
    }
    expect(finder, findsOneWidget);
  }

  Future<Map<String, Object?>> row(
          WidgetTester tester, EquipmentDaoTestRig rig, String table) async =>
      (await tester.runAsync(() => rig.ps.get('SELECT * FROM $table')))!;

  Future<void> tapAll(WidgetTester tester, List<String> tooltips) async {
    for (final tooltip in tooltips) {
      await tester.tap(find.byTooltip(tooltip), warnIfMissed: false);
    }
    await tester.pump();
  }

  testWidgets('cylinder: Save and Delete do nothing while loading',
      (tester) async {
    final rig = await openRig(tester);
    final id = (await tester.runAsync(() => rig.dao
        .addCylinder(label: 'Dil', role: CylinderRole.diluent,
            volumeLiters: 3, workingPressureBar: 200)))!;
    await push(tester, CylinderDetailScreen(dao: rig.dao, id: id));

    await tapAll(tester, ['Save', 'Delete']);
    expect(tester.takeException(), isNull);

    await pumpUntil(tester, find.widgetWithText(TextField, 'Label'));
    final stored = await row(tester, rig, 'cylinders');
    expect(stored['version'], 1);
    expect(stored['deleted_at'], isNull);
  });

  testWidgets('cell: Retire, Save and Delete do nothing while loading',
      (tester) async {
    final rig = await openRig(tester);
    final id =
        (await tester.runAsync(() => rig.dao.addCell(slot: 1, label: 'A')))!;
    await push(tester, cellScreen(rig, id));

    await tapAll(tester, ['Retire', 'Save', 'Delete']);
    expect(tester.takeException(), isNull);

    await pumpUntil(tester, find.widgetWithText(TextField, 'Label'));
    final stored = await row(tester, rig, 'oxygen_cells');
    expect(stored['version'], 1);
    expect(stored['retired_date'], isNull);
  });

  testWidgets('scrubber pack: Close, Save and Delete do nothing while loading',
      (tester) async {
    final rig = await openRig(tester);
    final id = (await tester.runAsync(() =>
        rig.dao.addScrubberSession(startedDate: DateTime.utc(2025, 1, 1))))!;
    await push(tester, ScrubberSessionDetailScreen(dao: rig.dao, id: id));

    await tapAll(tester, ['Close pack', 'Save', 'Delete']);
    expect(tester.takeException(), isNull);

    await pumpUntil(tester, find.widgetWithText(TextField, 'Notes'));
    final stored = await row(tester, rig, 'scrubber_sessions');
    expect(stored['version'], 1);
    expect(stored['total_minutes'], isNull);
    expect(stored['deleted_at'], isNull);
  });

  Future<void> expectMissing(
      WidgetTester tester, String message, List<String> disabled) async {
    await pumpUntil(tester, find.text(message));
    expect(find.byType(CircularProgressIndicator), findsNothing);
    for (final tooltip in disabled) {
      final button = tester.widget<IconButton>(find.ancestor(
          of: find.byTooltip(tooltip), matching: find.byType(IconButton)));
      expect(button.onPressed, isNull, reason: tooltip);
    }
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('list'), findsOneWidget);
  }

  testWidgets('cylinder: unknown id says so', (tester) async {
    final rig = await openRig(tester);
    await push(tester, CylinderDetailScreen(dao: rig.dao, id: 'gone'));
    await expectMissing(
        tester, 'This cylinder no longer exists.', ['Save', 'Delete']);
  });

  // A delete synced from another device keeps the row and sets deleted_at.
  testWidgets('cylinder: deleted elsewhere says so', (tester) async {
    final rig = await openRig(tester);
    final id = (await tester.runAsync(() async {
      final id = await rig.dao.addCylinder(
          label: 'Dil', role: CylinderRole.diluent,
          volumeLiters: 3, workingPressureBar: 200);
      await rig.dao.softDeleteCylinder(id);
      return id;
    }))!;
    await push(tester, CylinderDetailScreen(dao: rig.dao, id: id));
    await expectMissing(
        tester, 'This cylinder no longer exists.', ['Save', 'Delete']);
  });

  testWidgets('cylinder: deleted while open is not reported as saved',
      (tester) async {
    final rig = await openRig(tester);
    final id = (await tester.runAsync(() => rig.dao
        .addCylinder(label: 'Dil', role: CylinderRole.diluent,
            volumeLiters: 3, workingPressureBar: 200)))!;
    await push(tester, CylinderDetailScreen(dao: rig.dao, id: id));
    await pumpUntil(tester, find.widgetWithText(TextField, 'Label'));
    await tester.runAsync(() => rig.dao.softDeleteCylinder(id));

    await tester.tap(find.byTooltip('Save'));
    await pumpUntil(tester, find.text('This cylinder no longer exists.'));
    expect(find.text('Saved'), findsNothing);
  });

  testWidgets('cell: unknown id says so', (tester) async {
    final rig = await openRig(tester);
    await push(tester, cellScreen(rig, 'gone'));
    await expectMissing(
        tester, 'This cell no longer exists.', ['Save', 'Delete']);
    expect(find.byTooltip('Retire'), findsNothing);
  });

  testWidgets('scrubber pack: unknown id says so', (tester) async {
    final rig = await openRig(tester);
    await push(
        tester, ScrubberSessionDetailScreen(dao: rig.dao, id: 'gone'));
    await expectMissing(tester, 'This scrubber pack no longer exists.',
        ['Save', 'Delete']);
    expect(find.byTooltip('Close pack'), findsNothing);
  });

  testWidgets('dive computer: unknown id says so', (tester) async {
    final rig = await openRig(tester);
    await push(tester, DiveComputerDetailScreen(dao: rig.dao, id: 'gone'));
    await expectMissing(tester, 'This dive computer no longer exists.', []);
  });
}
