/// One-shot Drift → PowerSync migration for existing dive data.
///
/// Old builds wrote dives + samples + raw blobs to Drift's `dives` /
/// `dive_samples` tables, and a user can upgrade from one at any time.
/// Dives + samples belong in PowerSync (so they sync across devices) and
/// raw blobs in Drift's local-only `dive_raw_blobs` table.
///
/// On every app start we run this migrator, in two independent steps:
///
/// 1. Every legacy raw blob missing from `dive_raw_blobs` is copied there.
/// 2. Every legacy dive missing from PowerSync has its metadata + samples
///    copied in (sample blobs base64-encoded for the text-only PowerSync
///    columns).
///
/// The two live in different databases, so no transaction can cover both.
/// Each step therefore checks its own target, and a run that was cut short
/// is completed by the next one (#467). Idempotent — re-running after
/// migration is a no-op.
library;

import 'package:flutter/foundation.dart';
import 'package:powersync/powersync.dart';

import '../../data/db/database.dart';
import '../../data/db/dive_columns.dart';
import 'ccrlogger_backend_connector.dart' show SessionSource;

class DivesPowerSyncMigrator {
  final AppDatabase _drift;
  final PowerSyncDatabase _ps;
  final SessionSource _session;

  DivesPowerSyncMigrator(this._drift, this._ps, this._session);

  /// Copies any legacy raw blob and any Drift `dives` row that is missing
  /// from its new home. Returns the number of dives copied to PowerSync.
  Future<int> migrate() async {
    await _copyMissingRawBlobs();

    final ownerId = _session.currentSession?.user.id;
    // Ids only: a full row carries its raw blob, and on nearly every launch
    // no row is needed at all.
    final idQuery = _drift.selectOnly(_drift.dives)
      ..addColumns([_drift.dives.id]);
    final driftIds =
        await idQuery.map((row) => row.read(_drift.dives.id)!).get();

    var migrated = 0;
    for (final id in driftIds) {
      final exists =
          await _ps.getOptional('SELECT id FROM dives WHERE id = ?', [id]);
      if (exists != null) continue;

      final dive = await (_drift.select(_drift.dives)
            ..where((d) => d.id.equals(id)))
          .getSingle();
      final samples = await (_drift.select(_drift.diveSamples)
            ..where((s) => s.diveId.equals(dive.id)))
          .getSingleOrNull();
      if (samples == null) {
        debugPrint(
            'DivesPowerSyncMigrator: skipping ${dive.id} — no samples row');
        continue;
      }

      final nowMs = DateTime.now().millisecondsSinceEpoch;

      await _ps.writeTransaction((tx) async {
        await insertRow(
          tx,
          'dives',
          diveRow(
            id: dive.id,
            ownerId: ownerId,
            content: {for (final c in diveColumns) c.name: c.legacy(dive)},
            parserVersion: dive.parserVersion,
            importedAtSeconds: dive.importedAt,
            subsurfaceUploadedAt: dive.subsurfaceUploadedAt,
            deletedAt: dive.deletedAt,
            // The legacy table never held any.
            matchCandidatesJson: null,
          ),
        );
        await insertRow(
          tx,
          'dive_samples',
          samplesRow(
            diveId: dive.id,
            ownerId: ownerId,
            content: {for (final c in sampleColumns) c.name: c.legacy(samples)},
            // The server protects a samples row by its own version only, so
            // without one an older build could replace the blobs (#506).
            parserVersion: dive.parserVersion,
            dcFamily: null,
            nowMs: nowMs,
          ),
        );
      });

      migrated++;
    }
    if (migrated > 0) {
      debugPrint(
          'DivesPowerSyncMigrator: copied $migrated Drift dives → PowerSync');
    }
    return migrated;
  }

  /// Keeps re-parse-after-parser-bug-fix working on this device. A blob that
  /// is already there stays: a later download may have stored a newer one.
  Future<void> _copyMissingRawBlobs() async {
    try {
      final copied = await _drift.customUpdate(
        'INSERT INTO dive_raw_blobs (dive_id, raw_blob) '
        'SELECT d.id, d.raw_blob FROM dives d '
        'WHERE NOT EXISTS '
        '(SELECT 1 FROM dive_raw_blobs b WHERE b.dive_id = d.id)',
        updates: {_drift.diveRawBlobs},
      );
      if (copied > 0) {
        debugPrint('DivesPowerSyncMigrator: copied $copied raw blobs');
      }
    } catch (e, st) {
      // The app awaits this before its first frame, so a full disk must not
      // block the launch. The legacy row still holds the blob; the next
      // launch tries again.
      debugPrint('DivesPowerSyncMigrator: raw blob copy failed: $e\n$st');
    }
  }
}
