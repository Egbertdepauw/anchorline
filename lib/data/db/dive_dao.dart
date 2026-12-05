/// Data Access Object for dive CRUD operations.
///
/// Phase 2.5 hybrid: dive metadata + parsed samples live in PowerSync
/// so they sync across devices ("import once on iPhone, see everywhere").
/// The raw Shearwater binary blob stays local in Drift's `dive_raw_blobs`
/// table — it's only needed for re-parsing after a parser bug fix and
/// not worth syncing.
///
/// Sample blobs are gzipped Float32 columnar binary in transit through
/// the codec; PowerSync's only column types are text/integer/real, so we
/// base64-encode them at write and decode at read. Mirrors how
/// `dive_annotations` handles jsonb at the seam.
///
/// Returned `Dive` instances always carry an empty `rawBlob` field —
/// the legacy column on the Drift `Dive` row class is unused now;
/// callers that need raw bytes call `getRawBlob(id)` which goes to
/// `dive_raw_blobs`.
library;

import 'dart:convert';
import 'dart:developer' as developer;

import 'package:drift/drift.dart';
import 'package:powersync/powersync.dart' show PowerSyncDatabase;

import 'package:subsurface_core/data/models/annotation.dart' as core;
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;
import 'package:subsurface_core/data/models/dive_event.dart';
import 'package:subsurface_core/data/models/sample_set.dart';
import 'package:subsurface_core/data/sample_codec/event_codec.dart';
import 'package:subsurface_core/data/sample_codec/sample_codec.dart';
import 'package:subsurface_core/shearwater/parser/dive_converter.dart';
import 'package:subsurface_core/shearwater/parser/hardware.dart'
    show ShearwaterModel, shearwaterProductName;
import 'package:subsurface_core/subsurface_core.dart'
    show
        kFitDcFamily,
        kShearwaterVendor,
        kSubsurfaceImportedParserVersion,
        subsurfaceSerialForms;
import '../../analysis/merge/merged_gas_mixes.dart';
import '../import/cylinder_remap.dart';
import '../import/refresh_policy.dart';
import '../import/same_dive_matcher.dart';
import '../models/dive_attachment.dart' show UploadState;
import '../../sync/cloud/ccrlogger_backend_connector.dart' show SessionSource;
import 'database.dart';
import 'dive_annotations_dao.dart' show writeDiveAnnotation;

part 'dive_dao_refresh.dart';

/// What [DiveDao.importDive] did with an incoming dive.
enum ImportOutcome {
  /// A new dive was stored.
  inserted,

  /// A new dive was stored, but several stored dives look like the same dive;
  /// it carries their ids in `match_candidates_json`.
  insertedFlagged,

  /// A stored dive's imported data was replaced in place.
  refreshed,

  /// The dive was already stored and nothing needed to change (the raw blob
  /// is still stored).
  unchanged,

  /// The incoming parse was unusable (no samples or no duration); the stored
  /// dive stays as it was.
  rejected,
}

class DiveDao {
  final AppDatabase _drift;
  final PowerSyncDatabase _ps;
  final SessionSource _session;

  DiveDao(this._drift, this._ps, this._session);

  String? get _ownerId => _session.currentSession?.user.id;

  // ── Watch streams ───────────────────────────────────────────────────────

  /// Fires whenever any row in `dives` changes (local writes or
  /// PowerSync-driven updates from the cloud). Emits an initial event on
  /// subscription.
  Stream<void> watchChanges() =>
      _ps.watch('SELECT 1 FROM dives LIMIT 1').map((_) {});

  // ── Import ─────────────────────────────────────────────────────────────

  /// Imports a downloaded dive, in this order:
  ///
  /// 1. The dive's id is already stored: refresh it in place when
  ///    [refreshEnginesAgree], [refreshMayWrite] and [isUsableParse] allow
  ///    ([ImportOutcome.refreshed]), [ImportOutcome.rejected] when only the
  ///    parse is unusable, otherwise [ImportOutcome.unchanged].
  /// 2. Else, with [matchSubsurfaceCopies], look for the same dive under
  ///    another id (a Subsurface Cloud copy, possibly refreshed before). One
  ///    match is handled as step 1 under the match's id; several are not
  ///    replaced: the dive is stored as new and flagged with their ids
  ///    ([ImportOutcome.insertedFlagged]).
  /// 3. Else store a new dive ([ImportOutcome.inserted]).
  ///
  /// Whenever the dive is stored or kept, the raw blob is written under the
  /// stored id, except on an engine mismatch ([refreshEnginesAgree] false),
  /// where nothing is written, raw blob included. The blob is a local Drift
  /// write that cannot join the PowerSync transaction; if it throws,
  /// `DiveImportMarks.rawBlobMissing` is set and the outcome is returned
  /// anyway. A later successful write clears the flag.
  ///
  /// Dedup runs against PowerSync, so a dive imported on another device and
  /// synced down counts as stored ("import once").
  ///
  /// [annotation], when given, is written in the same transaction as the new
  /// dive (principle 8), so a crash or a failing annotation can't leave a
  /// stored dive without it. It is used only when a new dive is inserted; a
  /// stored dive keeps its annotation untouched.
  Future<ImportOutcome> importDive({
    required ConvertedDive converted,
    required Uint8List rawBlob,
    required int parserVersion,
    bool matchSubsurfaceCopies = true,
    core.DiveAnnotation? annotation,
  }) async {
    final dive = converted.dive;

    // A Subsurface copy (-1) or an empty blob must never replace a stored
    // raw blob, nor touch the rawBlobMissing mark.
    final blobWritable =
        parserVersion != kSubsurfaceImportedParserVersion && rawBlob.isNotEmpty;
    Future<void> keepBlob(String id) async {
      if (blobWritable) await _storeRawBlob(id, rawBlob);
    }

    final sameId = await _storedKey(dive.id);
    if (sameId != null) {
      final outcome = await _refreshStored(sameId, converted, parserVersion,
          fromDownload: true);
      if (outcome == null) return ImportOutcome.unchanged;
      if (_enginesAgree(sameId, converted)) await keepBlob(sameId.id);
      return outcome;
    }

    String? candidatesJson;
    if (matchSubsurfaceCopies) {
      final matches = await _sameDiveCandidates(converted);
      // A row that already passed the dive-number check (a download, or a
      // refreshed copy) is decisive, even with unrefreshed copies in the
      // window; this is the rule alreadyDownloadedAmong uses.
      final decisive = matches.where((m) => m.parserVersion >= 0).toList();
      final chosen = decisive.length == 1
          ? decisive.single
          : (decisive.isEmpty && matches.length == 1 ? matches.single : null);
      if (chosen != null) {
        final outcome = await _refreshStored(chosen, converted, parserVersion,
            fromDownload: true);
        if (outcome == null) return ImportOutcome.unchanged;
        if (_enginesAgree(chosen, converted)) await keepBlob(chosen.id);
        return outcome;
      }
      if (matches.isNotEmpty) {
        candidatesJson = jsonEncode([for (final m in matches) m.id]);
      }
    }

    await _insertDive(converted, parserVersion, candidatesJson, annotation);
    await keepBlob(dive.id);
    return candidatesJson == null
        ? ImportOutcome.inserted
        : ImportOutcome.insertedFlagged;
  }

  /// Step 1 for an id that is already stored: refresh from [converted] when
  /// the version rule allows. It takes neither the download's serial nor its
  /// dive number, and writes no raw blob (the caller re-parsed one it already
  /// has). A missing dive is [ImportOutcome.unchanged].
  Future<ImportOutcome> refreshFromRawBlob({
    required String diveId,
    required ConvertedDive converted,
    required int parserVersion,
  }) async {
    final stored = await _storedKey(diveId);
    if (stored == null) return ImportOutcome.unchanged;
    return await _refreshStored(stored, converted, parserVersion,
            fromDownload: false) ??
        ImportOutcome.unchanged;
  }

  /// Re-reads a stored Subsurface copy from its Subsurface recording.
  ///
  /// Only a dive stored under [converted]'s own id with parser version -1
  /// is touched: a dive from a dive computer download (version 0 or more)
  /// is never replaced by Subsurface. The copy's samples and dive fields are
  /// rewritten when they differ ([ImportOutcome.refreshed]); start time,
  /// annotation and every layered row stay as they are. This is how a
  /// mapper fix or a repaired recording reaches dives imported before it.
  Future<ImportOutcome> refreshSubsurfaceCopy(ConvertedDive converted) async {
    final id = converted.dive.id;
    final stored = await _storedKey(id);
    if (stored == null ||
        stored.parserVersion != kSubsurfaceImportedParserVersion) {
      return ImportOutcome.unchanged;
    }
    if (!isUsableParse(converted)) return ImportOutcome.rejected;
    if (await _copyMatches(id, converted)) return ImportOutcome.unchanged;
    final wrote = await _writeRefresh(
        id, converted, kSubsurfaceImportedParserVersion,
        fromDownload: false);
    return wrote ? ImportOutcome.refreshed : ImportOutcome.unchanged;
  }

  /// Whether the stored copy [id] already holds what [converted] would
  /// write, so an unchanged recording causes no write and no sync traffic.
  Future<bool> _copyMatches(String id, ConvertedDive converted) async {
    final samples = await _ps.getOptional(
        'SELECT ${_sampleColumns.join(', ')} FROM dive_samples WHERE id = ?',
        [id]);
    if (samples == null) return false;
    final encoded = _encodedSamples(converted);
    for (var i = 0; i < _sampleColumns.length; i++) {
      if (samples[_sampleColumns[i]] != encoded[i]) return false;
    }
    final dive = converted.dive;
    final row = await _ps.getOptional(
        'SELECT duration_seconds, max_depth_mm, gf_low, gf_high, '
        'gas_mixes_json, sample_interval_ms FROM dives WHERE id = ?',
        [id]);
    if (row == null) return false;
    return row['duration_seconds'] == dive.duration.inSeconds &&
        row['max_depth_mm'] == (dive.maxDepthMeters * 1000).round() &&
        row['gf_low'] == dive.gfLow &&
        row['gf_high'] == dive.gfHigh &&
        row['sample_interval_ms'] == dive.sampleIntervalMs &&
        row['gas_mixes_json'] ==
            jsonEncode(dive.gasMixes.map((g) => g.toJson()).toList());
  }

  Future<void> _insertDive(ConvertedDive converted, int parserVersion,
      String? matchCandidatesJson, core.DiveAnnotation? annotation) async {
    final dive = converted.dive;
    final gasMixesJson =
        jsonEncode(dive.gasMixes.map((g) => g.toJson()).toList());
    final tanksJson = dive.tanks.isEmpty
        ? null
        : jsonEncode(dive.tanks.map((t) => t.toJson()).toList());
    // Per-cell calibration factors. Empty list (OC dives) → null so the
    // mapper / chart fallback (0.021) is used uniformly with legacy rows.
    final sensorCalibrationJson = dive.sensorCalibration.isEmpty
        ? null
        : jsonEncode(dive.sensorCalibration);

    final nowSeconds = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final nowMs = DateTime.now().millisecondsSinceEpoch;

    await _ps.writeTransaction((tx) async {
      await tx.execute(
        'INSERT INTO dives '
        '(id, owner_id, dc_serial, dc_dive_number, start_time, end_time, '
        'utc_offset_minutes, duration_seconds, max_depth_mm, dive_mode, '
        'deco_model, gf_low, gf_high, atmospheric_pressure_mbar, '
        'water_density, log_version, dc_model, dc_firmware, '
        'dc_vendor, dc_product, dc_family, dc_model_code, dc_fingerprint, '
        'sample_interval_ms, gas_mixes_json, tanks_json, '
        'sensor_calibration_json, '
        'configured_stack_seconds, stack_remaining_at_start_seconds, '
        'stack_remaining_at_end_seconds, parser_version, imported_at, '
        'subsurface_uploaded_at, deleted_at, match_candidates_json, version, '
        'sync_status) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, '
        '?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
        [
          dive.id,
          _ownerId,
          dive.dcSerial,
          dive.dcDiveNumber,
          dive.startTime.millisecondsSinceEpoch ~/ 1000,
          dive.endTime.millisecondsSinceEpoch ~/ 1000,
          dive.utcOffsetMinutes,
          dive.duration.inSeconds,
          (dive.maxDepthMeters * 1000).round(),
          dive.diveMode.value,
          dive.decoModel.value,
          dive.gfLow,
          dive.gfHigh,
          dive.atmosphericPressureMbar,
          dive.waterDensityKgM3,
          dive.logVersion,
          dive.dcModel.index,
          null, // dc_firmware (not yet captured by the converter)
          dive.dcVendor,
          dive.dcProduct,
          dive.dcFamily,
          dive.dcModelCode,
          dive.dcFingerprint,
          dive.sampleIntervalMs,
          gasMixesJson,
          tanksJson,
          sensorCalibrationJson,
          dive.configuredStackSeconds,
          dive.stackRemainingAtStartSeconds,
          dive.stackRemainingAtEndSeconds,
          parserVersion,
          nowSeconds,
          null, // subsurface_uploaded_at
          null, // deleted_at
          matchCandidatesJson,
          1,
          0,
        ],
      );
      await tx.execute(
        'INSERT INTO dive_samples '
        '(id, owner_id, sample_count, depth_blob, temperature_blob, '
        'ppo2_blob, cell_mv0_blob, cell_mv1_blob, cell_mv2_blob, '
        'setpoint_blob, cns_blob, deco_depth_blob, deco_time_blob, tts_blob, '
        'gas_mix_idx_blob, status_blob, tank_pressures_blob, '
        'cell_ppo2_blob, events_blob, parser_version, dc_family, '
        'created_at, updated_at, version, sync_status) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, '
        '?, ?, ?, ?, ?)',
        [
          dive.id, // PowerSync's implicit `id` PK doubles as dive_id here.
          _ownerId,
          ..._encodedSamples(converted),
          parserVersion,
          dive.dcFamily,
          nowMs,
          nowMs,
          1,
          0,
        ],
      );
      if (annotation != null) {
        await writeDiveAnnotation(tx, annotation, _ownerId);
      }
    });
  }

  // ── Queries ────────────────────────────────────────────────────────────

  /// Check if a dive exists by ID. Includes soft-deleted rows so that
  /// re-importing a soft-deleted dive is still treated as a duplicate
  /// (avoids accidental resurrection via the DC).
  Future<bool> diveExists(String diveId) async {
    final row = await _ps.getOptional(
      'SELECT id FROM dives WHERE id = ?',
      [diveId],
    );
    return row != null;
  }

  /// Returns the subset of [ids] that already exist in the local PowerSync
  /// store. Used by the import flow to hide already-imported dives from the
  /// manifest checklist in one query instead of N round-trips.
  Future<Set<String>> existingDiveIdsAmong(List<String> ids) async {
    if (ids.isEmpty) return const <String>{};
    final placeholders = List.filled(ids.length, '?').join(',');
    final rows = await _ps.getAll(
      'SELECT id FROM dives WHERE id IN ($placeholders)',
      ids,
    );
    return rows.map((r) => r['id'] as String).toSet();
  }

  /// The PowerSync side of the background re-parse's candidate query:
  /// Shearwater dives (`dc_family IS NULL`, Subsurface copies at -1 included)
  /// below [belowVersion] that are not deleted. Whether a dive has a local raw
  /// blob, or a recorded failure, is Drift's to say; the reparser intersects.
  Future<List<({String id, int? dcModel, int? dcSerial, int? dcDiveNumber})>>
      reparseCandidates(int belowVersion) async {
    final rows = await _ps.getAll(
      'SELECT id, dc_model, dc_serial, dc_dive_number FROM dives '
      'WHERE dc_family IS NULL AND parser_version < ? AND deleted_at IS NULL '
      'ORDER BY start_time DESC',
      [belowVersion],
    );
    return [
      for (final r in rows)
        (
          id: r['id'] as String,
          dcModel: r['dc_model'] as int?,
          dcSerial: r['dc_serial'] as int?,
          dcDiveNumber: r['dc_dive_number'] as int?,
        ),
    ];
  }

  /// The PowerSync side of the FIT background re-parse's candidate query: FIT
  /// dives (`dc_family = -1`) below [belowVersion] that are not deleted,
  /// newest first. Whether a dive has a local raw blob, or a recorded
  /// failure, is Drift's to say; the reparser intersects.
  Future<List<({String id, String? dcFingerprint})>> fitReparseCandidates(
      int belowVersion) async {
    final rows = await _ps.getAll(
      'SELECT id, dc_fingerprint FROM dives '
      'WHERE dc_family = ? AND parser_version < ? AND deleted_at IS NULL '
      'ORDER BY start_time DESC',
      [kFitDcFamily, belowVersion],
    );
    return [
      for (final r in rows)
        (id: r['id'] as String, dcFingerprint: r['dc_fingerprint'] as String?),
    ];
  }

  /// The first live dive (earliest start) whose `[start_time, end_time]`
  /// overlaps `[startSeconds, endSeconds]` and that was recorded by another
  /// computer than ([vendor], [serial]), or null. A span that only touches a
  /// dive at one end does not overlap it. The brand of a stored row is its
  /// [effectiveVendor]; an unknown one (a pre-brand Subsurface copy) matches
  /// any brand, and serials compare through [subsurfaceSerialForms], exactly
  /// as [findSameDive] does, so a row the import would refresh is not
  /// reported as another computer's.
  ///
  /// `label` is the dive's product name, else the Shearwater model name of
  /// its `dc_model`, else its brand.
  Future<({String id, String label})?> overlappingDiveFromOtherComputer({
    required int startSeconds,
    required int endSeconds,
    required String vendor,
    required int serial,
  }) async {
    final rows = await _ps.getAll(
      'SELECT id, dc_vendor, dc_product, dc_model, dc_serial, parser_version '
      'FROM dives WHERE deleted_at IS NULL '
      'AND start_time < ? AND end_time > ? ORDER BY start_time, id',
      [endSeconds, startSeconds],
    );
    final serials = subsurfaceSerialForms(vendor, serial);
    for (final r in rows) {
      final v = effectiveVendor(
          r['dc_vendor'] as String?, (r['parser_version'] as num).toInt());
      // The import's same-dive rule: an unknown brand (a pre-brand copy)
      // matches any brand, so it is the same computer when the serial fits.
      if ((v ?? vendor) == vendor &&
          serials.contains((r['dc_serial'] as num).toInt())) {
        continue;
      }
      final product = r['dc_product'] as String?;
      final model = (r['dc_model'] as num?)?.toInt();
      final modelName = model != null &&
              model >= 0 &&
              model < ShearwaterModel.values.length
          ? shearwaterProductName(ShearwaterModel.values[model])
          : null;
      return (
        id: r['id'] as String,
        label: product != null && product.isNotEmpty
            ? product
            : (modelName ?? v ?? kShearwaterVendor),
      );
    }
    return null;
  }

  /// Every stored dive's matching columns, soft-deleted rows included.
  Future<List<StoredDiveKey>> storedDiveKeys() async {
    final rows = await _ps.getAll(_storedKeySelect);
    return [for (final r in rows) StoredDiveKey.fromRow(r)];
  }

  /// The listing ids to hide from "new dives" in a download manifest: the id
  /// is stored, or exactly one stored dive with `parser_version >= 0` is the
  /// same dive (a Subsurface copy refreshed by an earlier download). Ids whose
  /// stored dive is marked `rawBlobMissing` are left out, so the next download
  /// stores the raw blob again. [fingerprints] maps a listing's id to its
  /// libdivecomputer fingerprint (lower-case hex) where it has one.
  Future<Set<String>> alreadyDownloadedAmong(
    List<({String diveId, int startTimeSeconds, int diveNumber})> listings, {
    required String vendor,
    required int serial,
    Map<String, String> fingerprints = const {},
  }) async {
    if (listings.isEmpty) return const <String>{};
    final stored = await storedDiveKeys();
    final storedIds = {for (final k in stored) k.id};
    final missing = (await (_drift.select(_drift.diveImportMarks)
              ..where((t) => t.rawBlobMissing.equals(true)))
            .get())
        .map((m) => m.diveId)
        .toSet();
    final hidden = <String>{};
    for (final l in listings) {
      if (storedIds.contains(l.diveId)) {
        if (!missing.contains(l.diveId)) hidden.add(l.diveId);
        continue;
      }
      final matches = findSameDive(
        vendor: vendor,
        serial: serial,
        startTimeSeconds: l.startTimeSeconds,
        diveNumber: l.diveNumber,
        fingerprint: fingerprints[l.diveId],
        excludeId: l.diveId,
        stored: stored,
      ).where((k) => k.parserVersion >= 0).toList();
      if (matches.length == 1 && !missing.contains(matches.single.id)) {
        hidden.add(l.diveId);
      }
    }
    return hidden;
  }

  /// The ids of the live dives in merge group [groupId].
  Future<List<String>> mergeGroupMemberIds(String groupId) async {
    final rows = await _ps.getAll(
        'SELECT id FROM dive_merge_links '
        'WHERE group_id = ? AND deleted_at IS NULL',
        [groupId]);
    return [for (final r in rows) r['id'] as String];
  }

  /// The ids a flagged dive was imported alongside (see
  /// [ImportOutcome.insertedFlagged]); empty when it has none.
  Future<List<String>> matchCandidates(String diveId) async {
    final row = await _ps.getOptional(
        'SELECT match_candidates_json FROM dives WHERE id = ?', [diveId]);
    final json = row?['match_candidates_json'] as String?;
    if (json == null) return const [];
    try {
      return [for (final id in jsonDecode(json) as List) id as String];
    } catch (_) {
      return const [];
    }
  }

  /// Get all live dives ordered by start time descending (most recent
  /// first). Excludes soft-deleted rows.
  Future<List<Dive>> getAllDives() async {
    final rows = await _ps.getAll(
      'SELECT * FROM dives WHERE deleted_at IS NULL '
      'ORDER BY start_time DESC',
    );
    return rows.map(rowToDive).toList();
  }

  /// Get a single dive by ID, or `null` if not found. Returns soft-deleted
  /// rows too — the undo path needs them.
  Future<Dive?> getDive(String id) async {
    final row = await _ps.getOptional('SELECT * FROM dives WHERE id = ?', [id]);
    return row == null ? null : rowToDive(row);
  }

  /// Soft-deletes a dive. Row stays in PowerSync (so undo works and it
  /// syncs to other devices); list queries filter it out.
  ///
  /// The dive's `dive_bailout_carry` rows are cascade-soft-deleted in the same
  /// transaction. Without this they'd be left referencing a hidden/absent dive
  /// — a dangling `dive_id` that, if the dives row ever vanishes (re-import
  /// re-hash, "Reset Everything"), becomes an orphan whose CRUD op wedges the
  /// sync upload queue forever (the case [CcrloggerBackendConnector] now has to
  /// drop). Cascading here stops the orphan forming in the first place.
  ///
  /// The dive's `dive_attachments` rows are cascade-soft-deleted the same way
  /// (#198). A live attachment under a hidden dive can't be reached in the UI
  /// any more, yet its R2 object keeps counting against the account's upload
  /// limit; once soft-deleted, `AttachmentPurger` frees it after 24 h like any
  /// other deleted attachment. Attachments always hang off a real dive id
  /// (a merged dive's media are anchored to its earliest member), so a merged
  /// dive is covered by deleting each of its members.
  Future<void> softDeleteDive(String id) async {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    await _ps.writeTransaction((tx) async {
      final existing = await tx.getOptional(
          'SELECT version FROM dives WHERE id = ?', [id]);
      if (existing == null) return;
      final newVersion = (existing['version'] as int? ?? 0) + 1;
      await tx.execute(
        'UPDATE dives SET owner_id = COALESCE(owner_id, ?), deleted_at = ?, version = ? WHERE id = ?',
        [_ownerId, nowMs, newVersion, id],
      );
      // Stamp the children with the SAME deleted_at as the dive so restoreDive
      // can revive exactly the rows that went down with it (and not ones the
      // user had removed independently beforehand).
      await tx.execute(
        'UPDATE dive_bailout_carry '
        'SET owner_id = COALESCE(owner_id, ?), deleted_at = ?, updated_at = ?, '
        '    version = COALESCE(version, 0) + 1 '
        'WHERE dive_id = ? AND deleted_at IS NULL',
        [_ownerId, nowMs, nowMs, id],
      );
      await tx.execute(
        'UPDATE dive_attachments '
        'SET owner_id = COALESCE(owner_id, ?), deleted_at = ?, updated_at = ?, '
        '    version = COALESCE(version, 0) + 1 '
        "WHERE parent_kind = 'dive' AND parent_id = ? AND deleted_at IS NULL",
        [_ownerId, nowMs, nowMs, id],
      );
    });
  }

  /// Clears the soft-delete flag — paired with the SnackBar UNDO action.
  /// Cascade-restores the `dive_bailout_carry` rows that were soft-deleted
  /// together with the dive (matched by the dive's deleted_at instant), so undo
  /// puts the dive back exactly as it was — without reviving a bailout cylinder
  /// the user had removed before deleting the dive.
  ///
  /// The dive's `dive_attachments` are restored by the same deleted_at match.
  /// An attachment the user deleted on its own beforehand keeps its earlier
  /// timestamp and stays deleted; so does one the purge sweep already purged
  /// (`upload_state = 3`): its R2 object is gone.
  Future<void> restoreDive(String id) async {
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    await _ps.writeTransaction((tx) async {
      final existing = await tx.getOptional(
          'SELECT version, deleted_at FROM dives WHERE id = ?', [id]);
      if (existing == null) return;
      final deletedAt = existing['deleted_at'] as int?;
      final newVersion = (existing['version'] as int? ?? 0) + 1;
      await tx.execute(
        'UPDATE dives SET owner_id = COALESCE(owner_id, ?), deleted_at = NULL, version = ? WHERE id = ?',
        [_ownerId, newVersion, id],
      );
      if (deletedAt != null) {
        await tx.execute(
          'UPDATE dive_bailout_carry '
          'SET owner_id = COALESCE(owner_id, ?), deleted_at = NULL, updated_at = ?, '
          '    version = COALESCE(version, 0) + 1 '
          'WHERE dive_id = ? AND deleted_at = ?',
          [_ownerId, nowMs, id, deletedAt],
        );
        await tx.execute(
          'UPDATE dive_attachments '
          'SET owner_id = COALESCE(owner_id, ?), deleted_at = NULL, updated_at = ?, '
          '    version = COALESCE(version, 0) + 1 '
          "WHERE parent_kind = 'dive' AND parent_id = ? AND deleted_at = ? "
          'AND upload_state != ?',
          [_ownerId, nowMs, id, deletedAt, UploadState.purged.wire],
        );
      }
    });
  }

  /// Get the sample data for a dive. Returns `null` if the dive or its
  /// samples don't exist locally yet (e.g. another device imported it
  /// and PowerSync hasn't pulled the samples row yet).
  Future<SampleSet?> getSamples(String diveId) async {
    final samplesRow = await _ps.getOptional(
        'SELECT * FROM dive_samples WHERE id = ?', [diveId]);
    if (samplesRow == null) return null;
    final diveRow = await _ps.getOptional(
        'SELECT sample_interval_ms FROM dives WHERE id = ?', [diveId]);
    final intervalMs = (diveRow?['sample_interval_ms'] as int?) ?? 10000;

    final tankPressuresB64 = samplesRow['tank_pressures_blob'] as String?;
    // NULL whenever the dive has no per-cell ppO2: every Shearwater dive,
    // and rows written by older builds. A damaged value reads the same way.
    final cellPpo2B64 = samplesRow['cell_ppo2_blob'] as String?;
    Uint8List? cellPpo2Bytes;
    if (cellPpo2B64 != null) {
      try {
        cellPpo2Bytes = base64Decode(cellPpo2B64);
      } on FormatException {
        cellPpo2Bytes = null;
      }
    }

    Map<String, Uint8List> blobsWith(Uint8List? cellBytes) => {
        'depth': base64Decode(samplesRow['depth_blob'] as String),
        'temperature': base64Decode(samplesRow['temperature_blob'] as String),
        'ppo2': base64Decode(samplesRow['ppo2_blob'] as String),
        'cellMv0': base64Decode(samplesRow['cell_mv0_blob'] as String),
        'cellMv1': base64Decode(samplesRow['cell_mv1_blob'] as String),
        'cellMv2': base64Decode(samplesRow['cell_mv2_blob'] as String),
        'setpoint': base64Decode(samplesRow['setpoint_blob'] as String),
        'cns': base64Decode(samplesRow['cns_blob'] as String),
        'decoDepth': base64Decode(samplesRow['deco_depth_blob'] as String),
        'decoTime': base64Decode(samplesRow['deco_time_blob'] as String),
        'tts': base64Decode(samplesRow['tts_blob'] as String),
        'gasMixIdx': base64Decode(samplesRow['gas_mix_idx_blob'] as String),
        'status': base64Decode(samplesRow['status_blob'] as String),
        if (tankPressuresB64 != null)
          'tankPressures': base64Decode(tankPressuresB64),
        'cellPpo2': ?cellBytes,
      };

    final sampleCount = samplesRow['sample_count'] as int;
    try {
      return SampleCodec.decode(
        blobs: blobsWith(cellPpo2Bytes),
        diveId: diveId,
        sampleCount: sampleCount,
        sampleIntervalMs: intervalMs,
      );
    } catch (_) {
      // Only the optional cell column may be damaged; without it a failure
      // is a real one and the call below rethrows it.
      if (cellPpo2Bytes == null) rethrow;
      return SampleCodec.decode(
        blobs: blobsWith(null),
        diveId: diveId,
        sampleCount: sampleCount,
        sampleIntervalMs: intervalMs,
      );
    }
  }

  /// Decoded events for a dive. Empty when the dive has no samples row, no
  /// events blob (rows from older builds, or a dive without events), or a
  /// blob in a format this build can't read.
  Future<List<DiveEvent>> getEvents(String diveId) async {
    final row = await _ps.getOptional(
        'SELECT events_blob FROM dive_samples WHERE id = ?', [diveId]);
    final b64 = row?['events_blob'] as String?;
    if (b64 == null) return const [];
    try {
      return EventCodec.decode(base64Decode(b64));
    } on FormatException {
      return const [];
    }
  }

  /// Get the raw binary blob for a dive (for re-parsing). Returns
  /// `null` when the device didn't import this dive — e.g. it arrived
  /// via cloud sync from another device. That's expected; raw blobs
  /// are intentionally device-local.
  Future<Uint8List?> getRawBlob(String diveId) async {
    final row = await (_drift.select(_drift.diveRawBlobs)
          ..where((t) => t.diveId.equals(diveId)))
        .getSingleOrNull();
    return row?.rawBlob;
  }

  /// Dives that haven't been exported to a Subsurface XML file yet,
  /// ordered by start time ascending. Excludes soft-deleted rows.
  Future<List<Dive>> getPendingSubsurfaceUploads() async {
    final rows = await _ps.getAll(
      'SELECT * FROM dives '
      'WHERE subsurface_uploaded_at IS NULL AND deleted_at IS NULL '
      'ORDER BY start_time ASC',
    );
    return rows.map(rowToDive).toList();
  }

  /// Latest `subsurface_uploaded_at` (epoch seconds) across all live
  /// dives, or `null` if no dive has ever been pushed to Subsurface.
  /// Used by the Subsurface-sync settings card to render "Last synced".
  Future<int?> lastSubsurfaceUploadedAt() async {
    final row = await _ps.getOptional(
      'SELECT MAX(subsurface_uploaded_at) AS last FROM dives '
      'WHERE deleted_at IS NULL',
    );
    return row?['last'] as int?;
  }

  /// Stamps `subsurface_uploaded_at` on the given dives.
  Future<void> markSubsurfaceUploaded(
      Iterable<String> diveIds, int whenSeconds) async {
    final ids = diveIds.toList(growable: false);
    if (ids.isEmpty) return;
    await _ps.writeTransaction((tx) async {
      for (final id in ids) {
        final existing = await tx.getOptional(
            'SELECT version FROM dives WHERE id = ?', [id]);
        if (existing == null) continue;
        final newVersion = (existing['version'] as int? ?? 0) + 1;
        await tx.execute(
          'UPDATE dives SET owner_id = COALESCE(owner_id, ?), subsurface_uploaded_at = ?, '
          'version = ? WHERE id = ?',
          [_ownerId, whenSeconds, newVersion, id],
        );
      }
    });
  }

  // ── Mapping ────────────────────────────────────────────────────────────

  /// Builds a Drift `Dive` row from a PowerSync result map. The legacy
  /// `rawBlob` field on the Drift class is filled with empty bytes —
  /// callers that need actual raw bytes use [getRawBlob].
  ///
  /// Public + static so other DAOs reading the PowerSync `dives` table
  /// (e.g. [EquipmentDao.recentImportsForComputer]) can reuse the mapping.
  static Dive rowToDive(Map<String, dynamic> r) => Dive(
        id: r['id'] as String,
        dcSerial: r['dc_serial'] as int,
        dcDiveNumber: r['dc_dive_number'] as int,
        startTime: r['start_time'] as int,
        endTime: r['end_time'] as int,
        utcOffsetMinutes: r['utc_offset_minutes'] as int?,
        durationSeconds: r['duration_seconds'] as int,
        maxDepthMm: r['max_depth_mm'] as int,
        diveMode: r['dive_mode'] as int,
        decoModel: r['deco_model'] as int,
        gfLow: r['gf_low'] as int?,
        gfHigh: r['gf_high'] as int?,
        atmosphericPressureMbar: r['atmospheric_pressure_mbar'] as int,
        waterDensity: r['water_density'] as int,
        logVersion: r['log_version'] as int,
        dcModel: r['dc_model'] as int,
        dcFirmware: r['dc_firmware'] as int?,
        dcVendor: r['dc_vendor'] as String?,
        dcProduct: r['dc_product'] as String?,
        dcFamily: r['dc_family'] as int?,
        dcModelCode: r['dc_model_code'] as int?,
        dcFingerprint: r['dc_fingerprint'] as String?,
        matchCandidatesJson: r['match_candidates_json'] as String?,
        sampleIntervalMs: r['sample_interval_ms'] as int,
        gasMixesJson: r['gas_mixes_json'] as String,
        tanksJson: r['tanks_json'] as String?,
        sensorCalibrationJson: r['sensor_calibration_json'] as String?,
        configuredStackSeconds: r['configured_stack_seconds'] as int?,
        stackRemainingAtStartSeconds:
            r['stack_remaining_at_start_seconds'] as int?,
        stackRemainingAtEndSeconds:
            r['stack_remaining_at_end_seconds'] as int?,
        rawBlob: Uint8List(0),
        parserVersion: r['parser_version'] as int,
        importedAt: r['imported_at'] as int,
        subsurfaceUploadedAt: r['subsurface_uploaded_at'] as int?,
        deletedAt: r['deleted_at'] as int?,
      );
}
