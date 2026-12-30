import 'dart:io';
import 'package:ccrlogger/data/db/database.dart';
import 'package:ccrlogger/data/db/dive_annotations_dao.dart';
import 'package:ccrlogger/data/db/dive_dao.dart';
import 'package:ccrlogger/data/db/dive_merge_dao.dart';
import 'package:subsurface_core/shearwater/parser/dive_converter.dart';
import 'package:ccrlogger/shearwater/parser/dive_parser.dart';
import 'package:subsurface_core/shearwater/parser/hardware.dart';
import 'package:ccrlogger/ui/notifiers/dive_list_notifier.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:powersync/powersync.dart' hide SyncStatus;
import 'package:sqlite_async/sqlite_async.dart' show SqliteWriteContext;

import '../../_helpers/powersync_test_helper.dart';

/// Serves a log of a few thousand dives without importing them.
class _LargeLogDao extends DiveDao {
  _LargeLogDao(super.db, super.ps, super.session, this.log);

  final List<Dive> log;

  @override
  Future<List<Dive>> getAllDives() async => log;
}

/// Counts how often the list reads the log.
class _CountingDiveDao extends DiveDao {
  _CountingDiveDao(super.drift, super.ps, super.session);

  int loads = 0;

  @override
  Future<List<Dive>> getAllDives() {
    loads++;
    return super.getAllDives();
  }
}

/// Copies a stored dive the way a PowerSync download writes one: straight into
/// the table under the `dives` view, without an upload queue entry.
Future<void> _syncDown(SqliteWriteContext tx, String fromId, String id) =>
    tx.execute(
      'INSERT INTO ps_data__dives (id, data) '
      'SELECT ?, data FROM ps_data__dives WHERE id = ?',
      [id, fromId],
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late AppDatabase db;
  late PowerSyncDatabase psDb;
  late DiveDao dao;
  late DiveAnnotationsDao annotationsDao;
  late DiveMergeDao mergeDao;
  late DiveListNotifier notifier;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    psDb = await openPowerSyncForTest();
    dao = DiveDao(db, psDb, FakeSessionSource());
    annotationsDao = DiveAnnotationsDao(psDb, FakeSessionSource());
    mergeDao = DiveMergeDao(psDb, FakeSessionSource());
    notifier = DiveListNotifier(dao, annotationsDao, mergeDao);

    // Dispose the notifier BEFORE openPowerSyncForTest's own addTearDown
    // closes psDb. addTearDowns run last-registered-first, so this one (added
    // after the helper's) runs first: it flips _disposed and cancels the
    // annotation/merge watch subscriptions, then pumpEventQueue drains any
    // watch-triggered loadDives() still in flight from a late write
    // (renumber/reset) while psDb is still open. Without this, the pool closes
    // mid-read and the refresh throws "connection pool is closed" as an
    // unhandled async error — flaky on CI (#62).
    addTearDown(() async {
      notifier.dispose();
      await pumpEventQueue();
    });

    for (final num in [711, 712, 718]) {
      final data = File('test/fixtures/dives/dive_$num.bin').readAsBytesSync();
      final parser = ShearwaterDiveParser(model: ShearwaterModel.petrel3);
      final parsed = parser.parse(data);
      final converted = DiveConverter.convert(
        parsed: parsed, dcSerial: 0xB89641E4, dcDiveNumber: num,
        dcModel: ShearwaterModel.petrel3,
      );
      await dao.importDive(converted: converted, rawBlob: data, parserVersion: 1);
    }
  });

  tearDown(() async {
    await db.close();
  });

  test('loadDives populates dives list', () async {
    await notifier.loadDives();
    expect(notifier.dives, hasLength(3));
  });

  test('dives are ordered by start time descending', () async {
    await notifier.loadDives();
    for (var i = 1; i < notifier.dives.length; i++) {
      expect(notifier.dives[i].startTime, lessThanOrEqualTo(notifier.dives[i - 1].startTime));
    }
  });

  test('groupedByMonth groups dives correctly', () async {
    await notifier.loadDives();
    final groups = notifier.groupedByMonth;
    expect(groups, isNotEmpty);
    for (final key in groups.keys) {
      expect(key, matches(RegExp(r'^[A-Z][a-z]+ \d{4}$')));
    }
  });

  test('getSparklineData returns depth data for a dive', () async {
    await notifier.loadDives();
    final diveId = notifier.dives.first.id;
    final depths = await notifier.getSparklineData(diveId);
    expect(depths, isNotNull);
    expect(depths!.length, greaterThan(0));
  });

  test('getSparklineData caches results', () async {
    await notifier.loadDives();
    final diveId = notifier.dives.first.id;
    final depths1 = await notifier.getSparklineData(diveId);
    final depths2 = await notifier.getSparklineData(diveId);
    expect(identical(depths1, depths2), isTrue);
  });

  test('sequenceByDiveId returns custom userDiveNumber when set', () async {
    await notifier.loadDives();
    // _dives is newest-first; the newest dive gets auto number N (3).
    // Set a custom number on it and verify the override wins.
    final newestId = notifier.dives.first.id;
    await annotationsDao.setUserDiveNumbers({newestId: 99});
    await notifier.loadDives();
    expect(notifier.sequenceByDiveId[newestId], 99);
  });

  test('sequenceByDiveId falls back to auto sequence when no custom number', () async {
    await notifier.loadDives();
    final n = notifier.dives.length;
    // Without any custom numbers, newest dive should be n, oldest should be 1.
    expect(notifier.sequenceByDiveId[notifier.dives.first.id], n);
    expect(notifier.sequenceByDiveId[notifier.dives.last.id], 1);
  });

  test('sequenceByDiveId continues auto numbers from renumbered anchors', () async {
    await notifier.loadDives();
    // _dives is newest-first. Give the two older dives explicit numbers and
    // leave the newest unnumbered: it must continue from the newest anchor
    // (717 + 1 = 718), not fall back to its chronological position (3).
    final oldestId = notifier.dives.last.id;
    final midId = notifier.dives[1].id;
    final newestId = notifier.dives.first.id;
    await annotationsDao.setUserDiveNumbers({oldestId: 716, midId: 717});
    await notifier.loadDives();
    final seq = notifier.sequenceByDiveId;
    expect(seq[oldestId], 716);
    expect(seq[midId], 717);
    expect(seq[newestId], 718,
        reason: 'unnumbered newest dive should continue from the anchor');
  });

  test('selectAll selects all list items and enters selection mode', () async {
    await notifier.loadDives();
    notifier.selectAll();
    expect(notifier.selectionMode, isTrue);
    expect(notifier.selectedDiveIds.length, notifier.listItems.length);
  });

  test('renumberSelected assigns sequential numbers from start', () async {
    await notifier.loadDives();
    notifier.selectAll();
    await notifier.renumberSelected(10);
    // After renumber, selection is cleared and dives are reloaded.
    expect(notifier.selectionMode, isFalse);
    expect(notifier.selectedDiveIds, isEmpty);
    // The 3 dives should now have numbers 10, 11, 12 (oldest → newest).
    final seq = notifier.sequenceByDiveId;
    final numbers = seq.values.toList()..sort();
    expect(numbers, [10, 11, 12]);
    // Verify date ordering: _dives is newest-first, so dives.last is the
    // chronologically oldest and must receive the start number (10);
    // dives.first is the newest and must receive the highest number (12).
    final oldestId = notifier.dives.last.id;
    final newestId = notifier.dives.first.id;
    expect(seq[oldestId], 10,
        reason: 'chronologically oldest dive should receive start number');
    expect(seq[newestId], 12,
        reason: 'chronologically newest dive should receive highest number');
  });

  test('resetNumberingSelected clears custom numbers back to auto', () async {
    await notifier.loadDives();
    // Set a custom number on the newest dive then reset it.
    final id = notifier.dives.first.id;
    await annotationsDao.setUserDiveNumbers({id: 99});
    await notifier.loadDives();
    expect(notifier.sequenceByDiveId[id], 99);

    notifier.enterSelectionMode(id);
    await notifier.resetNumberingSelected();
    // Auto sequence: newest dive = length of list (3).
    expect(notifier.sequenceByDiveId[id], notifier.dives.length);
    expect(notifier.selectionMode, isFalse);
  });

  test('the lookups are built once per load, not once per tile', () async {
    const logSize = 3000;
    await notifier.loadDives();
    final template = notifier.dives.first;
    final log = [
      for (var i = logSize; i > 0; i--)
        template.copyWith(id: 'dive-$i', startTime: template.startTime + i),
    ];
    final large = DiveListNotifier(
        _LargeLogDao(db, psDb, FakeSessionSource(), log),
        annotationsDao,
        mergeDao);
    addTearDown(large.dispose);
    await large.loadDives();

    final sequences = Set<Map<String, int>>.identity();
    final annotations = Set<Map<String, Object>>.identity();
    for (final _ in large.listItems) {
      sequences.add(large.sequenceByDiveId);
      annotations.add(large.annotationsByDiveId);
    }

    expect(large.listItems, hasLength(logSize));
    expect(sequences, hasLength(1));
    expect(annotations, hasLength(1));
    expect(large.sequenceByDiveId['dive-1'], 1);
    expect(large.sequenceByDiveId['dive-$logSize'], logSize);
  });

  test('the lookups follow a delete and its undo', () async {
    await notifier.loadDives();
    final newestId = notifier.dives.first.id;
    final oldestId = notifier.dives.last.id;
    await annotationsDao.setUserDiveNumbers({oldestId: 50});
    await notifier.loadDives();
    expect(notifier.sequenceByDiveId[newestId], 52);

    await notifier.softDeleteDive(oldestId);
    expect(notifier.sequenceByDiveId.containsKey(oldestId), isFalse);
    expect(notifier.annotationsByDiveId.containsKey(oldestId), isFalse);
    expect(notifier.sequenceByDiveId[newestId], 2);

    await notifier.restoreDive(oldestId);
    expect(notifier.annotationsByDiveId[oldestId]!.userDiveNumber, 50);
    expect(notifier.sequenceByDiveId[newestId], 52);
  });

  test('the lookups keep every merged member under its own id', () async {
    await notifier.loadDives();
    final ids = notifier.dives.map((d) => d.id).toList();
    final before = Map.of(notifier.sequenceByDiveId);

    await mergeDao.mergeDives([ids[0], ids[1]]);
    await notifier.loadDives();
    final groupId = notifier.links.first.groupId;

    expect(notifier.listItems, hasLength(2));
    expect(notifier.sequenceByDiveId, before);
    expect(notifier.sequenceByDiveId.containsKey(groupId), isFalse);

    await notifier.unmergeGroup(groupId);
    expect(notifier.sequenceByDiveId, before);
  });

  test('a filter or search leaves the lookups alone', () async {
    await notifier.loadDives();
    final before = Map.of(notifier.sequenceByDiveId);
    notifier.setSearchQuery('no dive matches this');
    expect(notifier.listItems, isEmpty);
    expect(notifier.sequenceByDiveId, before);
  });

  group('a dive that arrives by sync alone', () {
    const syncedDives = 200;
    const fewLoads = 10;
    const patience = Duration(seconds: 10);
    // Longer than PowerSync's 30 ms watch throttle, so a pending event is out.
    const quiet = Duration(milliseconds: 300);

    late _CountingDiveDao countingDao;
    late DiveListNotifier watching;
    late String storedId;

    /// Waits until no load has started for [quiet].
    Future<void> settle() async {
      int before;
      do {
        before = countingDao.loads;
        await Future<void>.delayed(quiet);
      } while (countingDao.loads != before);
    }

    /// Polls rather than waiting a fixed time, which fails on a busy machine.
    Future<void> waitForDives(int count) async {
      final waited = Stopwatch()..start();
      while (watching.dives.length != count && waited.elapsed < patience) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }

    setUp(() async {
      countingDao = _CountingDiveDao(db, psDb, FakeSessionSource());
      watching = DiveListNotifier(countingDao, annotationsDao, mergeDao);
      await watching.loadDives();
      storedId = watching.dives.first.id;
      // The watches' initial events load too; they must not be what shows
      // the synced dive.
      await settle();
      countingDao.loads = 0;
    });

    test('shows without a manual reload', () async {
      addTearDown(watching.dispose);
      await psDb.writeTransaction((tx) => _syncDown(tx, storedId, 'synced'));
      await waitForDives(4);
      expect(watching.dives.map((d) => d.id), contains('synced'));
    });

    test('a transaction with many dives loads the list a few times at most',
        () async {
      addTearDown(watching.dispose);
      await psDb.writeTransaction((tx) async {
        for (var i = 0; i < syncedDives; i++) {
          await _syncDown(tx, storedId, 'synced-$i');
        }
      });
      await waitForDives(3 + syncedDives);
      await settle();
      expect(watching.dives, hasLength(3 + syncedDives));
      expect(countingDao.loads, lessThan(fewLoads));
    });

    test('loads nothing after dispose', () async {
      watching.dispose();
      await psDb.writeTransaction((tx) => _syncDown(tx, storedId, 'synced'));
      await settle();
      expect(countingDao.loads, 0);
    });
  });
}
