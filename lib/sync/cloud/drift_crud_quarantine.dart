/// Drift-backed [CrudQuarantine]: persists permanently-rejected CRUD ops to
/// the local `sync_quarantine` table so a single "poison" op can't wedge the
/// upload queue (issue #2), the diagnostic can surface "N changes couldn't
/// sync", and [QuarantineRetrier] can resend them once the cause is fixed.
library;

import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:powersync/powersync.dart' show CrudEntry;

import '../../data/db/database.dart';
import 'ccrlogger_backend_connector.dart' show CrudQuarantine;

class DriftCrudQuarantine implements CrudQuarantine {
  final AppDatabase _db;
  DriftCrudQuarantine(this._db);

  @override
  Future<void> record(CrudEntry op, Object cause, {String? ownerId}) async {
    // A batch that fails transiently after this op is replayed whole, so the
    // same op arrives again; the first record wins (#343).
    await _db.into(_db.syncQuarantine).insert(
          mode: InsertMode.insertOrIgnore,
          SyncQuarantineCompanion.insert(
            opClientId: op.clientId,
            opType: op.op.name,
            targetTable: op.table,
            rowId: op.id,
            opData: Value(op.opData == null ? null : jsonEncode(op.opData)),
            error: cause.toString(),
            quarantinedAt: DateTime.now().millisecondsSinceEpoch,
            ownerId: Value(ownerId),
          ),
        );
  }

  /// Every entry, in the order the ops were queued.
  Future<List<SyncQuarantineData>> list() => (_db.select(_db.syncQuarantine)
        ..orderBy([(t) => OrderingTerm.asc(t.opClientId)]))
      .get();

  /// Removes the entry with row id [id], once its op has gone through.
  Future<void> delete(int id) =>
      (_db.delete(_db.syncQuarantine)..where((t) => t.id.equals(id))).go();

  /// Replaces the stored [error] of the entry [id] after a retry was refused
  /// again; [record] keeps the first error, so it can't.
  Future<void> updateError(int id, String error) =>
      (_db.update(_db.syncQuarantine)..where((t) => t.id.equals(id)))
          .write(SyncQuarantineCompanion(error: Value(error)));

  /// How many ops are currently quarantined, of any account — the figure for
  /// the diagnostic. The Sync tab counts only the signed-in account's.
  Future<int> count() async {
    final countExp = _db.syncQuarantine.id.count();
    final query = _db.selectOnly(_db.syncQuarantine)..addColumns([countExp]);
    final row = await query.getSingle();
    return row.read(countExp) ?? 0;
  }
}
