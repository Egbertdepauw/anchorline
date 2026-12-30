import 'package:ccrlogger/data/db/database.dart';
import 'package:ccrlogger/sync/cloud/powersync_schema.dart';
import 'package:ccrlogger/sync/cloud/sync_repair_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:powersync/powersync.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../_helpers/powersync_test_helper.dart';
import '../../_helpers/sentry_capture.dart';
import '../../_helpers/sync_repair_fixture.dart';

void main() {
  late PowerSyncDatabase ps;
  late FakeSupabaseServer server;
  late SyncRepairService repair;

  setUp(() async {
    ps = await openPowerSyncForTest();
    server = FakeSupabaseServer();
    final client = SupabaseClient(
      kFakeSupabaseUrl,
      'key',
      httpClient: server.client,
      authOptions: const AuthClientOptions(autoRefreshToken: false),
    );
    addTearDown(client.dispose);
    await client.auth.recoverSession(repairSessionJson());
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    repair = SyncRepairService(
      powerSyncDb: ps,
      supabase: () => client,
      db: db,
      syncStatus: kRepairSyncStatus,
    );
  });

  group('reassignTo', () {
    test('re-owns every synced table and the queued PUTs', () async {
      await seedRowsWithWrongOwner(ps);

      final result = await repair.reassignTo(kRepairUser);

      expect(result.report, kReassignReport);
      expect(result.stamped, {for (final t in kSyncedTableNames) t: 2});
      expect(result.patchedPuts, kSyncedTableNames.length * 2);
      expect(result.skippedNonPuts, kSyncedTableNames.length * 2);
      expect(result.failure, isNull);
      final owners = await ownersByTable(ps);
      for (final table in kSyncedTableNames) {
        expect(owners[table],
            {'none': kRepairUser, 'foreign': kRepairUser, 'own': kRepairUser},
            reason: table);
      }
    });

    // Re-assign takes its tables from the schema. One that is local-only or
    // has no owner needs an explicit exclusion there, with the reason.
    test('every table in the schema syncs and has an owner', () {
      for (final table in appSchema.tables) {
        expect(table.localOnly, isFalse, reason: table.name);
        expect(table.columns.map((c) => c.name), contains('owner_id'),
            reason: table.name);
      }
    });

    test('a second run changes nothing', () async {
      await seedRowsWithWrongOwner(ps);
      await repair.reassignTo(kRepairUser);
      final queue = await uploadQueue(ps);

      final result = await repair.reassignTo(kRepairUser);

      expect(result.stamped, isEmpty);
      expect(result.patchedPuts, 0);
      expect(await uploadQueue(ps), queue);
    });

    test('repairs the local rows without Supabase', () async {
      await ps.execute("INSERT INTO dives (id) VALUES ('none')");
      final offline = SyncRepairService(
        powerSyncDb: ps,
        supabase: () => throw StateError('not initialized'),
      );

      final result = await offline.reassignTo(kRepairUser);

      expect(result.stamped, {'dives': 1});
      expect(result.failure, isNull);
      expect(result.report,
          endsWith('  → ERROR: Bad state: not initialized\n'));
    });

    test('leaves an unreadable queue entry as it is and repairs the rest',
        () async {
      await ps.execute("INSERT INTO dives (id) VALUES ('none')");
      await setUploadQueue(ps, [
        'not json',
        '[1]',
        null,
        queuedOp('PUT', 'dives', 'none', {'version': 1}),
      ]);

      final result = await repair.reassignTo(kRepairUser);

      expect(result.failure, isNull);
      expect(result.stamped, {'dives': 1});
      expect(result.patchedPuts, 1);
      expect((await ownersByTable(ps))['dives'], {'none': kRepairUser});
      final queue = await uploadQueue(ps);
      expect(queue.take(3), [(1, 'not json'), (2, '[1]'), (3, null)]);
      expect(queue[3].$2, contains('"owner_id":"$kRepairUser"'));
      expect(result.report, contains('  (unreadable): 1\n'));
      expect(result.report, contains('  ps_crud #1: unreadable, left as it is ('));
      expect(result.report, contains('  ps_crud #2: unreadable, left as it is ('));
    });

    test('changes nothing when one of its writes fails', () async {
      await seedRowsWithWrongOwner(ps);
      final owners = await ownersByTable(ps);
      final queue = await uploadQueue(ps);
      // The queue is patched last, after every row was re-owned.
      await ps.execute('CREATE TRIGGER refuse BEFORE UPDATE ON ps_crud '
          "BEGIN SELECT RAISE(ABORT, 'disk trouble'); END");

      final result = await repair.reassignTo(kRepairUser);

      expect(result.failure, isNotNull);
      expect(result.stamped, isEmpty);
      expect(result.patchedPuts, 0);
      expect(result.report, contains('Nothing was changed.\n'));
      expect(result.report, isNot(contains('stamped 2')));
      expect(await ownersByTable(ps), owners);
      expect(await uploadQueue(ps), queue);
      expect(server.requests, isEmpty);
    });

    test('replays JSON columns as the regular upload sends them', () async {
      for (final op in ['PUT', 'PATCH']) {
        await setUploadQueue(
            ps, [queuedOp(op, 'dive_annotations', 'a', kQueuedJsonColumns)]);
        await repair.reassignTo(kRepairUser);
      }

      expect(server.requests, [
        'POST dive_annotations {$kSentJsonColumns,"id":"a"}',
        'PATCH dive_annotations?id=eq.a {$kSentJsonColumns}',
      ]);
    });

    test("does not replay an op of an account that isn't signed in", () async {
      await ps.execute("INSERT INTO dive_plans (id) VALUES ('p')");
      await setUploadQueue(ps, [
        queuedOp('PATCH', 'dive_plans', 'p', {'version': 2}),
      ]);

      final result = await repair.reassignTo(kOtherUser);

      expect(
          result.report,
          endsWith('  → belongs to another account; not sent, '
              'left in the queue\n'));
      expect(server.requests, isEmpty);
      expect((await uploadQueue(ps)).first.$1, 1);
    });

    test('reports a failure to Sentry without its text', () async {
      final sentry = await startSentryCapture();
      await ps.execute("INSERT INTO dives (id) VALUES ('secret-id')");
      await ps.execute('CREATE TRIGGER refuse BEFORE INSERT ON ps_crud '
          "BEGIN SELECT RAISE(ABORT, 'secret-text'); END");

      final result = await repair.reassignTo(kRepairUser);

      expect(result.failure, isNotNull);
      final event = (await sentry.waitFor(1)).single;
      expect(event.tags, {'area': 'sync_repair_reassign'});
      expect(event.exceptions!.single.value, startsWith('SqliteException'));
      expect(event.toJson().toString(), isNot(contains('secret')));
    });
  });

  group('pushQueue', () {
    test('sends what it may and leaves the rest queued', () async {
      await seedMixedUploadQueue(ps);
      server.refusedIds.add('refused');
      expect(await repair.queueLength(), 11);

      final result = await repair.pushQueue(keepGoing: () => true);

      expect(result.pushed, kMixedQueuePushed);
      expect(result.failed, 2);
      expect(result.otherAccount, 2);
      expect(result.errors, {
        'PostgrestException(message: refused by policy, code: 42501, '
            'details: null, hint: null)': 1,
        'FormatException: Unexpected character (at character 1)': 1,
      });
      expect(server.requests, kMixedQueueRequests);
      expect([for (final (id, _) in await uploadQueue(ps)) id], kMixedQueueLeft);
      expect(await repair.queueLength(), kMixedQueueLeft.length);
    });

    test('does not count a PATCH without data as pushed', () async {
      await setUploadQueue(ps, [queuedOp('PATCH', 'dives', 'no-data')]);

      final result = await repair.pushQueue(keepGoing: () => true);

      expect(result.pushed, 0);
      expect(result.failed, 0);
      expect(server.requests, isEmpty);
      expect(await repair.queueLength(), 0);
    });

    test('sends JSON columns as the regular upload does', () async {
      await setUploadQueue(ps, [
        queuedOp('PUT', 'dive_annotations', 'a', kQueuedJsonColumns),
        queuedOp('PATCH', 'dive_annotations', 'a', kQueuedJsonColumns),
      ]);

      await repair.pushQueue(keepGoing: () => true);

      expect(server.requests, [
        'POST dive_annotations {$kSentJsonColumns,"id":"a"}',
        'PATCH dive_annotations?id=eq.a {$kSentJsonColumns}',
      ]);
    });

    test('reports each kind of failure to Sentry once, without its text',
        () async {
      final sentry = await startSentryCapture();
      server.refusedIds.addAll(['secret-1', 'secret-2']);
      await setUploadQueue(ps, [
        queuedOp('PUT', 'dives', 'secret-1', {'owner_id': kRepairUser}),
        queuedOp('PUT', 'dives', 'secret-2', {'owner_id': kRepairUser}),
        'secret, not json',
      ]);

      final result = await repair.pushQueue(keepGoing: () => true);
      await Future<void>.delayed(const Duration(milliseconds: 100));

      expect(result.failed, 3);
      expect([for (final e in sentry.events) e.exceptions!.single.value],
          unorderedEquals(['PostgrestException', 'FormatException']));
      for (final event in sentry.events) {
        expect(event.tags, {'area': 'sync_repair_push'});
        expect(event.toJson().toString(), isNot(contains('secret')));
      }
    });

    test('works through several batches in queue order, past a refused op',
        () async {
      await setUploadQueue(ps, [
        for (var i = 1; i <= 120; i++) queuedOp('DELETE', 'dive_plans', 'p$i.'),
      ]);
      server.refusedIds.add('p50.');

      final result = await repair.pushQueue(keepGoing: () => true);

      expect(result.pushed, 119);
      expect(result.failed, 1);
      expect(server.requests,
          [for (var i = 1; i <= 120; i++) 'DELETE dive_plans?id=eq.p$i.']);
      expect([for (final (id, _) in await uploadQueue(ps)) id], [50]);
    });

    test('stops between batches when told to', () async {
      await setUploadQueue(ps, [
        for (var i = 1; i <= 60; i++) queuedOp('DELETE', 'dive_plans', 'p$i'),
      ]);
      var asked = 0;

      final result = await repair.pushQueue(keepGoing: () => asked++ == 0);

      expect(result.pushed, 50);
      expect(await repair.queueLength(), 10);
    });
  });
}
