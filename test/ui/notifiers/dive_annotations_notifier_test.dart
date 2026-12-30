import 'dart:async';
import 'dart:io';

import 'package:ccrlogger/data/db/database.dart';
import 'package:ccrlogger/data/db/dive_annotations_dao.dart';
import 'package:ccrlogger/data/db/equipment_dao.dart';
import 'package:ccrlogger/sync/cloud/ccrlogger_backend_connector.dart'
    show SessionSource;
import 'package:ccrlogger/sync/cloud/powersync_schema.dart';
import 'package:ccrlogger/ui/notifiers/dive_annotations_notifier.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:powersync/powersync.dart' hide SyncStatus;
import 'package:subsurface_core/data/models/annotation.dart' as dom;
import 'package:supabase_flutter/supabase_flutter.dart' show Session;

class _FakeSessionSource implements SessionSource {
  @override
  Session? get currentSession => null;
  @override
  Future<void> refreshSession() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late Directory tmpDir;
  late PowerSyncDatabase psDb;
  late DiveAnnotationsDao annotationsDao;
  late EquipmentDao equipmentDao;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    tmpDir = await Directory.systemTemp.createTemp('ccrlogger_psync_');
    psDb = PowerSyncDatabase(
      schema: appSchema,
      path: p.join(tmpDir.path, 'powersync.db'),
    );
    await psDb.initialize();
    equipmentDao = EquipmentDao(db, psDb, _FakeSessionSource());
    annotationsDao = DiveAnnotationsDao(psDb, _FakeSessionSource());
  });

  tearDown(() async {
    await psDb.close();
    await db.close();
    if (await tmpDir.exists()) {
      await tmpDir.delete(recursive: true);
    }
  });

  test('load → set fields → dirty == true → save → dirty == false', () async {
    final n = DiveAnnotationsNotifier(annotationsDao, equipmentDao);
    await n.load('dive_x');
    expect(n.dirty, isFalse);

    n.setSiteName('Test Site');
    expect(n.dirty, isTrue);

    await n.save();
    expect(n.dirty, isFalse);

    final got = await annotationsDao.get('dive_x');
    expect(got?.siteName, 'Test Site');
  });

  test('overhead: set, dirty, saved against the loaded (annotations) id',
      () async {
    final n = DiveAnnotationsNotifier(annotationsDao, equipmentDao);
    // A merged dive loads its earliest real member, never the group id.
    await n.load('earliest_member');
    expect(n.overhead, isNull);
    n.setOverhead(true);
    expect(n.dirty, isTrue);
    expect(n.overhead, isTrue);
    await n.save();

    expect((await annotationsDao.get('earliest_member'))!.overhead, isTrue);
    expect(await annotationsDao.get('merged-group-id'), isNull);

    await n.load('earliest_member');
    n.setOverhead(null);
    await n.save();
    expect((await annotationsDao.get('earliest_member'))!.overhead, isNull);
  });

  test('save persists cylinder mappings', () async {
    final n = DiveAnnotationsNotifier(annotationsDao, equipmentDao);
    await n.load('dive_y');
    n.setCylinderForMix(0, 'cyl_o2');
    n.setCylinderForMix(1, null);
    await n.save();

    final rows = await equipmentDao.listCylindersForDive('dive_y');
    expect(rows, hasLength(2));
    expect(rows.firstWhere((r) => r.gasMixIndex == 0).cylinderId, 'cyl_o2');
    expect(rows.firstWhere((r) => r.gasMixIndex == 1).cylinderId, isNull);
  });

  test('clearing a previously-set siteName persists null to the DB', () async {
    final n = DiveAnnotationsNotifier(annotationsDao, equipmentDao);
    await n.load('dive_clear');
    n.setSiteName('Black Lagoon');
    await n.save();
    expect((await annotationsDao.get('dive_clear'))!.siteName, 'Black Lagoon');

    await n.load('dive_clear');
    n.setSiteName(null);
    await n.save();
    expect((await annotationsDao.get('dive_clear'))?.siteName, isNull);
  });

  test('setDivemaster updates value and marks dirty', () async {
    final n = DiveAnnotationsNotifier(annotationsDao, equipmentDao);
    await n.load('dive_dm_3');
    expect(n.divemaster, isNull);

    n.setDivemaster('Alex');

    expect(n.divemaster, 'Alex');
    expect(n.dirty, isTrue);
  });

  group('displayDecoAlgorithm', () {
    test('defaults to zhl16c when annotation field is null', () async {
      final n = DiveAnnotationsNotifier(annotationsDao, equipmentDao);
      await n.load('dive_algo_1');
      expect(n.displayDecoAlgorithm, 'zhl16c');
    });

    test('setDisplayDecoAlgorithm updates value, marks dirty, notifies',
        () async {
      final n = DiveAnnotationsNotifier(annotationsDao, equipmentDao);
      await n.load('dive_algo_2');
      var notifyCount = 0;
      n.addListener(() => notifyCount++);
      n.setDisplayDecoAlgorithm('vpmb');
      expect(n.displayDecoAlgorithm, 'vpmb');
      expect(n.dirty, isTrue);
      expect(notifyCount, greaterThan(0));
    });

    test('setDisplayDecoAlgorithm no-ops on identical value', () async {
      final n = DiveAnnotationsNotifier(annotationsDao, equipmentDao);
      await n.load('dive_algo_3');
      // First set to establish a non-default value, then reset dirty.
      n.setDisplayDecoAlgorithm('vpmb');
      await n.save();
      expect(n.dirty, isFalse);
      var notifyCount = 0;
      n.addListener(() => notifyCount++);
      // Setting the same value again must be a no-op.
      n.setDisplayDecoAlgorithm('vpmb');
      expect(notifyCount, 0);
      expect(n.dirty, isFalse);
    });

    test('setDisplayDecoAlgorithm persists to DB after save', () async {
      final n = DiveAnnotationsNotifier(annotationsDao, equipmentDao);
      await n.load('dive_algo_4');
      n.setDisplayDecoAlgorithm('vpmb');
      await n.save();
      final got = await annotationsDao.get('dive_algo_4');
      expect(got?.displayDecoAlgorithm, 'vpmb');
    });

    test('getter defaults to zhl16c when DB has null', () async {
      final n = DiveAnnotationsNotifier(annotationsDao, equipmentDao);
      await n.load('dive_algo_5');
      // Save without setting the algo — persists null.
      await n.save();
      // Re-load from DB.
      await n.load('dive_algo_5');
      expect(n.displayDecoAlgorithm, 'zhl16c');
    });
  });

  test('save after removing an unassigned cylinder does not bring it back',
      () async {
    final cyl = await equipmentDao.addCylinder(
      label: 'AL80',
      role: 'diluent',
      volumeLiters: 11.1,
      workingPressureBar: 207,
    );
    await equipmentDao.setDiveCylinder('dive_u', 0, cyl);
    await equipmentDao.setDiveCylinder('dive_u', -1, cyl);
    final n = DiveAnnotationsNotifier(annotationsDao, equipmentDao);
    await n.load('dive_u');
    expect(n.unassignedCylinders.keys, [-1]);

    // The save starts while the removal is still writing.
    final removal = n.removeUnassignedCylinder(-1);
    await n.save();
    await removal;

    final rows = await psDb.getAll(
        'SELECT gas_mix_index FROM dive_cylinders '
        'WHERE dive_id = ? AND deleted_at IS NULL',
        ['dive_u']);
    expect([for (final r in rows) r['gas_mix_index']], [0]);
  });

  group('save with writes still pending (#452)', () {
    late _GatedAnnotationsDao gatedAnnotations;
    late _GatedEquipmentDao gatedEquipment;
    late DiveAnnotationsNotifier n;

    setUp(() async {
      gatedAnnotations = _GatedAnnotationsDao(psDb);
      gatedEquipment = _GatedEquipmentDao(db, psDb);
      n = DiveAnnotationsNotifier(gatedAnnotations, gatedEquipment);
      await n.load('dive_race');
    });

    test('an edit during the annotation write stays dirty', () async {
      final gate = gatedAnnotations.gate = Completer<void>();
      n.setNotes('first');
      final save = n.save();
      n.setNotes('second');
      gate.complete();
      await save;

      expect((await annotationsDao.get('dive_race'))!.notes, 'first');
      expect(n.dirty, isTrue);

      await n.save();
      expect((await annotationsDao.get('dive_race'))!.notes, 'second');
      expect(n.dirty, isFalse);
    });

    test('a cylinder edit during the cylinder write stays dirty', () async {
      final gate = gatedEquipment.gate = Completer<void>();
      n.setCylinderForMix(0, 'cyl_a');
      final save = n.save();
      await gatedEquipment.started.future;
      n.setCylinderForMix(0, 'cyl_b');
      n.setCylinderForMix(1, 'cyl_c');
      gate.complete();
      await save;
      expect(n.dirty, isTrue);

      await n.save();
      final rows = await equipmentDao.listCylindersForDive('dive_race');
      expect({for (final r in rows) r.gasMixIndex: r.cylinderId},
          {0: 'cyl_b', 1: 'cyl_c'});
      expect(n.dirty, isFalse);
    });

    test('an overlapping save waits, then writes only the later edit',
        () async {
      final gate = gatedAnnotations.gate = Completer<void>();
      n.setNotes('first');
      final firstSave = n.save();
      n.setNotes('second');
      final secondSave = n.save();
      final thirdSave = n.save();
      await pumpEventQueue();
      expect(gatedAnnotations.upserts, ['first']);

      gate.complete();
      await Future.wait([firstSave, secondSave, thirdSave]);
      // The third save finds nothing left to write.
      expect(gatedAnnotations.upserts, ['first', 'second']);
      expect((await annotationsDao.get('dive_race'))!.notes, 'second');
      expect(n.dirty, isFalse);
    });

    test('a failed cylinder write keeps the edit for the next save', () async {
      final gate = gatedEquipment.gate = Completer<void>();
      n.setCylinderForMix(0, 'cyl_a');
      final failed = expectLater(n.save(), throwsStateError);
      await gatedEquipment.started.future;
      gate.completeError(StateError('write failed'));
      await failed;
      expect(n.dirty, isTrue);

      gatedEquipment.gate = null;
      await n.save();
      final rows = await equipmentDao.listCylindersForDive('dive_race');
      expect(rows.single.cylinderId, 'cyl_a');
      expect(n.dirty, isFalse);
    });

    test('removing an unassigned cylinder mid-save does not bring it back',
        () async {
      await equipmentDao.setDiveCylinder('dive_race', -1, 'cyl_a');
      await n.load('dive_race');
      final gate = gatedAnnotations.gate = Completer<void>();
      n.setCylinderForMix(-1, 'cyl_b');
      final save = n.save();
      await n.removeUnassignedCylinder(-1);
      gate.complete();
      await save;

      expect(await equipmentDao.listCylindersForDive('dive_race'), isEmpty);
    });

    test('a save finishing after dispose still writes both parts', () async {
      final gate = gatedAnnotations.gate = Completer<void>();
      n.setNotes('kept');
      n.setCylinderForMix(0, 'cyl_a');
      final save = n.save();
      n.dispose();
      gate.complete();
      await save;

      expect((await annotationsDao.get('dive_race'))!.notes, 'kept');
      final rows = await equipmentDao.listCylindersForDive('dive_race');
      expect(rows.single.cylinderId, 'cyl_a');
    });
  });

  test('a load finishing after dispose does not notify (#452)', () async {
    final n = DiveAnnotationsNotifier(annotationsDao, equipmentDao);
    final load = n.load('dive_gone');
    n.dispose();
    await load;
    expect(n.loaded, isFalse);
  });
}

/// Holds each annotation write until [gate] completes, then runs it for real.
class _GatedAnnotationsDao extends DiveAnnotationsDao {
  _GatedAnnotationsDao(PowerSyncDatabase ps) : super(ps, _FakeSessionSource());

  Completer<void>? gate;

  /// The notes of every write asked for, in order.
  final List<String?> upserts = [];

  @override
  Future<void> upsert(dom.DiveAnnotation a) async {
    upserts.add(a.notes);
    await gate?.future;
    await super.upsert(a);
  }
}

/// Holds each cylinder write until [gate] completes, then runs it for real.
class _GatedEquipmentDao extends EquipmentDao {
  _GatedEquipmentDao(AppDatabase db, PowerSyncDatabase ps)
      : super(db, ps, _FakeSessionSource());

  Completer<void>? gate;

  /// Completes when the first cylinder write is asked for.
  final Completer<void> started = Completer<void>();

  @override
  Future<void> setDiveCylinders(
    String diveId,
    List<({int gasMixIndex, String? cylinderId})> mappings,
  ) async {
    if (!started.isCompleted) started.complete();
    await gate?.future;
    await super.setDiveCylinders(diveId, mappings);
  }
}
