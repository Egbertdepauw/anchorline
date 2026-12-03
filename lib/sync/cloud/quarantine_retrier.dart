/// Resends the changes the connector quarantined ("couldn't sync") once the
/// server-side cause is fixed: the Sync tab's "Retry changes that couldn't
/// sync" (#343). Manual only.
///
/// Once a quarantined op has left `ps_crud`, a download can replace the
/// local row with the cloud copy, so the user's edit may survive only in the
/// entry's stored `opData`. A retry therefore resends the op as it was, with
/// its own type, rather than uploading the row as it is now: a full-row
/// upload would turn a PATCH into a PUT and overwrite columns the op never
/// sent, and a missing local row doesn't prove a delete. Every write is
/// conditional on the cloud row being no newer than the edit's own
/// `updated_at` ([CcrloggerBackendConnector.resendOp]), so a retry never
/// overwrites a later edit from another device; anything it can't check
/// that way is kept for manual repair.
library;

import 'dart:convert';

import 'package:powersync/powersync.dart'
    show CrudEntry, PowerSyncDatabase, UpdateType;
import 'package:supabase_flutter/supabase_flutter.dart'
    show PostgrestException, SupabaseClient;

import '../../data/db/database.dart' show SyncQuarantineData;
import 'ccrlogger_backend_connector.dart';
import 'drift_crud_quarantine.dart';
import 'powersync_schema.dart' show appSchema, kSyncedTableNames;

/// Reads one row of the signed-in account from Supabase; the retry uses it
/// to choose between a conditional update and an insert for a PUT.
abstract class CloudRowReader {
  /// [columns] of the row ([ownerId], [id]) in [table], or null when the
  /// cloud has no such row.
  Future<Map<String, dynamic>?> fetchRow(
      String table, String ownerId, String id, String columns);
}

class SupabaseCloudRowReader implements CloudRowReader {
  final SupabaseClient _client;
  SupabaseCloudRowReader(this._client);

  @override
  Future<Map<String, dynamic>?> fetchRow(
          String table, String ownerId, String id, String columns) =>
      _client
          .from(table)
          .select(columns)
          .eq('owner_id', ownerId)
          .eq('id', id)
          .maybeSingle();
}

/// Synced tables whose rows carry `updated_at`, so a later cloud edit can be
/// told apart from the quarantined one. Only `dives` lacks it: imported dive
/// content is never edited (principle 1).
final Set<String> kTablesWithUpdatedAt = {
  for (final t in appSchema.tables)
    if (t.columns.any((c) => c.name == 'updated_at')) t.name,
};

class QuarantineRetryRefusal {
  final String table;
  final String reason;
  const QuarantineRetryRefusal({required this.table, required this.reason});
}

/// An entry the retry kept without sending, because sending it could
/// overwrite something or can never work; someone has to look at it.
class QuarantineManualRepair {
  final String table;
  final String rowId;
  final String reason;
  const QuarantineManualRepair({
    required this.table,
    required this.rowId,
    required this.reason,
  });
}

class QuarantineRetryResult {
  final int sent;
  final List<QuarantineRetryRefusal> refused;
  final List<QuarantineManualRepair> manualRepair;

  /// Entries skipped because their row still has ops in the upload queue,
  /// which the normal upload sends.
  final int waitingInQueue;

  /// The network or server error that ended the run early, if one did.
  final Object? stoppedBy;

  const QuarantineRetryResult({
    this.sent = 0,
    this.refused = const [],
    this.manualRepair = const [],
    this.waitingInQueue = 0,
    this.stoppedBy,
  });
}

/// The result as the Sync tab shows it: "X sent, Y still refused: reason
/// (table)", then the entries kept for manual repair.
String formatQuarantineRetryResult(QuarantineRetryResult r) {
  final b = StringBuffer('${r.sent} sent, ${r.refused.length} still refused');
  if (r.refused.isNotEmpty) {
    final reasons = {for (final x in r.refused) '${x.reason} (${x.table})'};
    b.write(': ${reasons.join('; ')}');
  }
  b.writeln();
  if (r.manualRepair.isNotEmpty) {
    b
      ..writeln()
      ..writeln('Kept for manual repair:');
    for (final m in r.manualRepair) {
      b.writeln('  ${m.table} ${m.rowId}: ${m.reason}');
    }
  }
  if (r.waitingInQueue > 0) {
    b
      ..writeln()
      ..writeln('${r.waitingInQueue} still waiting in the upload queue; they '
          'upload with it.');
  }
  if (r.stoppedBy != null) {
    b
      ..writeln()
      ..writeln('Stopped by a network or server error; the rest were kept. '
          'Try again later.')
      ..writeln('  ${r.stoppedBy}');
  }
  return b.toString().trimRight();
}

class QuarantineRetrier {
  final DriftCrudQuarantine _quarantine;
  final CcrloggerBackendConnector _connector;
  final PowerSyncDatabase _ps;
  final CloudRowReader _cloud;
  final String? Function() _currentUserId;

  QuarantineRetrier({
    required DriftCrudQuarantine quarantine,
    required CcrloggerBackendConnector connector,
    required PowerSyncDatabase powerSync,
    required CloudRowReader cloud,
    required String? Function() currentUserId,
  })  : _quarantine = quarantine,
        _connector = connector,
        _ps = powerSync,
        _cloud = cloud,
        _currentUserId = currentUserId;

  /// The signed-in account's entries: the Sync tab's "N changes couldn't
  /// sync". Another account's entries can't be sent under this session, so
  /// they don't count; nothing counts while signed out.
  Future<int> countOwn() async {
    final uid = _currentUserId();
    if (uid == null) return 0;
    var n = 0;
    for (final entry in await _quarantine.list()) {
      if (_quarantinedForOtherAccount(entry, uid)) continue;
      final op = _parse(entry);
      if (op == null || await _otherAccountOwner(op, uid) == null) n++;
    }
    return n;
  }

  /// Tries every entry once, in the order the ops were queued.
  Future<QuarantineRetryResult> retry() async {
    final uid = _currentUserId();
    if (uid == null) return const QuarantineRetryResult();
    var sent = 0;
    var waiting = 0;
    final refused = <QuarantineRetryRefusal>[];
    final manual = <QuarantineManualRepair>[];
    Object? stoppedBy;
    void keep(SyncQuarantineData e, String reason) =>
        manual.add(QuarantineManualRepair(
            table: e.targetTable, rowId: e.rowId, reason: reason));

    for (final entry in await _quarantine.list()) {
      if (_quarantinedForOtherAccount(entry, uid)) continue;
      final op = _parse(entry);
      if (op == null) {
        keep(entry, 'not a change this app can resend');
        continue;
      }
      final table = entry.targetTable;
      final id = entry.rowId;

      if (await _otherAccountOwner(op, uid) != null) continue;

      // A side upload would race the queue, which sends this row anyway.
      if (await _hasQueuedOps(table, id)) {
        waiting++;
        continue;
      }

      if (!kTablesWithUpdatedAt.contains(table)) {
        keep(entry, "this table can't show whether the cloud copy changed "
            'since');
        continue;
      }
      // The write applies only while the cloud row is no newer than the
      // edit itself; when it was refused says nothing about other devices.
      final editedAt = op.opData?['updated_at'];
      if (editedAt is! num) {
        keep(entry, op.op == UpdateType.delete
            ? "a removal doesn't say when it was made, so it can't be "
                'checked against the cloud copy'
            : "this change doesn't say when it was made, so it can't be "
                'checked against the cloud copy');
        continue;
      }

      var cloudRowExists = false;
      if (op.op == UpdateType.put) {
        try {
          cloudRowExists = await _cloud.fetchRow(table, uid, id, 'id') != null;
        } catch (e) {
          stoppedBy = e;
          break;
        }
      }

      final send = await _payloadFor(op, entry.quarantinedAt, uid);
      switch (await _connector.resendOp(
        send,
        signedInUserId: uid,
        baseline: editedAt.toInt(),
        cloudRowExists: cloudRowExists,
        fetchLocalRow: _localRow,
      )) {
        case OpSent():
          await _quarantine.delete(entry.id);
          sent++;
        case OpRefused(:final error):
          await _quarantine.updateError(entry.id, error.toString());
          refused.add(QuarantineRetryRefusal(table: table, reason: _reason(error)));
        case OpTransient(:final error):
          stoppedBy = error.cause;
        case OpConflict(:final reason):
          keep(entry, reason);
        case OpOtherAccount():
          // The payload now names another account (a PUT of a local row
          // edited since); not this account's to send.
          continue;
        case OpDropped():
          // Only the upload queue's FK repair drops.
          keep(entry, 'a row it belongs to is missing');
      }
      if (stoppedBy != null) break;
    }
    return QuarantineRetryResult(
      sent: sent,
      refused: refused,
      manualRepair: manual,
      waitingInQueue: waiting,
      stoppedBy: stoppedBy,
    );
  }

  /// The entry as the op it was, or null when it can't be read back.
  CrudEntry? _parse(SyncQuarantineData e) {
    final type = switch (e.opType) {
      'put' => UpdateType.put,
      'patch' => UpdateType.patch,
      'delete' => UpdateType.delete,
      _ => null,
    };
    // The table name goes into SQL, so only synced tables pass.
    if (type == null || !kSyncedTableNames.contains(e.targetTable)) {
      return null;
    }
    Map<String, dynamic>? data;
    if (e.opData != null) {
      try {
        data = jsonDecode(e.opData!) as Map<String, dynamic>;
      } catch (_) {
        return null;
      }
    }
    if (type != UpdateType.delete && data == null) return null;
    return CrudEntry(e.opClientId, type, e.targetTable, e.rowId, null, data);
  }

  /// Whether the connector set this entry aside as another account's op.
  /// Decided from the stored entry, not the current local row: claiming or
  /// re-downloading the row later must not hand that account's edit to this
  /// one.
  bool _quarantinedForOtherAccount(SyncQuarantineData e, String uid) {
    final owner = OtherAccountOpException.ownerFromRecordedError(e.error);
    return owner != null && owner != uid;
  }

  Future<String?> _otherAccountOwner(CrudEntry op, String uid) =>
      CcrloggerBackendConnector.otherAccountOwnerOf(
        op: op.op,
        table: op.table,
        id: op.id,
        data: op.opData,
        signedInUserId: uid,
        fetchLocalRow: _localRow,
      );

  // Callers pass only synced table names (checked in [_parse], or the
  // connector's hard-coded FK parents), so the interpolation is safe.
  Future<Map<String, dynamic>?> _localRow(String table, String id) =>
      _ps.getOptional('SELECT * FROM $table WHERE id = ?', [id]);

  Future<bool> _hasQueuedOps(String table, String id) async =>
      await _ps.getOptional(
        "SELECT 1 FROM ps_crud WHERE json_extract(data, '\$.type') = ? "
        "AND json_extract(data, '\$.id') = ? LIMIT 1",
        [table, id],
      ) !=
      null;

  /// The op to resend: the same type and, for a PATCH, the same keys. A row
  /// edited locally after the quarantine has newer values than the stored
  /// ones; otherwise the stored ones stand, since a download may have put
  /// the cloud copy in the local row. A DELETE is sent only as itself.
  Future<CrudEntry> _payloadFor(
      CrudEntry op, int quarantinedAt, String uid) async {
    if (op.op == UpdateType.delete) return op;
    final stored = op.opData!;
    final local = await _localRow(op.table, op.id);
    final localUpdatedAt = local?['updated_at'];
    final localIsNewer =
        localUpdatedAt is num && localUpdatedAt > quarantinedAt;
    final Map<String, dynamic> payload;
    if (!localIsNewer) {
      payload = Map.of(stored);
    } else if (op.op == UpdateType.put) {
      payload = Map.of(local!)..remove('id');
    } else {
      payload = {
        for (final k in stored.keys)
          k: local!.containsKey(k) ? local[k] : stored[k],
      };
    }
    // Claim an ownerless row as the sign-in backfill does, or RLS refuses
    // it. A PATCH gains no owner_id key it didn't send.
    final stampPayload = op.op == UpdateType.put
        ? payload['owner_id'] == null
        : payload.containsKey('owner_id') && payload['owner_id'] == null;
    if (stampPayload) payload['owner_id'] = uid;
    if (local != null && local['owner_id'] == null) {
      await _ps.execute(
        'UPDATE ${op.table} SET owner_id = ? WHERE id = ? AND owner_id IS NULL',
        [uid, op.id],
      );
    }
    return CrudEntry(op.clientId, op.op, op.table, op.id, null, payload);
  }

  static String _reason(Object error) =>
      error is PostgrestException ? error.message : error.toString();
}
