/// One-shot Drift → PowerSync migration for existing dive data.
///
/// Pre-Phase-2.5 builds wrote dives + samples + raw blobs to Drift's
/// `dives` / `dive_samples` tables. Post-Phase-2.5, dives + samples
/// live in PowerSync (so they sync across devices) and raw blobs in
/// Drift's new local-only `dive_raw_blobs` table.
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

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:powersync/powersync.dart';

import '../../data/db/database.dart';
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
        await tx.execute(
          'INSERT INTO dives '
          '(id, owner_id, dc_serial, dc_dive_number, start_time, end_time, '
          'utc_offset_minutes, duration_seconds, max_depth_mm, dive_mode, '
          'deco_model, gf_low, gf_high, atmospheric_pressure_mbar, '
          'water_density, log_version, dc_model, dc_firmware, '
          'sample_interval_ms, gas_mixes_json, tanks_json, '
          'sensor_calibration_json, '
          'configured_stack_seconds, stack_remaining_at_start_seconds, '
          'stack_remaining_at_end_seconds, parser_version, imported_at, '
          'subsurface_uploaded_at, deleted_at, version, sync_status) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, '
          '?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
          [
            dive.id,
            ownerId,
            dive.dcSerial,
            dive.dcDiveNumber,
            dive.startTime,
            dive.endTime,
            dive.utcOffsetMinutes,
            dive.durationSeconds,
            dive.maxDepthMm,
            dive.diveMode,
            dive.decoModel,
            dive.gfLow,
            dive.gfHigh,
            dive.atmosphericPressureMbar,
            dive.waterDensity,
            dive.logVersion,
            dive.dcModel,
            dive.dcFirmware,
            dive.sampleIntervalMs,
            dive.gasMixesJson,
            dive.tanksJson,
            dive.sensorCalibrationJson,
            dive.configuredStackSeconds,
            dive.stackRemainingAtStartSeconds,
            dive.stackRemainingAtEndSeconds,
            dive.parserVersion,
            dive.importedAt,
            dive.subsurfaceUploadedAt,
            dive.deletedAt,
            1,
            0,
          ],
        );
        await tx.execute(
          'INSERT INTO dive_samples '
          '(id, owner_id, sample_count, depth_blob, temperature_blob, '
          'ppo2_blob, cell_mv0_blob, cell_mv1_blob, cell_mv2_blob, '
          'setpoint_blob, cns_blob, deco_depth_blob, deco_time_blob, '
          'tts_blob, gas_mix_idx_blob, status_blob, tank_pressures_blob, '
          'created_at, updated_at, version, sync_status) '
          'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
          [
            dive.id,
            ownerId,
            samples.sampleCount,
            base64Encode(samples.depthBlob),
            base64Encode(samples.temperatureBlob),
            base64Encode(samples.ppo2Blob),
            base64Encode(samples.cellMv0Blob),
            base64Encode(samples.cellMv1Blob),
            base64Encode(samples.cellMv2Blob),
            base64Encode(samples.setpointBlob),
            base64Encode(samples.cnsBlob),
            base64Encode(samples.decoDepthBlob),
            base64Encode(samples.decoTimeBlob),
            base64Encode(samples.ttsBlob),
            base64Encode(samples.gasMixIdxBlob),
            base64Encode(samples.statusBlob),
            samples.tankPressuresBlob == null
                ? null
                : base64Encode(samples.tankPressuresBlob!),
            nowMs,
            nowMs,
            1,
            0,
          ],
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
