import 'package:ccrlogger/data/db/database.dart';
import 'package:ccrlogger/data/db/equipment_dao.dart';
import 'package:ccrlogger/data/models/equipment.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:powersync/powersync.dart';

import '../../_helpers/powersync_test_helper.dart';

void main() {
  late AppDatabase db;
  late EquipmentDao dao;
  late PowerSyncDatabase ps;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    final rig = await openEquipmentDaoForTest(db);
    dao = rig.dao;
    ps = rig.ps;
    await dao.addCylinder(
      label: 'AL40',
      role: CylinderRole.bailout,
      bailoutOrder: 1,
      volumeLiters: 5.7,
      workingPressureBar: 207,
    );
  });

  tearDown(() async => db.close());

  Future<String> cylinderId() async {
    final cyls = await dao.listCylinders();
    return cyls.single.id;
  }

  test('addBailoutCarry + listBailoutCarry round-trip', () async {
    final cylId = await cylinderId();
    await dao.addBailoutCarry(
      diveId: 'dive-1',
      cylinderId: cylId,
      gasMix: '21/35',
      fillPressureBar: 200,
      bailoutOrder: 1,
    );
    final rows = await dao.listBailoutCarry('dive-1');
    expect(rows, hasLength(1));
    expect(rows.single.gasMix, '21/35');
    expect(rows.single.fillPressureBar, 200);
    expect(rows.single.bailoutOrder, 1);
  });

  Future<void> insertDive(String id, {int? dcFamily}) => ps.execute(
        'INSERT INTO dives (id, owner_id, dc_serial, dc_dive_number, '
        'start_time, end_time, dc_family, version, sync_status) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
        [id, 'test-user', 1, 1, 1000, 2000, dcFamily, 1, 0],
      );

  test('addBailoutCarry turns a dormant override into a manual row (#434)',
      () async {
    final cylId = await cylinderId();
    await dao.upsertBailoutCarryOverride('dive-1', cylId, '50',
        fillPressureBar: 150, bailoutOrder: 2);
    // Without the flag a live row is left alone.
    await dao.addBailoutCarry(
        diveId: 'dive-1', cylinderId: cylId, gasMix: '21', bailoutOrder: 1);
    expect((await dao.listBailoutCarry('dive-1')).single.origin, 'mix');

    await dao.addBailoutCarry(
        diveId: 'dive-1',
        cylinderId: cylId,
        gasMix: '21',
        bailoutOrder: 1,
        replaceOverride: true);
    var row = (await dao.listBailoutCarry('dive-1')).single;
    expect(row.origin, isNull);
    expect(row.gasMix, '21');
    expect(row.fillPressureBar, 150);
    expect(row.bailoutOrder, 1);

    // A manual row is never replaced, flag or not.
    await dao.addBailoutCarry(
        diveId: 'dive-1',
        cylinderId: cylId,
        gasMix: '100',
        bailoutOrder: 9,
        replaceOverride: true);
    row = (await dao.listBailoutCarry('dive-1')).single;
    expect(row.gasMix, '21');
  });

  test('addBailoutCarry copies the dive\'s dc_family', () async {
    final cylId = await cylinderId();
    await insertDive('dive-lib', dcFamily: 17);
    final id = await dao.addBailoutCarry(
      diveId: 'dive-lib',
      cylinderId: cylId,
      gasMix: '21/35',
      bailoutOrder: 1,
    );
    final row = await ps.get(
        'SELECT dc_family FROM dive_bailout_carry WHERE id = ?', [id]);
    expect(row['dc_family'], 17);
  });

  test('addBailoutCarry on a Shearwater dive leaves dc_family NULL',
      () async {
    final cylId = await cylinderId();
    await insertDive('dive-sw');
    final id = await dao.addBailoutCarry(
      diveId: 'dive-sw',
      cylinderId: cylId,
      gasMix: '21/35',
      bailoutOrder: 1,
    );
    final row = await ps.get(
        'SELECT dc_family FROM dive_bailout_carry WHERE id = ?', [id]);
    expect(row['dc_family'], isNull);
  });

  group('origin and override rows (#404)', () {
    test('addBailoutCarry leaves origin null, and revive resets it',
        () async {
      final cylId = await cylinderId();
      await dao.addBailoutCarry(
          diveId: 'dive-1', cylinderId: cylId, gasMix: '21/35', bailoutOrder: 1);
      expect((await dao.listBailoutCarry('dive-1')).single.origin, isNull);

      // An override cannot take over a live manual row, so remove it first.
      await dao.deleteBailoutCarry('dive-1:$cylId');
      await dao.upsertBailoutCarryOverride('dive-1', cylId, '21/35',
          fillPressureBar: 150, bailoutOrder: 2);
      expect((await dao.listBailoutCarry('dive-1')).single.origin, 'mix');

      await dao.deleteBailoutCarry('dive-1:$cylId');
      await dao.addBailoutCarry(
          diveId: 'dive-1', cylinderId: cylId, gasMix: '50', bailoutOrder: 1);
      final row = (await dao.listBailoutCarry('dive-1')).single;
      expect(row.origin, isNull);
      expect(row.gasMix, '50');
    });

    test('override upsert inserts a row with origin mix', () async {
      final cylId = await cylinderId();
      await insertDive('dive-1', dcFamily: 17);
      await dao.upsertBailoutCarryOverride('dive-1', cylId, '18/45',
          fillPressureBar: 180, bailoutOrder: 3);
      final row = (await dao.listBailoutCarry('dive-1')).single;
      expect(row.id, 'dive-1:$cylId');
      expect(row.origin, 'mix');
      expect(row.gasMix, '18/45');
      expect(row.fillPressureBar, 180);
      expect(row.bailoutOrder, 3);
      expect(row.version, 1);
      expect(row.syncStatus, 0);
      final raw = await ps.get(
          'SELECT dc_family FROM dive_bailout_carry WHERE id = ?', [row.id]);
      expect(raw['dc_family'], 17);
    });

    test('override upsert revives a soft-deleted row and bumps version',
        () async {
      final cylId = await cylinderId();
      await dao.addBailoutCarry(
          diveId: 'dive-1',
          cylinderId: cylId,
          gasMix: '21/35',
          fillPressureBar: 200,
          bailoutOrder: 1);
      await dao.deleteBailoutCarry('dive-1:$cylId');
      expect(await dao.listBailoutCarry('dive-1'), isEmpty);
      await dao.upsertBailoutCarryOverride('dive-1', cylId, '50',
          fillPressureBar: 120, bailoutOrder: 2);
      final row = (await dao.listBailoutCarry('dive-1')).single;
      expect(row.origin, 'mix');
      expect(row.deletedAt, isNull);
      expect(row.gasMix, '50');
      expect(row.fillPressureBar, 120);
      expect(row.bailoutOrder, 2);
      expect(row.version, 2);
    });

    test('addBailoutCarry leaves a live row alone (stale picker)', () async {
      final cylId = await cylinderId();
      await dao.upsertBailoutCarryOverride('dive-1', cylId, '50',
          fillPressureBar: 120, bailoutOrder: 2);
      final id = await dao.addBailoutCarry(
          diveId: 'dive-1',
          cylinderId: cylId,
          gasMix: '21/35',
          fillPressureBar: 200,
          bailoutOrder: 1);
      expect(id, 'dive-1:$cylId');
      final row = (await dao.listBailoutCarry('dive-1')).single;
      expect(row.origin, 'mix');
      expect(row.gasMix, '50');
      expect(row.fillPressureBar, 120);
      expect(row.bailoutOrder, 2);
      expect(row.version, 1);
    });

    test('override upsert leaves a live manual row untouched', () async {
      final cylId = await cylinderId();
      await dao.addBailoutCarry(
          diveId: 'dive-1',
          cylinderId: cylId,
          gasMix: '21/35',
          fillPressureBar: 200,
          bailoutOrder: 1);
      await dao.upsertBailoutCarryOverride('dive-1', cylId, '50',
          fillPressureBar: 120, bailoutOrder: 2);
      final row = (await dao.listBailoutCarry('dive-1')).single;
      expect(row.origin, isNull);
      expect(row.gasMix, '21/35');
      expect(row.fillPressureBar, 200);
      expect(row.bailoutOrder, 1);
      expect(row.version, 1);
    });

    test('reorder does not turn a live manual row into an override',
        () async {
      final cylId = await cylinderId();
      await dao.addBailoutCarry(
          diveId: 'dive-1',
          cylinderId: cylId,
          gasMix: '21/35',
          fillPressureBar: 200,
          bailoutOrder: 1);
      await dao.reorderBailoutCarry('dive-1', [
        (cylinderId: cylId, gasMix: '50', linked: true, order: 3),
      ]);
      final row = (await dao.listBailoutCarry('dive-1')).single;
      expect(row.origin, isNull);
      expect(row.gasMix, '21/35');
      expect(row.bailoutOrder, 1);
    });

    test('override upsert keeps the fill it is not given', () async {
      final cylId = await cylinderId();
      await dao.upsertBailoutCarryOverride('dive-1', cylId, '50',
          fillPressureBar: 120, bailoutOrder: 2);
      await dao.upsertBailoutCarryOverride('dive-1', cylId, '50',
          bailoutOrder: 4);
      final row = (await dao.listBailoutCarry('dive-1')).single;
      expect(row.fillPressureBar, 120);
      expect(row.bailoutOrder, 4);
    });

    test('reorderBailoutCarry writes overrides and manual orders together',
        () async {
      final linked = await cylinderId();
      await dao.addCylinder(
        label: 'Manual',
        role: CylinderRole.offboard,
        volumeLiters: 7,
        workingPressureBar: 200,
      );
      final manual =
          (await dao.listCylinders()).firstWhere((c) => c.label == 'Manual').id;
      await dao.addBailoutCarry(
          diveId: 'dive-1', cylinderId: manual, gasMix: '21', bailoutOrder: 2);
      await dao.upsertBailoutCarryOverride('dive-1', linked, '50',
          fillPressureBar: 150, bailoutOrder: 1);

      await dao.reorderBailoutCarry('dive-1', [
        (cylinderId: manual, gasMix: '21', linked: false, order: 1),
        (cylinderId: linked, gasMix: '50', linked: true, order: 2),
      ]);

      final rows = {
        for (final r in await dao.listBailoutCarry('dive-1')) r.cylinderId: r
      };
      expect(rows[manual]!.bailoutOrder, 1);
      expect(rows[manual]!.origin, isNull);
      expect(rows[manual]!.version, 2);
      expect(rows[linked]!.bailoutOrder, 2);
      expect(rows[linked]!.origin, 'mix');
      expect(rows[linked]!.fillPressureBar, 150);
    });

    test('reorderBailoutCarry inserts an override for a derived row',
        () async {
      final linked = await cylinderId();
      await dao.reorderBailoutCarry('dive-1', [
        (cylinderId: linked, gasMix: '50', linked: true, order: 3),
      ]);
      final row = (await dao.listBailoutCarry('dive-1')).single;
      expect(row.origin, 'mix');
      expect(row.bailoutOrder, 3);
      expect(row.fillPressureBar, isNull);
    });

    test('clearFill sets the fill to null (Reset to derived)', () async {
      final cylId = await cylinderId();
      await dao.upsertBailoutCarryOverride('dive-1', cylId, '50',
          fillPressureBar: 120, bailoutOrder: 2);
      await dao.upsertBailoutCarryOverride('dive-1', cylId, '50',
          clearFill: true);
      final row = (await dao.listBailoutCarry('dive-1')).single;
      expect(row.fillPressureBar, isNull);
      expect(row.bailoutOrder, 2);
      expect(row.origin, 'mix');
    });

    test('listBailoutCarryWithCylinders exposes origin', () async {
      final cylId = await cylinderId();
      await dao.upsertBailoutCarryOverride('dive-1', cylId, '50',
          bailoutOrder: 1);
      final joined = await dao.listBailoutCarryWithCylinders('dive-1');
      expect(joined.single.carry.origin, 'mix');
    });
  });

  test('watchDiveBailoutCarry fires on a cylinder change (bailout check)',
      () async {
    final cylId = await cylinderId();
    var events = 0;
    final sub = dao.watchDiveBailoutCarry().listen((_) => events++);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final before = events;
    await ps.execute(
        "UPDATE cylinders SET role = 'offboard' WHERE id = ?", [cylId]);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await sub.cancel();
    expect(events, greaterThan(before));
  });

  test('updateBailoutCarry mutates only specified fields', () async {
    final cylId = await cylinderId();
    await dao.addBailoutCarry(
      diveId: 'dive-1',
      cylinderId: cylId,
      gasMix: '21/35',
      bailoutOrder: 1,
    );
    final rowId = (await dao.listBailoutCarry('dive-1')).single.id;
    await dao.updateBailoutCarry(rowId, gasMix: '18/45');
    final updated = (await dao.listBailoutCarry('dive-1')).single;
    expect(updated.gasMix, '18/45');
    expect(updated.bailoutOrder, 1);
  });

  test('deleteBailoutCarry soft-deletes the row', () async {
    final cylId = await cylinderId();
    await dao.addBailoutCarry(
      diveId: 'dive-1',
      cylinderId: cylId,
      gasMix: '50',
      bailoutOrder: 1,
    );
    final id = (await dao.listBailoutCarry('dive-1')).single.id;
    await dao.deleteBailoutCarry(id);
    expect(await dao.listBailoutCarry('dive-1'), isEmpty);
  });

  test('listBailoutCarryWithCylinders joins physical cylinder', () async {
    final cylId = await cylinderId();
    await dao.addBailoutCarry(
      diveId: 'dive-1',
      cylinderId: cylId,
      gasMix: '50',
      bailoutOrder: 2,
    );
    final joined = await dao.listBailoutCarryWithCylinders('dive-1');
    expect(joined, hasLength(1));
    expect(joined.single.cylinder.label, 'AL40');
    expect(joined.single.carry.gasMix, '50');
  });

  test('list orders by bailoutOrder ascending', () async {
    final cyl1 = await cylinderId();
    await dao.addCylinder(
      label: 'AL40 #2',
      role: CylinderRole.bailout,
      bailoutOrder: 2,
      volumeLiters: 5.7,
      workingPressureBar: 207,
    );
    final cyls = await dao.listCylinders();
    final cyl2 = cyls.firstWhere((c) => c.label == 'AL40 #2').id;

    await dao.addBailoutCarry(
      diveId: 'd',
      cylinderId: cyl1,
      gasMix: '100',
      bailoutOrder: 3,
    );
    await dao.addBailoutCarry(
      diveId: 'd',
      cylinderId: cyl2,
      gasMix: '50',
      bailoutOrder: 1,
    );
    final ordered = await dao.listBailoutCarry('d');
    expect(ordered.map((r) => r.bailoutOrder).toList(), [1, 3]);
  });

  group('purgeOrphanedBailoutCarry', () {
    late EquipmentDao gcDao;
    late PowerSyncDatabase ps;

    setUp(() async {
      final rig = await openEquipmentDaoForTest(db);
      gcDao = rig.dao;
      ps = rig.ps;
    });

    test('removes rows whose dive is gone, keeps rows with a live dive',
        () async {
      // PowerSync's local schema enforces no NOT NULL, so a minimal dives row
      // is enough to make the FK parent "exist".
      await ps.execute('INSERT INTO dives (id) VALUES (?)', ['live-dive']);
      await gcDao.addBailoutCarry(
          diveId: 'live-dive', cylinderId: 'cyl-a', gasMix: '50', bailoutOrder: 1);
      // Orphan: references a dive that exists nowhere.
      await gcDao.addBailoutCarry(
          diveId: 'ghost', cylinderId: 'cyl-b', gasMix: '100', bailoutOrder: 1);

      final purged = await gcDao.purgeOrphanedBailoutCarry();
      expect(purged, 1);
      expect(await gcDao.listBailoutCarry('live-dive'), hasLength(1));
      // The orphan is gone from storage entirely (hard delete, not soft).
      final remaining =
          await ps.getAll('SELECT dive_id FROM dive_bailout_carry');
      expect(remaining.map((r) => r['dive_id']), ['live-dive']);
    });

    test('is a no-op when there are no orphans', () async {
      await ps.execute('INSERT INTO dives (id) VALUES (?)', ['d1']);
      await gcDao.addBailoutCarry(
          diveId: 'd1', cylinderId: 'c', gasMix: '21', bailoutOrder: 1);
      expect(await gcDao.purgeOrphanedBailoutCarry(), 0);
      expect(await ps.getAll('SELECT id FROM dive_bailout_carry'), hasLength(1));
    });

    test('leaves a soft-deleted dive\'s rows alone (its dives row still exists)',
        () async {
      // A soft-deleted dive keeps its row, so its bailout rows are NOT orphans
      // — the delete cascade owns them, not the GC.
      await ps.execute(
          'INSERT INTO dives (id, deleted_at) VALUES (?, ?)', ['soft', 123]);
      await gcDao.addBailoutCarry(
          diveId: 'soft', cylinderId: 'c', gasMix: '21', bailoutOrder: 1);
      expect(await gcDao.purgeOrphanedBailoutCarry(), 0);
    });
  });
}
