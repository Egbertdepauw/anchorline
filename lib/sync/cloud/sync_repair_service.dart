/// The two repairs behind Settings → Sync → Repair, for rows and queued
/// uploads the regular sync can't get rid of: rows that carry no `owner_id` or
/// another account's, and an upload queue that stopped draining. See
/// `.claude/skills/sync-recovery`.
///
/// Both rewrite the user's data, so they run only when asked. The sign-in
/// repair that runs by itself is `OwnerIdBackfiller`, which never takes over
/// another account's rows.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:powersync/powersync.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show SupabaseClient;

import '../../data/db/database.dart';
import '../../diagnostics/sentry_redaction.dart';
import 'ccrlogger_backend_connector.dart'
    show CcrloggerBackendConnector, decodeJsonColumns;
import 'drift_crud_quarantine.dart';
import 'powersync_schema.dart' show kSyncedTableNames;
import 'sync_status_source.dart';

/// What [SyncRepairService.reassignTo] did.
class ReassignResult {
  /// The diagnostic the user reads and copies into a support mail. Written
  /// while the repair runs, so after a [failure] it shows how far it got. It
  /// names the account and row ids: never send it to Sentry.
  final String report;

  /// Rows re-owned per table; a table that needed nothing is absent.
  final Map<String, int> stamped;

  final int patchedPuts;
  final int skippedNonPuts;

  /// The error that ended the run early, or null when it finished. The rows
  /// and the queue change together or not at all.
  final Object? failure;

  const ReassignResult({
    required this.report,
    required this.stamped,
    required this.patchedPuts,
    required this.skippedNonPuts,
    required this.failure,
  });
}

/// What [SyncRepairService.pushQueue] did.
class PushQueueResult {
  /// Ops the server accepted.
  final int pushed;

  /// Ops the server refused or that can't be read; still queued.
  final int failed;

  /// Ops of another account; not sent, still queued.
  final int otherAccount;

  /// First line of each error → how often it occurred.
  final Map<String, int> errors;

  const PushQueueResult({
    required this.pushed,
    required this.failed,
    required this.otherAccount,
    required this.errors,
  });
}

class SyncRepairService {
  final PowerSyncDatabase _ps;
  final AppDatabase? _db;
  final SyncStatusSource? _syncStatus;
  final SupabaseClient Function() _supabase;

  /// [db] and [syncStatus] only add their lines to the re-assign report.
  /// [supabase] is a function because `Supabase.instance` throws until it is
  /// initialized, and re-assigning local rows must work without it.
  SyncRepairService({
    required PowerSyncDatabase powerSyncDb,
    required SupabaseClient Function() supabase,
    AppDatabase? db,
    SyncStatusSource? syncStatus,
  })  : _ps = powerSyncDb,
        _supabase = supabase,
        _db = db,
        _syncStatus = syncStatus;

  /// How many ops wait in the upload queue.
  Future<int> queueLength() async {
    final r = await _ps.getOptional(
      'SELECT COUNT(*) AS n FROM ps_crud',
    );
    return (r?['n'] as int?) ?? 0;
  }

  /// Makes [userId] the owner of the local rows and queued PUTs, also of those
  /// that name another account, then sends the oldest queued op once to learn
  /// why the queue isn't draining (it stays queued). The local writes are one
  /// transaction; the send comes after it, because a transaction holds the
  /// database's write lock and can't wait on the network. Never throws; see
  /// [ReassignResult.failure].
  Future<ReassignResult> reassignTo(String userId) async {
    final report = StringBuffer();
    final stamped = <String, int>{};
    var patched = 0;
    var skippedNonPut = 0;
    Object? failure;
    final reportFailure = _failureReporter('sync_repair_reassign');
    try {
      Future<int> countTotal(String table) async {
        final r = await _ps.getOptional('SELECT COUNT(*) AS n FROM $table');
        return (r?['n'] as int?) ?? 0;
      }

      Future<int> countMismatched(String table) async {
        final r = await _ps.getOptional(
          'SELECT COUNT(*) AS n FROM $table '
          'WHERE owner_id IS NULL OR owner_id != ?',
          [userId],
        );
        return (r?['n'] as int?) ?? 0;
      }

      report.writeln('User: $userId');
      report.writeln('');

      final divesTotal = await countTotal('dives');
      final samplesTotal = await countTotal('dive_samples');
      final divesToStamp = await countMismatched('dives');
      final samplesToStamp = await countMismatched('dive_samples');
      report.writeln('Local PowerSync rows:');
      report.writeln('  dives: $divesTotal (mismatched owner: $divesToStamp)');
      report.writeln(
          '  dive_samples: $samplesTotal (mismatched owner: $samplesToStamp)');
      report.writeln('');

      // ps_crud holds operations waiting to be uploaded. If this is > 0
      // and not draining, RLS is probably rejecting the upsert.
      final crudTotal = await countTotal('ps_crud');
      report.writeln('Upload queue (ps_crud): $crudTotal');
      if (crudTotal > 0) {
        final byTable = await _ps.getAll(
          // json_extract throws on an entry that isn't JSON.
          "SELECT CASE WHEN data IS NULL OR json_valid(data) "
          "THEN json_extract(data, '\$.type') ELSE '(unreadable)' END AS t, "
          'COUNT(*) AS n FROM ps_crud GROUP BY t ORDER BY n DESC',
        );
        for (final r in byTable) {
          report.writeln('  ${r['t']}: ${r['n']}');
        }
        // Peek at the oldest pending op so we can see what it's trying.
        final firstRow = await _ps.getOptional(
          'SELECT data FROM ps_crud ORDER BY id LIMIT 1',
        );
        if (firstRow != null) {
          final data = firstRow['data'] as String?;
          if (data != null) {
            final preview = data.length > 240 ? '${data.substring(0, 240)}…' : data;
            report.writeln('  oldest op preview: $preview');
          }
        }
      }
      report.writeln('');

      // Ops the connector permanently quarantined so they couldn't wedge the
      // queue (issue #2). A non-zero count means those changes never synced.
      final db = _db;
      if (db != null) {
        final quarantined = await DriftCrudQuarantine(db).count();
        report.writeln('Changes that couldn\'t sync (quarantined): '
            '$quarantined');
        report.writeln('');
      }

      // PowerSync sync status.
      final s = _syncStatus?.currentStatus;
      if (s != null) {
        report.writeln('Sync status:');
        report.writeln('  connected: ${s.connected}');
        report.writeln('  uploading: ${s.uploading}');
        report.writeln('  downloading: ${s.downloading}');
        report.writeln('  lastSyncedAt: ${s.lastSyncedAt ?? "(never)"}');
        // Surface the swallowed upload/download failure — when the queue is
        // wedged on a rejected CRUD op this names the offending table/row +
        // Postgres error (see issue #2).
        report.writeln('  uploadError: ${s.uploadError ?? "(none)"}');
        report.writeln('  downloadError: ${s.downloadError ?? "(none)"}');
        report.writeln('');
      }

      final stateBefore = report.toString();
      try {
        await _ps.writeTransaction((tx) async {
          // Every synced table, from the schema so a new one can't be
          // forgotten. All of them have an owner_id; a test guards that.
          report.writeln('Stamped owner_id on live rows:');
          for (final t in kSyncedTableNames) {
            final before = await tx.getOptional(
              'SELECT COUNT(*) AS n FROM $t '
              'WHERE owner_id IS NULL OR owner_id != ?',
              [userId],
            );
            final n = (before?['n'] as int?) ?? 0;
            if (n == 0) continue;
            await tx.execute(
              'UPDATE $t SET owner_id = ? '
              'WHERE owner_id IS NULL OR owner_id != ?',
              [userId, userId],
            );
            stamped[t] = n;
            report.writeln('  $t: stamped $n');
          }
          report.writeln('');

          // Patch ps_crud entries whose PUT data is missing/wrong owner_id.
          // PowerSync sends `data.data` to Supabase as the row body; if RLS
          // rejects one row the whole batch retries forever and uploading
          // stays false. Rewriting the JSON in-place is invasive but safe —
          // we change only the owner_id field, nothing else.
          final crudRows = await tx.getAll(
            'SELECT id, data FROM ps_crud ORDER BY id',
          );
          for (final r in crudRows) {
            final crudId = r['id'];
            final raw = r['data'] as String?;
            if (raw == null) continue;
            final Map<String, dynamic> parsed;
            try {
              parsed = jsonDecode(raw) as Map<String, dynamic>;
            } catch (e, st) {
              // Skipped, not a reason to stop: an entry nobody can read is
              // never sent, so it can't reach the wrong account, and leaving
              // it untouched loses nothing.
              report.writeln(
                  '  ps_crud #$crudId: unreadable, left as it is ($e)');
              reportFailure(e, st);
              continue;
            }
            if (parsed['op'] != 'PUT') {
              skippedNonPut++;
              continue;
            }
            final inner = parsed['data'];
            if (inner is! Map<String, dynamic>) continue;
            final current = inner['owner_id'];
            if (current == userId) continue;
            inner['owner_id'] = userId;
            await tx.execute(
              'UPDATE ps_crud SET data = ? WHERE id = ?',
              [jsonEncode(parsed), crudId],
            );
            patched++;
          }
        });
      } catch (_) {
        // Rolled back, so what was counted and written so far didn't happen.
        stamped.clear();
        patched = 0;
        skippedNonPut = 0;
        report
          ..clear()
          ..write(stateBefore)
          ..writeln('Nothing was changed.');
        rethrow;
      }
      report.writeln(
          'Patched $patched queued PUT op(s) ($skippedNonPut non-PUT skipped).');

      // Replay the actual oldest pending op from ps_crud against Supabase.
      // This is exactly what PowerSync's uploader does — if it fails, the
      // error tells us why the queue isn't draining.
      final firstCrud = await _ps.getOptional(
        'SELECT id, data FROM ps_crud ORDER BY id LIMIT 1',
      );
      if (firstCrud != null) {
        final data = firstCrud['data'] as String?;
        report.writeln('');
        report.writeln('Replay oldest ps_crud op (#${firstCrud['id']}):');
        if (data == null) {
          report.writeln('  (no data column)');
        } else {
          try {
            final parsed = jsonDecode(data) as Map<String, dynamic>;
            final opType = parsed['op'] as String?;
            final table = parsed['type'] as String?;
            final rowId = parsed['id'] as String?;
            final rowData = parsed['data'] as Map<String, dynamic>?;
            report.writeln('  op=$opType table=$table id=$rowId');
            if (rowData != null) {
              report.writeln('  cols: ${rowData.keys.toList()..sort()}');
            }
            if (table == null || rowId == null) {
              report.writeln('  → cannot replay (missing table/id)');
            } else {
              try {
                final updateType = switch (opType) {
                  'PUT' => UpdateType.put,
                  'PATCH' => UpdateType.patch,
                  'DELETE' => UpdateType.delete,
                  _ => null,
                };
                // Same attribution check as the regular upload and the drain.
                if (updateType != null &&
                    await CcrloggerBackendConnector.isQueuedByAnotherAccount(
                      op: updateType,
                      table: table,
                      id: rowId,
                      data: rowData,
                      signedInUserId:
                          _supabase().auth.currentSession?.user.id,
                      // The table is validated against the synced tables by
                      // the check before this runs, so the interpolation is
                      // safe.
                      fetchLocalRow: (t, i) => _ps
                          .getOptional('SELECT * FROM $t WHERE id = ?', [i]),
                    )) {
                  report.writeln('  → belongs to another account; not sent, '
                      'left in the queue');
                  throw const _ReplaySkipped();
                }
                final client = _supabase();
                switch (opType) {
                  case 'PUT':
                    await client.from(table).upsert({
                      ...decodeJsonColumns(table, rowData),
                      'id': rowId,
                    });
                    report.writeln('  → OK');
                  case 'PATCH':
                    if (rowData != null) {
                      await client
                          .from(table)
                          .update(decodeJsonColumns(table, rowData))
                          .eq('id', rowId);
                      report.writeln('  → OK');
                    } else {
                      report.writeln('  → skipped (no PATCH data)');
                    }
                  case 'DELETE':
                    await client.from(table).delete().eq('id', rowId);
                    report.writeln('  → OK');
                  default:
                    report.writeln('  → unknown op type');
                }
              } on _ReplaySkipped {
                // Already reported above.
              } catch (e, st) {
                report.writeln('  → ERROR: $e');
                reportFailure(e, st);
              }
            }
          } catch (e, st) {
            report.writeln('  → parse failed: $e');
            reportFailure(e, st);
            final preview = data.length > 240 ? '${data.substring(0, 240)}…' : data;
            report.writeln('  raw: $preview');
          }
        }
      }
    } catch (e, st) {
      debugPrint('Force-stamp diag failed: $e\n$st');
      report.writeln('');
      report.writeln('FAILED: $e');
      failure = e;
      reportFailure(e, st);
    }
    return ReassignResult(
      report: report.toString(),
      stamped: stamped,
      patchedPuts: patched,
      skippedNonPuts: skippedNonPut,
      failure: failure,
    );
  }

  /// Sends the queued ops one by one, past the ones that fail. Removes those
  /// that went through, and entries that name no row or a known operation,
  /// which can never be sent, or carry no change. [keepGoing] is asked before
  /// each batch.
  ///
  /// Not a transaction: each op's removal must follow its own upload, and is a
  /// single statement. Were the removals held back and rolled back together,
  /// ops the server already has would be sent again.
  Future<PushQueueResult> pushQueue({
    required bool Function() keepGoing,
  }) async {
    final supa = _supabase();
    var processed = 0;
    var failed = 0;
    var otherAccount = 0;
    final signedInUserId = supa.auth.currentSession?.user.id;
    final errors = <String, int>{}; // error message → count
    final reportFailure = _failureReporter('sync_repair_push');
    var lastId = 0;

    // Walk ps_crud in id order, batching 50 at a time. Advancing `lastId`
    // past every op we touch (success or fail) prevents an infinite loop
    // on a poison-pill row.
    while (keepGoing()) {
      final batch = await _ps.getAll(
        'SELECT id, data FROM ps_crud WHERE id > ? ORDER BY id LIMIT 50',
        [lastId],
      );
      if (batch.isEmpty) break;
      for (final row in batch) {
        final crudId = (row['id'] as int?) ?? 0;
        lastId = crudId;
        final raw = row['data'] as String?;
        if (raw == null) {
          await _ps.execute('DELETE FROM ps_crud WHERE id = ?', [crudId]);
          continue;
        }
        try {
          final parsed = jsonDecode(raw) as Map<String, dynamic>;
          final op = parsed['op'] as String?;
          final table = parsed['type'] as String?;
          final id = parsed['id'] as String?;
          final data = parsed['data'];
          if (table == null || id == null) {
            // Malformed entry; remove to keep the queue moving.
            await _ps.execute('DELETE FROM ps_crud WHERE id = ?', [crudId]);
            continue;
          }
          // Same attribution check as the regular upload: an op queued by
          // another account is left in ps_crud, not sent and not deleted.
          final updateType = switch (op) {
            'PUT' => UpdateType.put,
            'PATCH' => UpdateType.patch,
            'DELETE' => UpdateType.delete,
            _ => null,
          };
          if (updateType != null &&
              await CcrloggerBackendConnector.isQueuedByAnotherAccount(
                op: updateType,
                table: table,
                id: id,
                data: data is Map<String, dynamic> ? data : null,
                signedInUserId: signedInUserId,
                // The table is validated against the synced tables by the
                // check before this runs, so the interpolation is safe.
                fetchLocalRow: (t, i) =>
                    _ps.getOptional('SELECT * FROM $t WHERE id = ?', [i]),
              )) {
            otherAccount++;
            continue;
          }
          switch (op) {
            case 'PUT':
              await supa.from(table).upsert({
                ...decodeJsonColumns(table, data as Map<String, dynamic>?),
                'id': id,
              });
            case 'PATCH':
              if (data is! Map<String, dynamic>) {
                // Nothing to send, so removed without counting as pushed.
                await _ps.execute('DELETE FROM ps_crud WHERE id = ?', [crudId]);
                continue;
              }
              await supa
                  .from(table)
                  .update(decodeJsonColumns(table, data))
                  .eq('id', id);
            case 'DELETE':
              await supa.from(table).delete().eq('id', id);
            default:
              // Unknown op — drop it so the drain continues.
              await _ps.execute('DELETE FROM ps_crud WHERE id = ?', [crudId]);
              continue;
          }
          await _ps.execute('DELETE FROM ps_crud WHERE id = ?', [crudId]);
          processed++;
        } catch (e, st) {
          failed++;
          reportFailure(e, st);
          final key = e.toString().split('\n').first;
          errors[key] = (errors[key] ?? 0) + 1;
          debugPrint('Drain: ps_crud #$crudId failed: $e');
          // Don't delete — leave failed ops in place for inspection.
        }
      }
    }
    return PushQueueResult(
      pushed: processed,
      failed: failed,
      otherAccount: otherAccount,
      errors: errors,
    );
  }
}

/// Sends a run's failures to Sentry, without their text, tagged [area]. Each
/// kind goes once: a stuck queue can fail the same way hundreds of times.
void Function(Object error, StackTrace stack) _failureReporter(String area) {
  final reported = <RedactedError>{};
  return (error, stack) {
    if (!reported.add(redactError(error))) return;
    unawaited(captureRedactedException(error, stack, tags: {'area': area}));
  };
}

/// Thrown inside the "Replay oldest ps_crud op" diagnostic to skip the send
/// after the op was found to belong to another account.
class _ReplaySkipped implements Exception {
  const _ReplaySkipped();
}
