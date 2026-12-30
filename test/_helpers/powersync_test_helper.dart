/// Test helper for opening a real [PowerSyncDatabase] backed by a tmpdir
/// SQLite file. PowerSync's native open factory does not accept `:memory:`
/// — it loads its sync extension into a real on-disk file — so each test
/// gets its own temp directory that is cleaned up on tear-down.
library;

import 'dart:io';

import 'package:ccrlogger/data/db/database.dart';
import 'package:ccrlogger/data/db/dive_dao.dart';
import 'package:ccrlogger/data/db/dive_merge_dao.dart';
import 'package:ccrlogger/data/db/equipment_dao.dart';
import 'package:ccrlogger/sync/cloud/ccrlogger_backend_connector.dart'
    show SessionSource;
import 'package:ccrlogger/sync/cloud/powersync_schema.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:powersync/powersync.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show Session, User;

/// In-memory [SessionSource] for tests; defaults to "no session".
class FakeSessionSource implements SessionSource {
  Session? _session;
  FakeSessionSource([this._session]);

  void setUserId(String userId, {String email = 'test@test.test'}) {
    final user = User(
      id: userId,
      appMetadata: const {},
      userMetadata: const {},
      aud: 'authenticated',
      email: email,
      createdAt: DateTime.now().toIso8601String(),
    );
    _session = Session(accessToken: 't', tokenType: 'bearer', user: user);
  }

  void clear() => _session = null;

  @override
  Session? get currentSession => _session;
  @override
  Future<void> refreshSession() async {}
}

/// The databases the running test has open, for [testPowerSyncWidgets].
final _openDatabases = <PowerSyncDatabase>[];

/// Opens a fresh PowerSync database in a unique tmpdir and registers
/// teardown via [addTearDown] so callers don't have to clean up manually.
/// Widget tests whose widgets read it belong in [testPowerSyncWidgets].
Future<PowerSyncDatabase> openPowerSyncForTest() async {
  final tmpDir = await Directory.systemTemp.createTemp('ccrlogger_psync_');
  final db = PowerSyncDatabase(
    schema: appSchema,
    path: p.join(tmpDir.path, 'powersync.db'),
  );
  await db.initialize();
  _openDatabases.add(db);
  addTearDown(() async {
    _openDatabases.remove(db);
    // Without this limit an unfinished read blocks the run for 10 minutes and
    // reports nothing useful.
    await db.close().timeout(
          const Duration(seconds: 30),
          onTimeout: () => throw StateError(
              'PowerSync close() hangs. If a widget reads this database, use '
              'testPowerSyncWidgets.'),
        );
    await _deleteTempDir(tmpDir);
  });
  return db;
}

/// SQLite can still be removing its -wal and -shm files after close, and a
/// recursive delete fails when a file goes missing under it. Try again then.
Future<void> _deleteTempDir(Directory dir) async {
  for (var attempt = 1; await dir.exists(); attempt++) {
    try {
      await dir.delete(recursive: true);
      return;
    } on FileSystemException {
      if (attempt == 5) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }
}

/// [testWidgets] for widgets that read PowerSync themselves.
///
/// Such a read belongs to the test's fake-async zone, so it only finishes when
/// the test pumps. The same goes for the worker isolate a read may start.
/// `close()` waits for both (sqlite_async 0.14.5 and later) and first runs a
/// query of its own (powersync 2.3.2 and later), so in teardown, when nothing
/// can pump any more, it would hang. So the widgets are unmounted and the
/// databases closed here, while the test can still pump.
void testPowerSyncWidgets(
  String description,
  WidgetTesterCallback body, {
  TestVariant<Object?> variant = const DefaultTestVariant(),
}) {
  testWidgets(description, variant: variant, (tester) async {
    try {
      await body(tester);
    } finally {
      await tester.pumpWidget(const SizedBox());
      for (final db in _openDatabases.toList()) {
        await _finishReads(tester, db);
        await _pumpUntilDone(tester, db.close);
      }
    }
  });
}

/// Pumps until no read or write is left on [db]. Closing earlier would abort
/// the next read of a widget that does several in a row.
Future<void> _finishReads(WidgetTester tester, PowerSyncDatabase db) async {
  while (true) {
    await tester.pump(const Duration(milliseconds: 10));
    // Exclusive access is granted once every earlier read and write is done.
    // Getting it without pumping, with no fake-zone microtask waiting, means
    // that none was left. Otherwise ask again: the code that just ran may have
    // started the next read.
    final pumps = await _pumpUntilDone(
        tester, () => db.database.withAllConnections((_, _) async {}));
    if (pumps == 0 && tester.binding.microtaskCount == 0) return;
  }
}

/// Runs [action] on real time, pumping in between until it completes. Returns
/// how many pumps that took, and fails when it never completes.
Future<int> _pumpUntilDone(
    WidgetTester tester, Future<void> Function() action) async {
  final elapsed = Stopwatch()..start();
  var done = false;
  late final Future<void> result;
  await tester.runAsync(() async {
    result = action().then((_) => done = true);
    await result.timeout(const Duration(milliseconds: 50), onTimeout: () {});
  });
  var pumps = 0;
  while (!done) {
    if (elapsed.elapsed > const Duration(seconds: 20)) {
      fail('A PowerSync read, write or close() never finished.');
    }
    await tester.pump(const Duration(milliseconds: 10));
    pumps++;
    await tester.runAsync(() =>
        result.timeout(const Duration(milliseconds: 10), onTimeout: () {}));
  }
  return pumps;
}

/// Convenience: build an [EquipmentDao] wired to fresh Drift + PowerSync
/// instances, with a [FakeSessionSource] (signed-in test user by default
/// so `owner_id` gets stamped on writes).
Future<EquipmentDaoTestRig> openEquipmentDaoForTest(AppDatabase drift) async {
  final ps = await openPowerSyncForTest();
  final session = FakeSessionSource()..setUserId('test-user');
  final dao = EquipmentDao(drift, ps, session);
  return EquipmentDaoTestRig(dao: dao, ps: ps, session: session);
}

class EquipmentDaoTestRig {
  final EquipmentDao dao;
  final PowerSyncDatabase ps;
  final FakeSessionSource session;
  EquipmentDaoTestRig({
    required this.dao,
    required this.ps,
    required this.session,
  });
}

/// Convenience: build a [DiveDao] wired to fresh Drift + PowerSync
/// instances, with a [FakeSessionSource] (signed-in test user by default).
Future<DiveDaoTestRig> openDiveDaoForTest(AppDatabase drift) async {
  final ps = await openPowerSyncForTest();
  final session = FakeSessionSource()..setUserId('test-user');
  final dao = DiveDao(drift, ps, session);
  return DiveDaoTestRig(dao: dao, ps: ps, session: session);
}

class DiveDaoTestRig {
  final DiveDao dao;
  final PowerSyncDatabase ps;
  final FakeSessionSource session;
  DiveDaoTestRig({
    required this.dao,
    required this.ps,
    required this.session,
  });
}

Future<DiveMergeDaoTestRig> openDiveMergeDaoForTest() async {
  final ps = await openPowerSyncForTest();
  final session = FakeSessionSource()..setUserId('test-user');
  final dao = DiveMergeDao(ps, session);
  return DiveMergeDaoTestRig(dao: dao, ps: ps, session: session);
}

class DiveMergeDaoTestRig {
  final DiveMergeDao dao;
  final PowerSyncDatabase ps;
  final FakeSessionSource session;
  DiveMergeDaoTestRig({
    required this.dao,
    required this.ps,
    required this.session,
  });
}
