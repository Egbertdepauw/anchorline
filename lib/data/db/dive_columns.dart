/// The columns of the PowerSync `dives` and `dive_samples` tables and where
/// their values come from.
///
/// The import, the refresh and the legacy migration all write from these
/// definitions, so a new column is added once. Every source is a required
/// argument: a column can't be left out of one of them unnoticed and stored
/// as NULL (#487).
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:sqlite_async/sqlite_async.dart' show SqliteWriteContext;
import 'package:subsurface_core/data/models/dive.dart' as model;
import 'package:subsurface_core/data/sample_codec/event_codec.dart';
import 'package:subsurface_core/data/sample_codec/sample_codec.dart';
import 'package:subsurface_core/shearwater/parser/dive_converter.dart';

import 'database.dart';

/// `version` and `sync_status` of a row that was just inserted.
const _firstRowVersion = 1;
const _notSyncedStatus = 0;

/// Inserts [row], keyed by column name, into [table].
Future<void> insertRow(
    SqliteWriteContext tx, String table, Map<String, Object?> row) async {
  await tx.execute(
    'INSERT INTO $table (${row.keys.join(', ')}) '
    'VALUES (${List.filled(row.length, '?').join(', ')})',
    [...row.values],
  );
}

// ── dives ───────────────────────────────────────────────────────────────────

/// What a refresh does with a stored `dives` column.
enum DiveRefresh {
  /// Stays as stored.
  keep,

  /// Takes the incoming value.
  replace,

  /// Takes the incoming value unless that is NULL: a reader that doesn't know
  /// the value must not erase a stored one.
  keepIfNull,

  /// Becomes the stored start plus the incoming dive's length, because the
  /// stored start time never moves.
  fromStoredStart,

  /// Like [replace], but only for a download: a re-parse of a stored blob
  /// may not set it.
  downloadOnly,

  /// Like [keepIfNull], but only for a download.
  downloadOnlyKeepIfNull,
}

/// A `dives` column that holds imported content.
class DiveColumn {
  final String name;

  /// The value from a parsed dive.
  final Object? Function(model.Dive d) imported;

  /// The value copied from the legacy Drift table.
  final Object? Function(Dive row) legacy;

  final DiveRefresh refresh;

  const DiveColumn(
    this.name, {
    required this.imported,
    required this.legacy,
    required this.refresh,
  });
}

/// For columns added after dives moved to PowerSync: no build ever wrote them
/// to the legacy table.
Null _notInLegacy(Object? _) => null;

/// The `dives` columns that hold imported content; [diveRow] is the whole row.
final List<DiveColumn> diveColumns = [
  DiveColumn('dc_serial',
      imported: (d) => d.dcSerial,
      legacy: (row) => row.dcSerial,
      refresh: DiveRefresh.downloadOnly),
  DiveColumn('dc_dive_number',
      imported: (d) => d.dcDiveNumber,
      legacy: (row) => row.dcDiveNumber,
      refresh: DiveRefresh.downloadOnly),
  DiveColumn('start_time',
      imported: (d) => d.startTime.millisecondsSinceEpoch ~/ 1000,
      legacy: (row) => row.startTime,
      refresh: DiveRefresh.keep),
  DiveColumn('end_time',
      imported: (d) => d.endTime.millisecondsSinceEpoch ~/ 1000,
      legacy: (row) => row.endTime,
      refresh: DiveRefresh.fromStoredStart),
  DiveColumn('utc_offset_minutes',
      imported: (d) => d.utcOffsetMinutes,
      legacy: (row) => row.utcOffsetMinutes,
      refresh: DiveRefresh.replace),
  DiveColumn('duration_seconds',
      imported: (d) => d.duration.inSeconds,
      legacy: (row) => row.durationSeconds,
      refresh: DiveRefresh.replace),
  DiveColumn('max_depth_mm',
      imported: (d) => (d.maxDepthMeters * 1000).round(),
      legacy: (row) => row.maxDepthMm,
      refresh: DiveRefresh.replace),
  DiveColumn('dive_mode',
      imported: (d) => d.diveMode.value,
      legacy: (row) => row.diveMode,
      refresh: DiveRefresh.replace),
  DiveColumn('deco_model',
      imported: (d) => d.decoModel.value,
      legacy: (row) => row.decoModel,
      refresh: DiveRefresh.replace),
  DiveColumn('gf_low',
      imported: (d) => d.gfLow,
      legacy: (row) => row.gfLow,
      refresh: DiveRefresh.replace),
  DiveColumn('gf_high',
      imported: (d) => d.gfHigh,
      legacy: (row) => row.gfHigh,
      refresh: DiveRefresh.replace),
  DiveColumn('atmospheric_pressure_mbar',
      imported: (d) => d.atmosphericPressureMbar,
      legacy: (row) => row.atmosphericPressureMbar,
      refresh: DiveRefresh.replace),
  DiveColumn('water_density',
      imported: (d) => d.waterDensityKgM3,
      legacy: (row) => row.waterDensity,
      refresh: DiveRefresh.replace),
  DiveColumn('log_version',
      imported: (d) => d.logVersion,
      legacy: (row) => row.logVersion,
      refresh: DiveRefresh.replace),
  DiveColumn('dc_model',
      imported: (d) => d.dcModel.index,
      legacy: (row) => row.dcModel,
      refresh: DiveRefresh.replace),
  DiveColumn('dc_firmware',
      // The converter does not capture the firmware yet.
      imported: (d) => null,
      legacy: (row) => row.dcFirmware,
      refresh: DiveRefresh.keepIfNull),
  DiveColumn('dc_vendor',
      imported: (d) => d.dcVendor,
      legacy: _notInLegacy,
      refresh: DiveRefresh.keepIfNull),
  DiveColumn('dc_product',
      imported: (d) => d.dcProduct,
      legacy: _notInLegacy,
      refresh: DiveRefresh.keepIfNull),
  DiveColumn('dc_family',
      imported: (d) => d.dcFamily,
      legacy: _notInLegacy,
      refresh: DiveRefresh.replace),
  DiveColumn('dc_model_code',
      imported: (d) => d.dcModelCode,
      legacy: _notInLegacy,
      refresh: DiveRefresh.replace),
  DiveColumn('dc_fingerprint',
      imported: (d) => d.dcFingerprint,
      legacy: _notInLegacy,
      refresh: DiveRefresh.downloadOnlyKeepIfNull),
  DiveColumn('sample_interval_ms',
      imported: (d) => d.sampleIntervalMs,
      legacy: (row) => row.sampleIntervalMs,
      refresh: DiveRefresh.replace),
  DiveColumn('gas_mixes_json',
      imported: (d) =>
          jsonEncode(d.gasMixes.map((g) => g.toJson()).toList()),
      legacy: (row) => row.gasMixesJson,
      refresh: DiveRefresh.replace),
  DiveColumn('tanks_json',
      imported: (d) => d.tanks.isEmpty
          ? null
          : jsonEncode(d.tanks.map((t) => t.toJson()).toList()),
      legacy: (row) => row.tanksJson,
      refresh: DiveRefresh.replace),
  DiveColumn('sensor_calibration_json',
      // Empty list (OC dives) → null so the mapper / chart fallback (0.021)
      // is used uniformly with legacy rows.
      imported: (d) => d.sensorCalibration.isEmpty
          ? null
          : jsonEncode(d.sensorCalibration),
      legacy: (row) => row.sensorCalibrationJson,
      refresh: DiveRefresh.replace),
  DiveColumn('configured_stack_seconds',
      imported: (d) => d.configuredStackSeconds,
      legacy: (row) => row.configuredStackSeconds,
      refresh: DiveRefresh.replace),
  DiveColumn('stack_remaining_at_start_seconds',
      imported: (d) => d.stackRemainingAtStartSeconds,
      legacy: (row) => row.stackRemainingAtStartSeconds,
      refresh: DiveRefresh.replace),
  DiveColumn('stack_remaining_at_end_seconds',
      imported: (d) => d.stackRemainingAtEndSeconds,
      legacy: (row) => row.stackRemainingAtEndSeconds,
      refresh: DiveRefresh.replace),
];

/// A new `dives` row; [content] holds the values of [diveColumns].
Map<String, Object?> diveRow({
  required String id,
  required String? ownerId,
  required Map<String, Object?> content,
  required int parserVersion,
  required int importedAtSeconds,
  required int? subsurfaceUploadedAt,
  required int? deletedAt,
  required String? matchCandidatesJson,
}) =>
    {
      'id': id,
      'owner_id': ownerId,
      ...content,
      'parser_version': parserVersion,
      'imported_at': importedAtSeconds,
      'subsurface_uploaded_at': subsurfaceUploadedAt,
      'deleted_at': deletedAt,
      'match_candidates_json': matchCandidatesJson,
      'version': _firstRowVersion,
      'sync_status': _notSyncedStatus,
    };

// ── dive_samples ────────────────────────────────────────────────────────────

/// The recording of one dive, encoded once for all its columns.
class EncodedRecording {
  final int sampleCount;

  /// Gzipped columns under their [SampleCodec] names.
  final Map<String, Uint8List> blobs;
  final Uint8List? events;

  EncodedRecording(ConvertedDive converted)
      : sampleCount = converted.samples.sampleCount,
        blobs = SampleCodec.encode(converted.samples),
        events = EventCodec.encode(converted.events);
}

class SampleColumn {
  final String name;
  final Object? Function(EncodedRecording r) imported;

  /// The value copied from the legacy Drift table.
  final Object? Function(DiveSample row) legacy;

  const SampleColumn(this.name, {required this.imported, required this.legacy});

  /// A blob column: [codecName] is its name in [SampleCodec.encode], which
  /// leaves out a channel the dive doesn't have (stored as NULL).
  SampleColumn.blob(
    this.name,
    String codecName, {
    required Uint8List? Function(DiveSample row) legacy,
  })  : imported = ((r) => _base64OrNull(r.blobs[codecName])),
        legacy = ((row) => _base64OrNull(legacy(row)));
}

/// PowerSync has no blob column type, so blobs are stored as base64 text.
String? _base64OrNull(Uint8List? blob) =>
    blob == null ? null : base64Encode(blob);

/// The `dive_samples` columns that hold the recording. An insert and a
/// refresh both write all of them; [samplesRow] is the whole row.
final List<SampleColumn> sampleColumns = [
  SampleColumn('sample_count',
      imported: (r) => r.sampleCount, legacy: (row) => row.sampleCount),
  SampleColumn.blob('depth_blob', 'depth', legacy: (row) => row.depthBlob),
  SampleColumn.blob('temperature_blob', 'temperature',
      legacy: (row) => row.temperatureBlob),
  SampleColumn.blob('ppo2_blob', 'ppo2', legacy: (row) => row.ppo2Blob),
  SampleColumn.blob('cell_mv0_blob', 'cellMv0',
      legacy: (row) => row.cellMv0Blob),
  SampleColumn.blob('cell_mv1_blob', 'cellMv1',
      legacy: (row) => row.cellMv1Blob),
  SampleColumn.blob('cell_mv2_blob', 'cellMv2',
      legacy: (row) => row.cellMv2Blob),
  SampleColumn.blob('setpoint_blob', 'setpoint',
      legacy: (row) => row.setpointBlob),
  SampleColumn.blob('cns_blob', 'cns', legacy: (row) => row.cnsBlob),
  SampleColumn.blob('deco_depth_blob', 'decoDepth',
      legacy: (row) => row.decoDepthBlob),
  SampleColumn.blob('deco_time_blob', 'decoTime',
      legacy: (row) => row.decoTimeBlob),
  SampleColumn.blob('tts_blob', 'tts', legacy: (row) => row.ttsBlob),
  SampleColumn.blob('gas_mix_idx_blob', 'gasMixIdx',
      legacy: (row) => row.gasMixIdxBlob),
  SampleColumn.blob('status_blob', 'status', legacy: (row) => row.statusBlob),
  SampleColumn.blob('tank_pressures_blob', 'tankPressures',
      legacy: (row) => row.tankPressuresBlob),
  SampleColumn.blob('cell_ppo2_blob', 'cellPpo2', legacy: _notInLegacy),
  SampleColumn('events_blob',
      imported: (r) => _base64OrNull(r.events), legacy: _notInLegacy),
];

/// The [sampleColumns] of [converted].
Map<String, Object?> encodedSamples(ConvertedDive converted) {
  final recording = EncodedRecording(converted);
  return {for (final c in sampleColumns) c.name: c.imported(recording)};
}

/// A new `dive_samples` row; [content] holds the values of [sampleColumns].
Map<String, Object?> samplesRow({
  required String diveId,
  required String? ownerId,
  required Map<String, Object?> content,
  required int? parserVersion,
  required int? dcFamily,
  required int nowMs,
}) =>
    {
      'id': diveId, // PowerSync's implicit `id` PK doubles as dive_id here.
      'owner_id': ownerId,
      ...content,
      'parser_version': parserVersion,
      'dc_family': dcFamily,
      'created_at': nowMs,
      'updated_at': nowMs,
      'version': _firstRowVersion,
      'sync_status': _notSyncedStatus,
    };
