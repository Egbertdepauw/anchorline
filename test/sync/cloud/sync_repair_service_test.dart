import 'package:ccrlogger/data/db/database.dart';
import 'package:ccrlogger/sync/cloud/powersync_schema.dart';
import 'package:ccrlogger/sync/cloud/sync_repair_service.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:powersync/powersync.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../_helpers/powersync_test_helper.dart';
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
    test('re-owns the covered tables and the queued PUTs', () async {
      await seedRowsWithWrongOwner(ps);

      final result = await repair.reassignTo(kRepairUser);

      expect(result.report, kReassignReport);
      expect(result.stamped, {for (final t in kReassignedTables) t: 2});
      expect(result.skippedTables, isEmpty);
      expect(result.patchedPuts, kSyncedTableNames.length * 2);
      expect(result.skippedNonPuts, kReassignedTables.length * 2);
      expect(result.failure, isNull);
      final owners = await ownersByTable(ps);
      for (final table in kSyncedTableNames) {
        final covered = kReassignedTables.contains(table);
        expect(
            owners[table],
            {
              'none': covered ? kRepairUser : null,
              'foreign': covered ? kRepairUser : kOtherUser,
              'own': kRepairUser,
            },
            reason: table);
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

    test('an unreadable queue entry ends the run before any row changes',
        () async {
      await ps.execute("INSERT INTO dives (id) VALUES ('none')");
      await setUploadQueue(ps, ['not json']);

      final result = await repair.reassignTo(kRepairUser);

      expect(result.failure, isNotNull);
      expect(result.report, endsWith('FAILED: ${result.failure}\n'));
      expect(result.stamped, isEmpty);
      expect((await ownersByTable(ps))['dives'], {'none': null});
      expect(await uploadQueue(ps), [(1, 'not json')]);
    });
  });

  group('pushQueue', () {
    test('sends what it may and leaves the rest queued', () async {
      await seedMixedUploadQueue(ps);
      server.refusedIds.add('refused');
      expect(await repair.queueLength(), 11);

      final result = await repair.pushQueue(keepGoing: () => true);

      expect(result.pushed, 4);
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
