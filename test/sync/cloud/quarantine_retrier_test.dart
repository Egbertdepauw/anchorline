import 'dart:convert';

import 'package:ccrlogger/data/db/database.dart';
import 'package:ccrlogger/sync/cloud/ccrlogger_backend_connector.dart';
import 'package:ccrlogger/sync/cloud/drift_crud_quarantine.dart';
import 'package:ccrlogger/sync/cloud/quarantine_retrier.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:powersync/powersync.dart' show PowerSyncDatabase;
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;

import '../../_helpers/powersync_test_helper.dart';

const _me = 'uid-a';
const _other = 'uid-b';

/// When the entries in these tests were quarantined.
const _quarantinedAt = 1000000;

class _Call {
  final String kind;
  final String table;
  final String? id;
  final Map<String, dynamic>? data;
  _Call(this.kind, this.table, this.id, this.data);
}

/// Records every call; a table in [codes] is refused with that code, and
/// one in [throwing] fails like a dropped connection.
class _Uploader implements SupabaseRestUploader {
  final calls = <_Call>[];
  final Map<String, String> codes = {};
  final Set<String> throwing = {};

  void _maybeFail(String table) {
    if (throwing.contains(table)) throw StateError('connection reset');
    final code = codes[table];
    if (code != null) {
      throw PostgrestException(message: 'rejected $table', code: code);
    }
  }

  @override
  Future<void> upsert(String table, Map<String, dynamic> data) async {
    _maybeFail(table);
    calls.add(_Call('upsert', table, data['id'] as String?, data));
  }

  @override
  Future<void> update(String table, String id, Map<String, dynamic> data) async {
    _maybeFail(table);
    calls.add(_Call('update', table, id, data));
  }

  @override
  Future<void> delete(String table, String id) async {
    _maybeFail(table);
    calls.add(_Call('delete', table, id, null));
  }
}

class _Cloud implements CloudRowReader {
  /// '$table/$ownerId/$id' → row.
  final rows = <String, Map<String, dynamic>>{};
  Object? throws;
  final reads = <String>[];

  @override
  Future<Map<String, dynamic>?> fetchRow(
      String table, String ownerId, String id, String columns) async {
    reads.add('$table/$ownerId/$id');
    if (throws != null) throw throws!;
    return rows['$table/$ownerId/$id'];
  }
}

void main() {
  late AppDatabase db;
  late PowerSyncDatabase ps;
  late DriftCrudQuarantine quarantine;
  late FakeSessionSource sessions;
  late _Uploader uploader;
  late _Cloud cloud;
  late QuarantineRetrier retrier;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    ps = await openPowerSyncForTest();
    quarantine = DriftCrudQuarantine(db);
    sessions = FakeSessionSource()..setUserId(_me);
    uploader = _Uploader();
    cloud = _Cloud();
    retrier = QuarantineRetrier(
      quarantine: quarantine,
      connector: CcrloggerBackendConnector.forTesting(
        sessions: sessions,
        uploader: uploader,
      ),
      powerSync: ps,
      cloud: cloud,
      currentUserId: () => sessions.currentSession?.user.id,
    );
  });

  Future<void> quarantineOp(
    int clientId,
    String op,
    String table,
    String id,
    Map<String, dynamic>? data, {
    String error = 'PostgrestException(message: x, code: 23514)',
  }) =>
      db.into(db.syncQuarantine).insert(SyncQuarantineCompanion.insert(
            opClientId: clientId,
            opType: op,
            targetTable: table,
            rowId: id,
            opData: Value(data == null ? null : jsonEncode(data)),
            error: error,
            quarantinedAt: _quarantinedAt,
          ));

  /// Writes a local cylinder row, then empties the upload queue so only the
  /// rows a test adds on purpose count as pending.
  Future<void> localCylinder(String id,
      {String? owner = _me,
      String label = 'local',
      String notes = 'local notes',
      required int updatedAt}) async {
    await ps.execute(
      'INSERT INTO cylinders (id, owner_id, label, notes, updated_at) '
      'VALUES (?, ?, ?, ?, ?)',
      [id, owner, label, notes, updatedAt],
    );
    await ps.execute('DELETE FROM ps_crud');
  }

  test('an op whose local row a download replaced resends the stored opData',
      () async {
    await quarantineOp(1, 'put', 'cylinders', 'c1',
        {'owner_id': _me, 'label': 'mine', 'notes': 'my notes'});
    // The download's row is older than the quarantine.
    await localCylinder('c1',
        label: 'cloud', notes: 'cloud notes', updatedAt: _quarantinedAt - 10);

    final result = await retrier.retry();

    expect(result.sent, 1);
    final call = uploader.calls.single;
    expect(call.kind, 'upsert');
    expect(call.data, {
      'owner_id': _me,
      'label': 'mine',
      'notes': 'my notes',
      'id': 'c1',
    });
    expect(await quarantine.list(), isEmpty);
  });

  test("a PATCH doesn't send columns outside its opData", () async {
    await quarantineOp(1, 'patch', 'cylinders', 'c1', {'label': 'mine'});
    await localCylinder('c1', updatedAt: _quarantinedAt - 10);

    await retrier.retry();

    final call = uploader.calls.single;
    expect(call.kind, 'update');
    expect(call.data, {'label': 'mine'});
  });

  test('a local edit after quarantine sends current values for the op keys '
      'only', () async {
    await quarantineOp(1, 'patch', 'cylinders', 'c1', {'label': 'old'});
    await localCylinder('c1',
        label: 'edited', notes: 'other', updatedAt: _quarantinedAt + 10);

    await retrier.retry();

    expect(uploader.calls.single.data, {'label': 'edited'});
  });

  test('a PUT after a local edit sends the current local row', () async {
    await quarantineOp(1, 'put', 'cylinders', 'c1',
        {'owner_id': _me, 'label': 'old'});
    await localCylinder('c1', label: 'edited', updatedAt: _quarantinedAt + 10);

    await retrier.retry();

    final data = uploader.calls.single.data!;
    expect(data['label'], 'edited');
    expect(data['notes'], 'local notes');
    expect(data['id'], 'c1');
  });

  test('a row with pending ps_crud ops is skipped', () async {
    await quarantineOp(1, 'patch', 'cylinders', 'c1', {'label': 'mine'});
    await localCylinder('c1', updatedAt: _quarantinedAt - 10);
    await ps.execute(
        "UPDATE cylinders SET label = 'queued' WHERE id = ?", ['c1']);

    final result = await retrier.retry();

    expect(uploader.calls, isEmpty);
    expect(cloud.reads, isEmpty);
    expect(result.waitingInQueue, 1);
    expect(await quarantine.list(), hasLength(1));
  });

  test('a cloud row changed after quarantine is kept for manual repair',
      () async {
    await quarantineOp(1, 'patch', 'cylinders', 'c1', {'label': 'mine'});
    await localCylinder('c1', updatedAt: _quarantinedAt - 10);
    cloud.rows['cylinders/$_me/c1'] = {'updated_at': _quarantinedAt + 1};

    final result = await retrier.retry();

    expect(uploader.calls, isEmpty);
    expect(result.manualRepair.single.table, 'cylinders');
    expect(result.manualRepair.single.rowId, 'c1');
    expect(await quarantine.list(), hasLength(1));
  });

  test('a cloud row unchanged since quarantine is resent', () async {
    await quarantineOp(1, 'patch', 'cylinders', 'c1', {'label': 'mine'});
    cloud.rows['cylinders/$_me/c1'] = {'updated_at': _quarantinedAt - 1};

    final result = await retrier.retry();

    expect(result.sent, 1);
    expect(cloud.reads, ['cylinders/$_me/c1']);
  });

  test('a table without updated_at is kept for manual repair', () async {
    await quarantineOp(1, 'patch', 'dives', 'd1', {'gf_low': 30});

    final result = await retrier.retry();

    expect(uploader.calls, isEmpty);
    expect(result.manualRepair.single.table, 'dives');
    expect(await quarantine.list(), hasLength(1));
  });

  test("a missing row on a soft-delete table doesn't send a DELETE", () async {
    await quarantineOp(1, 'patch', 'cylinders', 'c1', {'deleted_at': 5});
    // No local row: a download removed it.

    await retrier.retry();

    final call = uploader.calls.single;
    expect(call.kind, 'update');
    expect(call.data, {'deleted_at': 5});
  });

  test('a quarantined DELETE is resent as a DELETE', () async {
    await quarantineOp(1, 'delete', 'dive_plans', 'p1', null);

    final result = await retrier.retry();

    expect(result.sent, 1);
    expect(uploader.calls.single.kind, 'delete');
  });

  test("another account's entries are skipped and not counted", () async {
    await quarantineOp(1, 'put', 'cylinders', 'c1', {'owner_id': _other});
    await quarantineOp(2, 'patch', 'cylinders', 'c2', {'label': 'x'});
    await localCylinder('c2', owner: _other, updatedAt: _quarantinedAt - 10);
    await quarantineOp(3, 'put', 'cylinders', 'c3', {'owner_id': _me});

    expect(await retrier.countOwn(), 1);

    final result = await retrier.retry();

    expect(uploader.calls.map((c) => c.id), ['c3']);
    expect(result.sent, 1);
    expect((await quarantine.list()).map((e) => e.opClientId), [1, 2]);
  });

  test('nothing counts while signed out', () async {
    await quarantineOp(1, 'put', 'cylinders', 'c1', {'owner_id': _me});
    sessions.clear();

    expect(await retrier.countOwn(), 0);
  });

  test('a second refusal updates error', () async {
    await quarantineOp(1, 'patch', 'cylinders', 'c1', {'label': 'x'},
        error: 'first refusal');
    uploader.codes['cylinders'] = '23514';

    final result = await retrier.retry();

    expect(result.sent, 0);
    expect(result.refused.single.table, 'cylinders');
    expect(result.refused.single.reason, contains('rejected cylinders'));
    final entry = (await quarantine.list()).single;
    expect(entry.error, contains('rejected cylinders'));
    expect(entry.error, isNot(contains('first refusal')));
  });

  test('a network failure keeps all unresolved entries', () async {
    await quarantineOp(1, 'put', 'dive_plans', 'p1', {'owner_id': _me});
    await quarantineOp(2, 'patch', 'cylinders', 'c1', {'label': 'x'});
    await quarantineOp(3, 'put', 'oxygen_cells', 'o1', {'owner_id': _me});
    uploader.throwing.add('cylinders');

    final result = await retrier.retry();

    expect(result.sent, 1);
    expect(result.stoppedBy, isA<StateError>());
    expect(uploader.calls.map((c) => c.table), ['dive_plans'],
        reason: 'the run stops at the failure');
    expect((await quarantine.list()).map((e) => e.opClientId), [2, 3]);
    final unchanged = (await quarantine.list()).first;
    expect(unchanged.error, contains('23514'));
  });

  test('a failing cloud read stops the run and keeps the entry', () async {
    await quarantineOp(1, 'patch', 'cylinders', 'c1', {'label': 'x'});
    cloud.throws = StateError('offline');

    final result = await retrier.retry();

    expect(uploader.calls, isEmpty);
    expect(result.stoppedBy, isA<StateError>());
    expect(await quarantine.list(), hasLength(1));
  });

  test('a null owner_id is stamped on the payload and the local row',
      () async {
    await quarantineOp(1, 'put', 'cylinders', 'c1',
        {'owner_id': null, 'label': 'mine'});
    await localCylinder('c1', owner: null, updatedAt: _quarantinedAt - 10);

    await retrier.retry();

    expect(uploader.calls.single.data!['owner_id'], _me);
    final row =
        await ps.get('SELECT owner_id FROM cylinders WHERE id = ?', ['c1']);
    expect(row['owner_id'], _me);
  });

  test('formats the result line', () {
    final text = formatQuarantineRetryResult(QuarantineRetryResult(
      sent: 2,
      refused: const [
        QuarantineRetryRefusal(table: 'dive_samples', reason: 'too large'),
      ],
      manualRepair: const [
        QuarantineManualRepair(
            table: 'cylinders', rowId: 'c1', reason: 'changed in the cloud'),
      ],
    ));
    expect(text, contains('2 sent, 1 still refused: too large (dive_samples)'));
    expect(text, contains('cylinders c1: changed in the cloud'));
  });
}
