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

/// When the quarantined edits were made, as their `updated_at` says.
const _editedAt = 900000;

/// The upload queue's plain writes. A retry must never use them: they
/// overwrite unconditionally and repair FK parents.
class _PlainUploader implements SupabaseRestUploader {
  final calls = <String>[];

  @override
  Future<void> upsert(String table, Map<String, dynamic> data) async =>
      calls.add('upsert $table');

  @override
  Future<void> update(String table, String id, Map<String, dynamic> data) async =>
      calls.add('update $table');

  @override
  Future<void> delete(String table, String id) async =>
      calls.add('delete $table');
}

/// The cloud: rows of every account, read and written conditionally the way
/// PostgREST would with `.lte('updated_at', baseline)`.
class _Cloud implements CloudRowReader, SupabaseConditionalWriter {
  /// '$table/$ownerId/$id' → row.
  final rows = <String, Map<String, dynamic>>{};
  final writes = <String>[];
  final reads = <String>[];
  Object? readThrows;

  /// Writes to these tables fail like a dropped connection.
  final Set<String> throwing = {};

  /// Writes to these tables are refused with the code.
  final Map<String, String> codes = {};

  /// Inserts into these tables are refused with the code.
  final Map<String, String> insertCodes = {};

  void _maybeFail(String table) {
    if (throwing.contains(table)) throw StateError('connection reset');
    final code = codes[table];
    if (code != null) {
      throw PostgrestException(message: 'rejected $table', code: code);
    }
  }

  @override
  Future<Map<String, dynamic>?> fetchRow(
      String table, String ownerId, String id, String columns) async {
    reads.add('$table/$ownerId/$id');
    if (readThrows != null) throw readThrows!;
    return rows['$table/$ownerId/$id'];
  }

  @override
  Future<int> updateIfUnchanged(String table, String ownerId, String id,
      Map<String, dynamic> data, int baseline) async {
    _maybeFail(table);
    final row = rows['$table/$ownerId/$id'];
    if (row == null || (row['updated_at'] as int) > baseline) return 0;
    writes.add('update $table $id $data');
    row.addAll(data);
    return 1;
  }

  @override
  Future<void> insert(String table, Map<String, dynamic> data) async {
    _maybeFail(table);
    final code = insertCodes[table];
    if (code != null) {
      throw PostgrestException(message: 'duplicate key', code: code);
    }
    writes.add('insert $table $data');
  }

  @override
  Future<int> deleteIfUnchanged(
      String table, String ownerId, String id, int baseline) async {
    _maybeFail(table);
    final row = rows['$table/$ownerId/$id'];
    if (row == null || (row['updated_at'] as int) > baseline) return 0;
    writes.add('delete $table $id');
    return 1;
  }
}

void main() {
  late AppDatabase db;
  late PowerSyncDatabase ps;
  late DriftCrudQuarantine quarantine;
  late FakeSessionSource sessions;
  late _PlainUploader plain;
  late _Cloud cloud;
  late QuarantineRetrier retrier;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    ps = await openPowerSyncForTest();
    quarantine = DriftCrudQuarantine(db);
    sessions = FakeSessionSource()..setUserId(_me);
    plain = _PlainUploader();
    cloud = _Cloud();
    retrier = QuarantineRetrier(
      quarantine: quarantine,
      connector: CcrloggerBackendConnector.forTesting(
        sessions: sessions,
        uploader: plain,
        conditional: cloud,
      ),
      powerSync: ps,
      cloud: cloud,
      currentUserId: () => sessions.currentSession?.user.id,
    );
  });

  tearDown(() => expect(plain.calls, isEmpty,
      reason: 'a retry only writes conditionally'));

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

  void cloudCylinder(String id, {String owner = _me, required int updatedAt}) =>
      cloud.rows['cylinders/$owner/$id'] = {
        'id': id,
        'owner_id': owner,
        'updated_at': updatedAt,
      };

  test('an op whose local row a download replaced resends the stored opData',
      () async {
    await quarantineOp(1, 'put', 'cylinders', 'c1', {
      'owner_id': _me,
      'label': 'mine',
      'updated_at': _editedAt,
    });
    // The download's row is older than the quarantine.
    await localCylinder('c1',
        label: 'cloud', notes: 'cloud notes', updatedAt: _editedAt - 10);

    final result = await retrier.retry();

    expect(result.sent, 1);
    expect(cloud.writes.single,
        'insert cylinders {owner_id: $_me, label: mine, updated_at: $_editedAt, '
        'id: c1}');
    expect(await quarantine.list(), isEmpty);
  });

  test("a PATCH doesn't send columns outside its opData", () async {
    await quarantineOp(
        1, 'patch', 'cylinders', 'c1', {'label': 'mine', 'updated_at': _editedAt});
    await localCylinder('c1', updatedAt: _editedAt);
    cloudCylinder('c1', updatedAt: _editedAt - 1);

    await retrier.retry();

    expect(cloud.writes.single,
        'update cylinders c1 {label: mine, updated_at: $_editedAt}');
  });

  test('a local edit after quarantine sends current values for the op keys '
      'only', () async {
    await quarantineOp(
        1, 'patch', 'cylinders', 'c1', {'label': 'old', 'updated_at': _editedAt});
    await localCylinder('c1',
        label: 'edited', notes: 'other', updatedAt: _quarantinedAt + 10);
    cloudCylinder('c1', updatedAt: _editedAt - 1);

    await retrier.retry();

    expect(cloud.writes.single,
        'update cylinders c1 {label: edited, updated_at: ${_quarantinedAt + 10}}');
  });

  test('a PUT of an existing cloud row after a local edit sends the current '
      'local row, conditionally', () async {
    await quarantineOp(1, 'put', 'cylinders', 'c1',
        {'owner_id': _me, 'label': 'old', 'updated_at': _editedAt});
    await localCylinder('c1', label: 'edited', updatedAt: _quarantinedAt + 10);
    cloudCylinder('c1', updatedAt: _editedAt - 1);

    final result = await retrier.retry();

    expect(result.sent, 1);
    expect(cloud.writes.single, startsWith('update cylinders c1 {'));
    expect(cloud.writes.single, contains('label: edited'));
    expect(cloud.writes.single, contains('notes: local notes'));
  });

  test('a row with pending ps_crud ops is skipped', () async {
    await quarantineOp(
        1, 'patch', 'cylinders', 'c1', {'label': 'mine', 'updated_at': _editedAt});
    await localCylinder('c1', updatedAt: _editedAt);
    await ps.execute(
        "UPDATE cylinders SET label = 'queued' WHERE id = ?", ['c1']);

    final result = await retrier.retry();

    expect(cloud.writes, isEmpty);
    expect(cloud.reads, isEmpty);
    expect(result.waitingInQueue, 1);
    expect(await quarantine.list(), hasLength(1));
  });

  test('a cloud row changed after the edit is kept for manual repair, even '
      'when it changed before the quarantine', () async {
    await quarantineOp(
        1, 'patch', 'cylinders', 'c1', {'label': 'mine', 'updated_at': _editedAt});
    cloudCylinder('c1', updatedAt: _editedAt + 1);

    final result = await retrier.retry();

    expect(cloud.writes, isEmpty);
    expect(result.manualRepair.single.table, 'cylinders');
    expect(result.manualRepair.single.rowId, 'c1');
    expect(await quarantine.list(), hasLength(1));
  });

  test('a PATCH of a row missing in the cloud is kept for manual repair',
      () async {
    await quarantineOp(
        1, 'patch', 'cylinders', 'c1', {'label': 'mine', 'updated_at': _editedAt});

    final result = await retrier.retry();

    expect(cloud.writes, isEmpty);
    expect(result.manualRepair, hasLength(1));
  });

  test('a PUT whose row the cloud got since is kept for manual repair',
      () async {
    await quarantineOp(1, 'put', 'cylinders', 'c1',
        {'owner_id': _me, 'updated_at': _editedAt});
    // Not there when read, there when inserted.
    cloud.insertCodes['cylinders'] = '23505';

    final result = await retrier.retry();

    expect(result.sent, 0);
    expect(result.refused, isEmpty);
    expect(result.manualRepair.single.rowId, 'c1');
    expect((await quarantine.list()).single.error, contains('23514'));
  });

  test('an op without updated_at is kept for manual repair', () async {
    await quarantineOp(1, 'patch', 'cylinders', 'c1', {'label': 'mine'});
    cloudCylinder('c1', updatedAt: 0);

    final result = await retrier.retry();

    expect(cloud.writes, isEmpty);
    expect(result.manualRepair, hasLength(1));
  });

  test('a table without updated_at is kept for manual repair', () async {
    await quarantineOp(1, 'patch', 'dives', 'd1', {'gf_low': 30});

    final result = await retrier.retry();

    expect(cloud.writes, isEmpty);
    expect(result.manualRepair.single.table, 'dives');
    expect(await quarantine.list(), hasLength(1));
  });

  test("a missing row on a soft-delete table doesn't send a DELETE", () async {
    await quarantineOp(
        1, 'patch', 'cylinders', 'c1', {'deleted_at': 5, 'updated_at': _editedAt});
    // No local row: a download removed it.
    cloudCylinder('c1', updatedAt: _editedAt - 1);

    await retrier.retry();

    expect(cloud.writes.single,
        'update cylinders c1 {deleted_at: 5, updated_at: $_editedAt}');
  });

  test('a quarantined DELETE carries no edit time and is kept for manual '
      'repair', () async {
    await quarantineOp(1, 'delete', 'dive_plans', 'p1', null);

    final result = await retrier.retry();

    expect(cloud.writes, isEmpty);
    expect(result.manualRepair.single.table, 'dive_plans');
  });

  test('an FK violation is kept for manual repair and repairs no parent',
      () async {
    await quarantineOp(1, 'patch', 'dive_samples', 'd1',
        {'sample_count': 3, 'updated_at': _editedAt});
    cloud.rows['dive_samples/$_me/d1'] = {'updated_at': 0};
    cloud.codes['dive_samples'] = '23503';

    final result = await retrier.retry();

    expect(result.manualRepair.single.table, 'dive_samples');
    expect(result.refused, isEmpty);
    expect(result.stoppedBy, isNull);
  });

  test("another account's entries are skipped and not counted", () async {
    await quarantineOp(1, 'put', 'cylinders', 'c1',
        {'owner_id': _other, 'updated_at': _editedAt});
    await quarantineOp(
        2, 'patch', 'cylinders', 'c2', {'label': 'x', 'updated_at': _editedAt});
    await localCylinder('c2', owner: _other, updatedAt: _editedAt);
    await quarantineOp(3, 'put', 'cylinders', 'c3',
        {'owner_id': _me, 'updated_at': _editedAt});

    expect(await retrier.countOwn(), 1);

    final result = await retrier.retry();

    expect(cloud.writes.single, startsWith('insert cylinders'));
    expect(result.sent, 1);
    expect((await quarantine.list()).map((e) => e.opClientId), [1, 2]);
  });

  test('an entry quarantined as another account stays skipped after its '
      'local row names this one', () async {
    await quarantineOp(
        1, 'patch', 'cylinders', 'c1', {'label': 'x', 'updated_at': _editedAt},
        error: OtherAccountOpException(_other).toString());
    // The row was claimed or re-downloaded under this account since.
    await localCylinder('c1', owner: _me, updatedAt: _editedAt);
    cloudCylinder('c1', updatedAt: _editedAt - 1);

    expect(await retrier.countOwn(), 0);

    final result = await retrier.retry();

    expect(cloud.writes, isEmpty);
    expect(result.manualRepair, isEmpty);
    expect(await quarantine.list(), hasLength(1));
  });

  test('an entry quarantined as this account is retried', () async {
    await quarantineOp(
        1, 'patch', 'cylinders', 'c1', {'label': 'x', 'updated_at': _editedAt},
        error: OtherAccountOpException(_me).toString());
    cloudCylinder('c1', updatedAt: _editedAt - 1);

    expect(await retrier.countOwn(), 1);
    expect((await retrier.retry()).sent, 1);
  });

  test('nothing counts while signed out', () async {
    await quarantineOp(1, 'put', 'cylinders', 'c1', {'owner_id': _me});
    sessions.clear();

    expect(await retrier.countOwn(), 0);
  });

  test('a second refusal updates error', () async {
    await quarantineOp(
        1, 'patch', 'cylinders', 'c1', {'label': 'x', 'updated_at': _editedAt},
        error: 'first refusal');
    cloud.codes['cylinders'] = '23514';

    final result = await retrier.retry();

    expect(result.sent, 0);
    expect(result.refused.single.table, 'cylinders');
    expect(result.refused.single.reason, contains('rejected cylinders'));
    final entry = (await quarantine.list()).single;
    expect(entry.error, contains('rejected cylinders'));
    expect(entry.error, isNot(contains('first refusal')));
  });

  test('a network failure keeps all unresolved entries', () async {
    await quarantineOp(1, 'put', 'dive_plans', 'p1',
        {'owner_id': _me, 'updated_at': _editedAt});
    await quarantineOp(
        2, 'patch', 'cylinders', 'c1', {'label': 'x', 'updated_at': _editedAt});
    await quarantineOp(3, 'put', 'oxygen_cells', 'o1',
        {'owner_id': _me, 'updated_at': _editedAt});
    cloud.throwing.add('cylinders');

    final result = await retrier.retry();

    expect(result.sent, 1);
    expect(result.stoppedBy, isA<StateError>());
    expect(cloud.writes, hasLength(1),
        reason: 'the run stops at the failure');
    expect(cloud.writes.single, startsWith('insert dive_plans'));
    final left = await quarantine.list();
    expect(left.map((e) => e.opClientId), [2, 3]);
    expect(left.first.error, contains('23514'));
  });

  test('a failing cloud read stops the run and keeps the entry', () async {
    await quarantineOp(1, 'put', 'cylinders', 'c1',
        {'owner_id': _me, 'updated_at': _editedAt});
    cloud.readThrows = StateError('offline');

    final result = await retrier.retry();

    expect(cloud.writes, isEmpty);
    expect(result.stoppedBy, isA<StateError>());
    expect(await quarantine.list(), hasLength(1));
  });

  test('a null owner_id is stamped on the payload and the local row',
      () async {
    await quarantineOp(1, 'put', 'cylinders', 'c1',
        {'owner_id': null, 'label': 'mine', 'updated_at': _editedAt});
    await localCylinder('c1', owner: null, updatedAt: _editedAt);

    await retrier.retry();

    expect(cloud.writes.single, contains('owner_id: $_me'));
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
