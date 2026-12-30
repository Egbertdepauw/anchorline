/// The broken sync states Settings → Sync → Repair exists for, and a Supabase
/// stand-in, shared by the tests of the repair class and of the screen that
/// calls it so both run on the same data.
library;

import 'dart:convert';

import 'package:ccrlogger/sync/cloud/powersync_schema.dart';
import 'package:ccrlogger/sync/cloud/sync_status_source.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:powersync/powersync.dart';

import 'fake_auth.dart';

const kRepairUser = 'me';
const kOtherUser = 'someone-else';

/// Never contacted: every request ends in [FakeSupabaseServer].
const kFakeSupabaseUrl = 'http://supabase.invalid';

/// The signed-in session, in the form Supabase restores from storage.
String repairSessionJson() =>
    jsonEncode(testSession(testUser(kRepairUser)).toJson());

/// Answers the REST calls the repairs make and records them.
class FakeSupabaseServer {
  /// `METHOD table?query body`, in the order received.
  final requests = <String>[];

  /// Row ids the server refuses.
  final refusedIds = <String>{};

  /// Awaited before each answer when set, to hold the server.
  Future<void> Function()? beforeAnswer;

  late final http.Client client = MockClient((request) async {
    final query = request.url.query.isEmpty ? '' : '?${request.url.query}';
    requests.add('${request.method} ${request.url.pathSegments.last}$query'
        '${request.body.isEmpty ? '' : ' ${request.body}'}');
    await beforeAnswer?.call();
    final refused = refusedIds.any(
        (id) => query.contains('id=eq.$id') || request.body.contains('"id":"$id"'));
    if (refused) {
      return http.Response(
          jsonEncode({'code': '42501', 'message': 'refused by policy'}), 403,
          request: request);
    }
    return http.Response('', 204, request: request);
  });
}

class FixedSyncStatus implements SyncStatusSource {
  @override
  final SyncStatusSnapshot currentStatus;
  const FixedSyncStatus(this.currentStatus);
  @override
  Stream<SyncStatusSnapshot> get statusStream => const Stream.empty();
}

/// Puts an ownerless, a foreign and an own row in every synced table. Each
/// insert also queues a PUT.
Future<void> seedRowsWithWrongOwner(PowerSyncDatabase ps) async {
  for (final table in kSyncedTableNames) {
    for (final (id, owner) in [
      ('none', null),
      ('foreign', kOtherUser),
      ('own', kRepairUser),
    ]) {
      await ps.execute(
          'INSERT INTO $table (id, owner_id) VALUES (?, ?)', [id, owner]);
    }
  }
}

/// `owner_id` per row id for every synced table.
Future<Map<String, Map<String, String?>>> ownersByTable(
        PowerSyncDatabase ps) async =>
    {
      for (final table in kSyncedTableNames)
        table: {
          for (final r in await ps.getAll('SELECT id, owner_id FROM $table'))
            r['id'] as String: r['owner_id'] as String?,
        },
    };

/// Replaces the upload queue by [entries], numbered from 1. A string goes in
/// as is, null as a missing payload and anything else as JSON.
Future<void> setUploadQueue(PowerSyncDatabase ps, List<Object?> entries) async {
  await ps.execute('DELETE FROM ps_crud');
  for (final (i, entry) in entries.indexed) {
    await ps.execute('INSERT INTO ps_crud (id, tx_id, data) VALUES (?, 1, ?)', [
      i + 1,
      entry is String? ? entry : jsonEncode(entry),
    ]);
  }
}

Map<String, Object?> queuedOp(String op, String table, String id,
        [Map<String, Object?>? data]) =>
    {'op': op, 'type': table, 'id': id, 'data': ?data};

Future<List<(int, String?)>> uploadQueue(PowerSyncDatabase ps) async => [
      for (final r in await ps.getAll('SELECT id, data FROM ps_crud ORDER BY id'))
        (r['id'] as int, r['data'] as String?),
    ];

/// One entry of every kind the push has to tell apart. Seeds the foreign
/// `dive_plans` row its PATCH points at.
Future<void> seedMixedUploadQueue(PowerSyncDatabase ps) async {
  await ps.execute('INSERT INTO dive_plans (id, owner_id) VALUES (?, ?)',
      ['foreign', kOtherUser]);
  await setUploadQueue(ps, [
    queuedOp('PUT', 'dives', 'put', {'owner_id': kRepairUser, 'version': 1}),
    queuedOp('PATCH', 'dives', 'patch', {'version': 2}),
    queuedOp('DELETE', 'oxygen_cells', 'delete'),
    queuedOp('PUT', 'dives', 'refused', {'owner_id': kRepairUser}),
    queuedOp('PUT', 'dives', 'foreign', {'owner_id': kOtherUser}),
    queuedOp('PATCH', 'dive_plans', 'foreign', {'version': 2}),
    queuedOp('MERGE', 'dives', 'unknown'),
    null,
    {'op': 'PUT', 'id': 'no-table'},
    'not json',
    queuedOp('PATCH', 'dives', 'no-data'),
  ]);
}

/// Ids of the [seedMixedUploadQueue] entries the push must leave queued: the
/// refused one, the two of another account and the unreadable one.
const kMixedQueueLeft = [4, 5, 6, 10];

/// How many [seedMixedUploadQueue] entries reach the server and are accepted.
const kMixedQueuePushed = 3;

/// What the server gets for [seedMixedUploadQueue].
const kMixedQueueRequests = [
  'POST dives {"owner_id":"me","version":1,"id":"put"}',
  'PATCH dives?id=eq.patch {"version":2}',
  'DELETE oxygen_cells?id=eq.delete',
  'POST dives {"owner_id":"me","id":"refused"}',
];

/// A dive annotation as PowerSync queues it: JSON columns are text.
const kQueuedJsonColumns = {
  'owner_id': kRepairUser,
  'buddies_json': '["Ann"]',
  'tags_json': '["wreck"]',
  'weights_json': '[{"kg":2.5}]',
};

/// The same columns as the server must get them, for its `jsonb` columns.
const kSentJsonColumns = '"owner_id":"me","buddies_json":["Ann"],'
    '"tags_json":["wreck"],"weights_json":[{"kg":2.5}]';

/// What Re-assign reports for [seedRowsWithWrongOwner], with a quarantine
/// database and [kRepairSyncStatus].
const kReassignReport = '''
User: me

Local PowerSync rows:
  dives: 3 (mismatched owner: 2)
  dive_samples: 3 (mismatched owner: 2)

Upload queue (ps_crud): 48
  user_acknowledgements: 3
  scrubber_sessions: 3
  pressure_mappings: 3
  oxygen_cells: 3
  open_blends: 3
  gas_analyses: 3
  dives: 3
  dive_samples: 3
  dive_plans: 3
  dive_merge_links: 3
  dive_cylinders: 3
  dive_computers: 3
  dive_bailout_carry: 3
  dive_attachments: 3
  dive_annotations: 3
  cylinders: 3
  oldest op preview: {"op":"PUT","id":"none","type":"dive_annotations","data":{}}

Changes that couldn't sync (quarantined): 0

Sync status:
  connected: true
  uploading: false
  downloading: false
  lastSyncedAt: (never)
  uploadError: stuck
  downloadError: (none)

Stamped owner_id on live rows:
  dive_annotations: stamped 2
  cylinders: stamped 2
  dive_bailout_carry: stamped 2
  dive_merge_links: stamped 2
  gas_analyses: stamped 2
  user_acknowledgements: stamped 2
  open_blends: stamped 2
  oxygen_cells: stamped 2
  scrubber_sessions: stamped 2
  pressure_mappings: stamped 2
  dive_cylinders: stamped 2
  dive_computers: stamped 2
  dives: stamped 2
  dive_attachments: stamped 2
  dive_plans: stamped 2
  dive_samples: stamped 2

Patched 32 queued PUT op(s) (32 non-PUT skipped).

Replay oldest ps_crud op (#1):
  op=PUT table=dive_annotations id=none
  cols: [owner_id]
  → OK
''';

const kRepairSyncStatus =
    FixedSyncStatus(SyncStatusSnapshot(connected: true, uploadError: 'stuck'));
