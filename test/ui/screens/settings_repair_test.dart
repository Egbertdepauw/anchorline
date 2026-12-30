/// Settings → Sync → Repair, run through the screen against a real local
/// PowerSync database and a Supabase stand-in.
library;

import 'dart:async';

import 'package:ccrlogger/data/db/database.dart';
import 'package:ccrlogger/sync/cloud/auth_service.dart';
import 'package:ccrlogger/sync/cloud/powersync_schema.dart';
import 'package:ccrlogger/ui/notifiers/settings_notifier.dart';
import 'package:ccrlogger/ui/screens/settings_screen.dart';
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:powersync/powersync.dart' hide Column;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../_helpers/fake_auth.dart';
import '../../_helpers/powersync_test_helper.dart';
import '../../_helpers/pump_until.dart';
import '../../_helpers/sync_repair_fixture.dart';

class _Rig {
  final PowerSyncDatabase ps;
  final FakeSupabaseServer server;
  _Rig(this.ps, this.server);
}

/// Opens the databases, signs in to the stand-in, seeds with [seed] and shows
/// the Sync tab.
Future<_Rig> _open(
  WidgetTester tester,
  Future<void> Function(PowerSyncDatabase ps) seed, {
  bool signedIn = true,
}) async {
  SharedPreferences.setMockInitialValues({});
  final server = FakeSupabaseServer();
  final settings = SettingsNotifier();
  final db = AppDatabase(NativeDatabase.memory());
  final authClient = FakeAuthClient();
  if (signedIn) {
    authClient.user = testUser(kRepairUser);
    authClient.session = testSession(authClient.user!);
  }
  final auth = AuthService(client: authClient);
  late PowerSyncDatabase ps;
  await tester.runAsync(() async {
    await settings.load();
    await Supabase.initialize(
      url: kFakeSupabaseUrl,
      publishableKey: 'key',
      httpClient: server.client,
      debug: false,
      authOptions: const FlutterAuthClientOptions(
        localStorage: EmptyLocalStorage(),
        autoRefreshToken: false,
        detectSessionInUri: false,
      ),
    );
    await Supabase.instance.client.auth.recoverSession(repairSessionJson());
    ps = await openPowerSyncForTest();
    await seed(ps);
  });
  addTearDown(() async {
    await Supabase.instance.dispose();
    auth.dispose();
    authClient.dispose();
    await db.close();
  });
  await tester.pumpWidget(MaterialApp(
    home: SettingsScreen(
      notifier: settings,
      authService: auth,
      onHome: () {},
      db: db,
      powerSyncDb: ps,
      syncStatusSource: kRepairSyncStatus,
    ),
  ));
  await tester.tap(find.byKey(const ValueKey('settings-tab-sync')));
  await tester.pumpAndSettle();
  return _Rig(ps, server);
}

Future<String> _reportOf(WidgetTester tester, String title) async {
  await pumpUntilFound(tester, find.text(title));
  expect(find.text(title), findsOneWidget);
  return tester
      .widget<SelectableText>(find.descendant(
          of: find.byType(AlertDialog), matching: find.byType(SelectableText)))
      .data!;
}

Future<String> _reassign(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('settings-repair-reassign')));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Stamp'));
  return _reportOf(tester, 'Force-stamp diagnostic');
}

Future<void> _confirmPush(WidgetTester tester, int queued) async {
  await tester.tap(find.byKey(const ValueKey('settings-repair-push')));
  await pumpUntilFound(tester, find.text('Drain upload queue manually?'));
  expect(
      find.textContaining('Pushes $queued queued CRUD operation(s) straight '
          'to Supabase'),
      findsOneWidget);
  await tester.tap(find.text('Drain $queued'));
}

void main() {
  group('Re-assign dives to this account', () {
    testWidgets('re-owns the covered tables and the queued PUTs',
        (tester) async {
      final rig = await _open(tester, seedRowsWithWrongOwner);
      final report = await _reassign(tester);
      expect(report, kReassignReport);

      final owners = (await tester.runAsync(() => ownersByTable(rig.ps)))!;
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
      final queue = (await tester.runAsync(() => uploadQueue(rig.ps)))!;
      final puts = queue.where((e) => e.$2!.contains('"PUT"'));
      expect(puts, hasLength(kSyncedTableNames.length * 3));
      for (final (_, data) in puts) {
        expect(data, contains('"owner_id":"$kRepairUser"'));
      }
      expect(rig.server.requests, [
        'POST dive_annotations {"owner_id":"me","id":"none"}',
      ]);
    });

    testWidgets('shows why the server refused the oldest op', (tester) async {
      final rig = await _open(
          tester,
          (ps) => setUploadQueue(ps, [
                queuedOp('PUT', 'dives', 'refused', {'version': 1}),
              ]));
      rig.server.refusedIds.add('refused');
      final report = await _reassign(tester);
      expect(report, contains('  → ERROR: PostgrestException('));
      expect(await tester.runAsync(() => uploadQueue(rig.ps)), hasLength(1));
    });

    testWidgets("does not replay another account's op", (tester) async {
      final rig = await _open(tester, (ps) async {
        await ps.execute('INSERT INTO dive_plans (id, owner_id) VALUES (?, ?)',
            ['foreign', kOtherUser]);
        await setUploadQueue(ps, [
          queuedOp('PATCH', 'dive_plans', 'foreign', {'version': 2}),
        ]);
      });
      final report = await _reassign(tester);
      expect(
          report,
          endsWith('  → belongs to another account; not sent, '
              'left in the queue\n'));
      expect(rig.server.requests, isEmpty);
      expect(await tester.runAsync(() => uploadQueue(rig.ps)), hasLength(1));
    });

    testWidgets('reports how far it got when a query fails', (tester) async {
      final rig = await _open(tester, (ps) async {
        await ps.execute("INSERT INTO dives (id) VALUES ('none')");
        await setUploadQueue(ps, ['not json']);
      });
      final report = await _reassign(tester);
      expect(
          report,
          startsWith('User: me\n'
              '\n'
              'Local PowerSync rows:\n'
              '  dives: 1 (mismatched owner: 1)\n'
              '  dive_samples: 0 (mismatched owner: 0)\n'
              '\n'
              'Upload queue (ps_crud): 1\n'
              '\n'
              'FAILED: '));
      final owners = (await tester.runAsync(() => ownersByTable(rig.ps)))!;
      expect(owners['dives'], {'none': null});
    });

    testWidgets('needs a signed-in account', (tester) async {
      await _open(tester, (_) async {}, signedIn: false);
      await tester.tap(find.byKey(const ValueKey('settings-repair-reassign')));
      await tester.pump();
      expect(find.text('Sign in first — there is no current user to stamp.'),
          findsOneWidget);
    });
  });

  group('Push stuck uploads', () {
    testWidgets('sends what it may and leaves the rest queued', (tester) async {
      final rig = await _open(tester, seedMixedUploadQueue);
      rig.server.refusedIds.add('refused');
      await _confirmPush(tester, 11);
      await tester.pump();
      expect(find.text('Draining 11 op(s) — this may take a while.'),
          findsOneWidget);
      final report = await _reportOf(tester, 'Drain queue result');
      expect(
          report,
          'Drain complete.\n'
          '\n'
          'Pushed:      4\n'
          'Failed:      2\n'
          'ps_crud now: 4\n'
          '\n'
          '2 changes belong to another account and were left in the queue.\n'
          '\n'
          'Failure reasons:\n'
          '  1× PostgrestException(message: refused by policy, code: 42501, '
          'details: null, hint: null)\n'
          '  1× FormatException: Unexpected character (at character 1)\n');
      expect(rig.server.requests, kMixedQueueRequests);
      final left = (await tester.runAsync(() => uploadQueue(rig.ps)))!;
      expect([for (final (id, _) in left) id], kMixedQueueLeft);
    });

    testWidgets('stops after the running batch when the screen is gone',
        (tester) async {
      final rig = await _open(
          tester,
          (ps) => setUploadQueue(ps, [
                for (var i = 1; i <= 60; i++)
                  queuedOp('DELETE', 'dive_plans', 'plan-$i'),
              ]));
      final hold = Completer<void>();
      rig.server.beforeAnswer = () => hold.future;
      await _confirmPush(tester, 60);
      for (var i = 0; i < 500 && rig.server.requests.isEmpty; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump();
      }
      await tester.pumpWidget(const SizedBox());
      hold.complete();
      var left = 60;
      // Runs on for a while after the batch, to see that no other one starts.
      for (var i = 0, settled = 0; i < 500 && settled < 10; i++) {
        await tester.pump();
        left = (await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          return (await uploadQueue(rig.ps)).length;
        }))!;
        if (left <= 10) settled++;
      }
      expect(left, 10);
      expect(rig.server.requests, hasLength(50));
    });

    testWidgets('needs a signed-in account', (tester) async {
      await _open(tester, (_) async {}, signedIn: false);
      await tester.tap(find.byKey(const ValueKey('settings-repair-push')));
      await tester.pump();
      expect(
          find.text('Sign in first — no Supabase session to push with.'),
          findsOneWidget);
    });
  });
}
