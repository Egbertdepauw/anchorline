import 'package:ccrlogger/data/db/database.dart';
import 'package:ccrlogger/data/db/dive_annotations_dao.dart';
import 'package:ccrlogger/data/db/equipment_dao.dart';
import 'package:ccrlogger/ui/notifiers/dive_annotations_notifier.dart';
import 'package:ccrlogger/ui/widgets/dive_bailout_carry_section.dart';
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:powersync/powersync.dart';
import 'package:subsurface_core/data/models/dive.dart'
    show DiveGasMix, DiveTank;
import 'package:subsurface_core/shearwater/parser/parsed_dive.dart'
    show TankUsage;

import '../../_helpers/powersync_test_helper.dart';

// The section watches a PowerSync stream that never completes, so these tests
// don't pumpAndSettle: real async work runs in tester.runAsync, then pump().
void main() {
  late AppDatabase db;
  late EquipmentDao dao;
  late DiveAnnotationsNotifier notifier;
  late PowerSyncDatabase ps;
  const diveId = 'd-1';
  const ccr = 0;

  const bo50 = DiveGasMix(oxygenPercent: 50, heliumPercent: 0, isDiluent: false);
  const bo2135 =
      DiveGasMix(oxygenPercent: 21, heliumPercent: 35, isDiluent: false);
  const dil = DiveGasMix(oxygenPercent: 10, heliumPercent: 50, isDiluent: true);

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    final rig = await openEquipmentDaoForTest(db);
    dao = rig.dao;
    ps = rig.ps;
    // A test's last write fires the carry watch on a real (throttled) timer,
    // so a reload can still be reading when the test body ends. Closing
    // PowerSync under it fails the test after it passed; let it finish first.
    // Added after the rig's own teardown, so it runs before that closes
    // PowerSync; a tearDown() would run after it.
    addTearDown(
        () => Future<void>.delayed(const Duration(milliseconds: 300)));
    notifier =
        DiveAnnotationsNotifier(DiveAnnotationsDao(rig.ps, rig.session), dao);
  });

  tearDown(() => db.close());

  Future<String> cylinder(String label, String role,
      {int? order, double volume = 7.0, int wp = 207}) async {
    await dao.addCylinder(
      label: label,
      role: role,
      bailoutOrder: order,
      volumeLiters: volume,
      workingPressureBar: wp,
    );
    return (await dao.listCylinders()).firstWhere((c) => c.label == label).id;
  }

  Future<void> settle(WidgetTester tester) async {
    // A chain of awaited DB calls needs real time and a fake-zone microtask
    // flush for each link, so alternate a few times.
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 60)));
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> pump(
    WidgetTester tester, {
    int? diveMode = ccr,
    List<DiveGasMix> mixes = const [dil, bo2135, bo50],
    List<DiveTank> tanks = const [],
    Map<int, Cylinder> mapped = const {},
    int reserveBar = 0,
  }) async {
    // Built in the real zone so the watch stream's throttle timer is real.
    await tester.runAsync(() => tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: DiveBailoutCarrySection(
            diveId: diveId,
            dao: dao,
            notifier: notifier,
            diveMode: diveMode,
            gasMixes: mixes,
            tanks: tanks,
            mappedCylinders: mapped,
            reserveBar: reserveBar,
          ),
        ),
      ),
    )));
    await settle(tester);
  }

  Future<T> run<T>(WidgetTester tester, Future<T> Function() f) async =>
      (await tester.runAsync(f)) as T;

  testPowerSyncWidgets('empty state', (tester) async {
    await pump(tester);
    expect(
      find.text('No bailout cylinders. Link a gas mix to a Bailout, Stage or '
          'Travel cylinder above, or add one.'),
      findsOneWidget,
    );
    expect(find.text('Add cylinder'), findsOneWidget);
  });

  testPowerSyncWidgets('a linked row has no Remove and no gas tap, and names its fill',
      (tester) async {
    final id = await run(tester, () => cylinder('AL80 deco', 'bailout', order: 1));
    notifier.setCylinderForMix(2, id);
    await pump(tester);

    expect(find.text('AL80 deco'), findsOneWidget);
    expect(find.text('EAN50'), findsOneWidget);
    expect(find.text('7.0L'), findsOneWidget);
    expect(find.text('207 bar'), findsOneWidget);
    expect(find.text('working pressure'), findsOneWidget);
    expect(find.byTooltip('Remove'), findsNothing);

    await tester.tap(find.text('EAN50'));
    await tester.pump();
    expect(find.text('Gas mix'), findsNothing);
  });

  testPowerSyncWidgets('the litres of a carry row leave out the reserve (#298)',
      (tester) async {
    final id =
        await run(tester, () => cylinder('AL80 deco', 'bailout', order: 1));
    notifier.setCylinderForMix(2, id);
    await pump(tester, reserveBar: 30);

    // 7.0 L x (207 - 30) bar; the fill shown is still the real one.
    expect(find.text('1239L'), findsOneWidget);
    expect(find.text('207 bar'), findsOneWidget);
  });

  testPowerSyncWidgets('a mix linked in the notifier shows before it is saved',
      (tester) async {
    final id = await run(tester, () => cylinder('AL80 deco', 'stage', order: 1));
    await pump(tester);
    expect(find.text('AL80 deco'), findsNothing);

    notifier.setCylinderForMix(2, id);
    await tester.pump();
    expect(find.text('AL80 deco'), findsOneWidget);

    notifier.setCylinderForMix(2, null);
    await tester.pump();
    expect(find.text('AL80 deco'), findsNothing);
  });

  testPowerSyncWidgets('an OC dive derives no linked rows', (tester) async {
    final id = await run(tester, () => cylinder('AL80 deco', 'bailout', order: 1));
    notifier.setCylinderForMix(2, id);
    await pump(tester, diveMode: 1);
    expect(find.text('AL80 deco'), findsNothing);
  });

  testPowerSyncWidgets('the fill comes from a mapped transmitter', (tester) async {
    final id = await run(tester, () => cylinder('AL80 deco', 'bailout', order: 1));
    final cyl = (await run(tester, dao.listCylinders)).single;
    notifier.setCylinderForMix(2, id);
    await pump(
      tester,
      tanks: [
        DiveTank(
          slot: 1,
          usage: TankUsage.none,
          name: '',
          serial: 0,
          beginPressureBar: 190,
          endPressureBar: 100,
          pressureMaxBar: 0,
          pressureReserveBar: 0,
        ),
      ],
      mapped: {1: cyl},
    );
    expect(find.text('190 bar'), findsOneWidget);
    expect(find.text('from transmitter'), findsOneWidget);
  });

  testPowerSyncWidgets('two different mixes on one cylinder show the conflict',
      (tester) async {
    final id = await run(tester, () => cylinder('AL80', 'bailout', order: 1));
    notifier.setCylinderForMix(1, id);
    notifier.setCylinderForMix(2, id);
    await pump(tester);
    expect(find.text('Two different mixes are linked to this cylinder'),
        findsOneWidget);
    // The lowest mix index wins.
    expect(find.text('Tx21/35'), findsOneWidget);
  });

  testPowerSyncWidgets('a fill edit on a linked row writes an override; Reset clears it',
      (tester) async {
    final id = await run(tester, () => cylinder('AL80 deco', 'bailout', order: 1));
    notifier.setCylinderForMix(2, id);
    await pump(tester);

    await tester.tap(find.text('207 bar'));
    await tester.pump();
    await tester.enterText(find.byType(TextField), '150');
    await tester.tap(find.text('OK'));
    await tester.pump();
    await settle(tester);

    var rows = await run(tester, () => dao.listBailoutCarry(diveId));
    expect(rows, hasLength(1));
    expect(rows.single.id, '$diveId:$id');
    expect(rows.single.origin, 'mix');
    expect(rows.single.fillPressureBar, 150);
    expect(rows.single.gasMix, '50');
    expect(find.text('150 bar'), findsOneWidget);
    expect(find.text('edited'), findsOneWidget);

    await tester.tap(find.text('150 bar'));
    await tester.pump();
    await tester.tap(find.text('Reset'));
    await tester.pump();
    await settle(tester);

    rows = await run(tester, () => dao.listBailoutCarry(diveId));
    expect(rows.single.origin, 'mix');
    expect(rows.single.fillPressureBar, isNull);
    expect(find.text('207 bar'), findsOneWidget);
    expect(find.text('working pressure'), findsOneWidget);
  });

  testPowerSyncWidgets('a manual row keeps its gas edit, fill edit and Remove',
      (tester) async {
    final id = await run(tester, () => cylinder('AL40', 'bailout', order: 1));
    await run(
        tester,
        () => dao.addBailoutCarry(
            diveId: diveId, cylinderId: id, gasMix: '21', bailoutOrder: 1));
    await pump(tester);

    expect(find.text('AL40'), findsOneWidget);
    expect(find.text('working pressure'), findsNothing);

    await tester.tap(find.text('Air'));
    await tester.pump();
    await tester.enterText(find.byType(TextField), '32');
    await tester.tap(find.text('OK'));
    await tester.pump();
    await settle(tester);
    var rows = await run(tester, () => dao.listBailoutCarry(diveId));
    expect(rows.single.gasMix, '32');
    expect(rows.single.origin, isNull);

    await tester.tap(find.byTooltip('Remove'));
    await tester.pump();
    await settle(tester);
    rows = await run(tester, () => dao.listBailoutCarry(diveId));
    expect(rows, isEmpty);
  });

  testPowerSyncWidgets('dragging a row writes the new order', (tester) async {
    final a = await run(tester, () => cylinder('Bailout 1', 'bailout', order: 1));
    final b = await run(tester, () => cylinder('Bailout 2', 'bailout', order: 2));
    notifier.setCylinderForMix(1, a);
    notifier.setCylinderForMix(2, b);
    await pump(tester);

    Offset pos(String label) => tester.getCenter(find.text(label));
    expect(pos('Bailout 1').dy, lessThan(pos('Bailout 2').dy));

    // Dropped in the real zone: the DB write inside the handler needs it.
    await tester.runAsync(() async {
      final g = await tester
          .startGesture(tester.getCenter(find.byIcon(Icons.drag_handle).first));
      await tester.pump(const Duration(milliseconds: 100));
      for (var i = 0; i < 12; i++) {
        await g.moveBy(const Offset(0, 8));
        await tester.pump(const Duration(milliseconds: 50));
      }
      await g.up();
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    });
    await settle(tester);
    expect(pos('Bailout 2').dy, lessThan(pos('Bailout 1').dy));
    final rows = await run(tester, () => dao.listBailoutCarry(diveId));
    final byCyl = {for (final r in rows) r.cylinderId: r};
    expect(byCyl[b]!.bailoutOrder, 1);
    expect(byCyl[a]!.bailoutOrder, 2);
    expect(byCyl[a]!.origin, 'mix');
    expect(byCyl[b]!.origin, 'mix');
  });

  testPowerSyncWidgets('dragging a manual row updates its order only', (tester) async {
    final a = await run(tester, () => cylinder('Bailout 1', 'bailout', order: 1));
    final m = await run(tester, () => cylinder('Manual', 'offboard'));
    notifier.setCylinderForMix(1, a);
    await run(
        tester,
        () => dao.addBailoutCarry(
            diveId: diveId, cylinderId: m, gasMix: '21', bailoutOrder: 2));
    await pump(tester);

    await tester.drag(find.byIcon(Icons.drag_handle).last, const Offset(0, -120));
    await tester.pump();
    await settle(tester);

    final rows = await run(tester, () => dao.listBailoutCarry(diveId));
    final byCyl = {for (final r in rows) r.cylinderId: r};
    expect(byCyl[m]!.bailoutOrder, 1);
    expect(byCyl[m]!.origin, isNull);
    expect(byCyl[a]!.bailoutOrder, 2);
    expect(byCyl[a]!.origin, 'mix');
  });

  testPowerSyncWidgets('Add cylinder works for a cylinder edited and then unlinked '
      '(#434)', (tester) async {
    final id =
        await run(tester, () => cylinder('AL80 deco', 'bailout', order: 1));
    await run(
        tester,
        () => dao.upsertBailoutCarryOverride(diveId, id, '50',
            fillPressureBar: 150));
    await pump(tester); // no mix linked: the override is dormant
    expect(find.text('AL80 deco'), findsNothing);

    await tester.tap(find.text('Add cylinder'));
    await tester.pump();
    await settle(tester);
    await tester.tap(find.widgetWithText(ListTile, 'AL80 deco'));
    await tester.pump();
    await settle(tester);

    final row = (await run(tester, () => dao.listBailoutCarry(diveId))).single;
    expect(row.origin, isNull);
    expect(row.fillPressureBar, 150);
    expect(find.text('150 bar'), findsOneWidget);
  });

  testPowerSyncWidgets('Add cylinder leaves out cylinders already listed',
      (tester) async {
    final linked = await run(tester, () => cylinder('Linked', 'bailout', order: 1));
    final manual = await run(tester, () => cylinder('Manual', 'offboard'));
    await run(tester, () => cylinder('Spare', 'offboard'));
    notifier.setCylinderForMix(2, linked);
    await run(
        tester,
        () => dao.addBailoutCarry(
            diveId: diveId, cylinderId: manual, gasMix: '21', bailoutOrder: 2));
    await pump(tester);

    await tester.tap(find.text('Add cylinder'));
    await tester.pump();
    await settle(tester);

    final sheet = find.byType(ListTile);
    expect(find.descendant(of: sheet, matching: find.text('Spare')),
        findsOneWidget);
    expect(find.descendant(of: sheet, matching: find.text('Linked')),
        findsNothing);
    expect(find.descendant(of: sheet, matching: find.text('Manual')),
        findsNothing);

    await tester.tap(find.text('Spare'));
    await tester.pump();
    await settle(tester);
    final rows = await run(tester, () => dao.listBailoutCarry(diveId));
    expect(rows, hasLength(2));
    expect(rows.any((r) => r.gasMix == '21' && r.bailoutOrder == 3), isTrue);
  });

  testPowerSyncWidgets('a cylinder role change from another device refreshes the rows',
      (tester) async {
    final id = await run(tester, () => cylinder('AL80 deco', 'bailout', order: 1));
    notifier.setCylinderForMix(2, id);
    await pump(tester);
    expect(find.text('AL80 deco'), findsOneWidget);

    // As if a sync brought in a role change; no carry row is touched.
    await run(tester,
        () => ps.execute("UPDATE cylinders SET role = 'offboard' WHERE id = ?", [id]));
    await settle(tester);
    expect(find.text('AL80 deco'), findsNothing);
  });
}
