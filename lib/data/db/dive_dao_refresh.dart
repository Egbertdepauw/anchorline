part of 'dive_dao.dart';

/// The `dives` columns [StoredDiveKey.fromRow] reads.
const _storedKeySelect = 'SELECT id, dc_vendor, dc_serial, dc_dive_number, '
    'start_time, parser_version, dc_family, dc_fingerprint FROM dives';

/// One `dives` column a refresh writes: [sql] is the new value as an SQL
/// expression over the stored row, with one placeholder that takes [value].
typedef _RefreshedField = ({String column, String sql, Object? value});

/// The imported `dives` fields a refresh replaces, from [dive]. With
/// [fromDownload], also the ones only a download may set.
///
/// Both the write ([_DiveDaoRefresh._writeRefresh]) and the check whether
/// there is anything to write ([DiveDao._copyMatches]) use this one list, so
/// a field can't be written but left out of the check (#453). What happens to
/// each column is set in [diveColumns].
List<_RefreshedField> _refreshedDiveFields(model.Dive dive,
    {required bool fromDownload}) {
  final fields = <_RefreshedField>[];
  for (final c in diveColumns) {
    void add(String sql, Object? value) =>
        fields.add((column: c.name, sql: sql, value: value));
    final keepIfNull = 'COALESCE(?, ${c.name})';
    switch (c.refresh) {
      case DiveRefresh.keep:
        break;
      case DiveRefresh.replace:
        add('?', c.imported(dive));
      case DiveRefresh.keepIfNull:
        add(keepIfNull, c.imported(dive));
      case DiveRefresh.fromStoredStart:
        add(
            '(start_time + ?)',
            (dive.endTime.millisecondsSinceEpoch -
                    dive.startTime.millisecondsSinceEpoch) ~/
                1000);
      case DiveRefresh.downloadOnly:
        if (fromDownload) add('?', c.imported(dive));
      case DiveRefresh.downloadOnlyKeepIfNull:
        if (fromDownload) add(keepIfNull, c.imported(dive));
    }
  }
  return fields;
}

/// Refresh and matching internals of [DiveDao.importDive] (spec section 7a).
extension _DiveDaoRefresh on DiveDao {
  Future<StoredDiveKey?> _storedKey(String id) async {
    final row = await _ps.getOptional('$_storedKeySelect WHERE id = ?', [id]);
    return row == null ? null : StoredDiveKey.fromRow(row);
  }

  /// Stored dives that are the same dive as the incoming download [c].
  Future<List<StoredDiveKey>> _sameDiveCandidates(ConvertedDive c) async {
    final t = c.dive.startTime.millisecondsSinceEpoch ~/ 1000;
    final rows = await _ps.getAll(
      '$_storedKeySelect WHERE start_time BETWEEN ? AND ?',
      [t - kSameDiveWindowSeconds, t + kSameDiveWindowSeconds],
    );
    return findSameDive(
      vendor: c.dive.dcVendor ?? kShearwaterVendor,
      serial: c.dive.dcSerial,
      diveNumber: c.dive.dcDiveNumber,
      fingerprint: c.dive.dcFingerprint,
      startTimeSeconds: t,
      excludeId: c.dive.id,
      stored: [for (final r in rows) StoredDiveKey.fromRow(r)],
    );
  }

  /// Whether [converted] may touch [stored] at all (see
  /// [refreshEnginesAgree]); when it may not, not even the raw blob is written.
  bool _enginesAgree(StoredDiveKey stored, ConvertedDive converted) =>
      refreshEnginesAgree(
        storedVersion: stored.parserVersion,
        storedFamily: stored.dcFamily,
        incomingFamily: converted.dive.dcFamily,
      );

  /// Step 1 of the import order for [stored]: the version rule decides.
  /// Null when the dive vanished before the write (nothing was written).
  Future<ImportOutcome?> _refreshStored(
    StoredDiveKey stored,
    ConvertedDive converted,
    int parserVersion, {
    required bool fromDownload,
  }) async {
    // A Subsurface copy (-1) never replaces anything, not even another copy.
    final mayWrite = parserVersion != kSubsurfaceImportedParserVersion &&
        _enginesAgree(stored, converted) &&
        refreshMayWrite(
          storedVersion: stored.parserVersion,
          storedFamily: stored.dcFamily,
          incomingVersion: parserVersion,
          incomingFamily: converted.dive.dcFamily,
        );
    if (!mayWrite) return ImportOutcome.unchanged;
    if (!isUsableParse(converted)) return ImportOutcome.rejected;
    final wrote = await _writeRefresh(stored.id, converted, parserVersion,
        fromDownload: fromDownload);
    return wrote ? ImportOutcome.refreshed : null;
  }

  /// Replaces the imported data of [diveId] in one PowerSync transaction.
  ///
  /// Never touches `id`, `imported_at`, `deleted_at`,
  /// `subsurface_uploaded_at` or `match_candidates_json`.
  ///
  /// `start_time` is never changed either: the Subsurface writer finds a
  /// pushed dive on Subsurface Cloud by its serial and start time
  /// (`matchRemoteDives`). A start that differs is only matched within
  /// `kSameDiveWindowSeconds`, and not with serial 0 or a different or
  /// missing vendor on Subsurface's side, so moving it could push the dive
  /// again as a new Dive-NNN. `end_time` becomes the stored start plus the
  /// incoming dive's length.
  ///
  /// The Postgres triggers refuse a lowered `parser_version` and a
  /// same-version change to the sample blobs; the caller only gets here with
  /// a higher version, so neither fires.
  ///
  /// Returns false, having written nothing, when the dives row is gone.
  Future<bool> _writeRefresh(
    String diveId,
    ConvertedDive converted,
    int parserVersion, {
    required bool fromDownload,
  }) async {
    final dive = converted.dive;
    final fields = _refreshedDiveFields(dive, fromDownload: fromDownload);
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final samples = encodedSamples(converted);

    return await _ps.writeTransaction<bool>((tx) async {
      final old = await tx.getOptional(
          'SELECT gas_mixes_json FROM dives WHERE id = ?', [diveId]);
      // The dive vanished since the check: write nothing (no orphan samples).
      if (old == null) return false;
      final oldMixes = decodeStoredMixes(old['gas_mixes_json'] as String?);

      await tx.execute(
        'UPDATE dives SET '
        'owner_id = COALESCE(owner_id, ?), '
        '${fields.map((f) => '${f.column} = ${f.sql}').join(', ')}, '
        'parser_version = ?, '
        'version = COALESCE(version, 0) + 1 '
        'WHERE id = ?',
        [
          _ownerId,
          for (final f in fields) f.value,
          parserVersion,
          diveId,
        ],
      );

      final existingSamples = await tx
          .getOptional('SELECT id FROM dive_samples WHERE id = ?', [diveId]);
      if (existingSamples == null) {
        await insertRow(
          tx,
          'dive_samples',
          samplesRow(
            diveId: diveId,
            ownerId: _ownerId,
            content: samples,
            parserVersion: parserVersion,
            dcFamily: dive.dcFamily,
            nowMs: nowMs,
          ),
        );
      } else {
        await tx.execute(
          'UPDATE dive_samples SET owner_id = COALESCE(owner_id, ?), '
          '${samples.keys.map((c) => '$c = ?').join(', ')}, '
          'parser_version = ?, dc_family = ?, updated_at = ?, '
          'version = COALESCE(version, 0) + 1 WHERE id = ?',
          [
            _ownerId,
            ...samples.values,
            parserVersion,
            dive.dcFamily,
            nowMs,
            diveId,
          ],
        );
      }

      // The sync gate filters carry rows by dc_family; keep it in step.
      await tx.execute(
        'UPDATE dive_bailout_carry SET dc_family = ?, updated_at = ?, '
        'version = COALESCE(version, 0) + 1 '
        'WHERE dive_id = ? AND dc_family IS NOT ?',
        [dive.dcFamily, nowMs, diveId, dive.dcFamily],
      );
      // An unchanged own gas list means an unchanged merged list too, so no
      // cylinder row needs to move (and none is touched).
      if (!_sameGasList(oldMixes, dive.gasMixes)) {
        await _remapCylindersForRefreshTx(
            tx, diveId, oldMixes, dive.gasMixes, nowMs);
      }
      return true;
    });
  }

  /// Same O2, He and diluent flag, in the same order.
  static bool _sameGasList(List<DiveGasMix> a, List<DiveGasMix> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].oxygenPercent != b[i].oxygenPercent ||
          a[i].heliumPercent != b[i].heliumPercent ||
          a[i].isDiluent != b[i].isDiluent) {
        return false;
      }
    }
    return true;
  }

  /// Remaps the cylinder rows a refresh of [diveId] can affect. A merged
  /// dive's rows live under the group's annotations dive (its earliest
  /// member) and are keyed by the merged gas list, so they are remapped
  /// against the group's old and new merged lists; the refreshed dive's own
  /// rows, when it is another member, follow its own lists.
  Future<void> _remapCylindersForRefreshTx(
    dynamic tx,
    String diveId,
    List<DiveGasMix> oldMixes,
    List<DiveGasMix> newMixes,
    int nowMs,
  ) async {
    final link = await tx.getOptional(
        'SELECT group_id FROM dive_merge_links '
        'WHERE id = ? AND deleted_at IS NULL',
        [diveId]);
    if (link != null) {
      final rows = await tx.getAll(
        'SELECT d.id AS id, d.gas_mixes_json AS gas_mixes_json '
        'FROM dive_merge_links l JOIN dives d ON d.id = l.id '
        'WHERE l.group_id = ? AND l.deleted_at IS NULL '
        'AND d.deleted_at IS NULL '
        'ORDER BY d.start_time ASC, d.id ASC',
        [link['group_id']],
      );
      final ids = [for (final r in rows) r['id'] as String];
      // A group with one live member (the other is deleted) shows as a single
      // dive, keyed by its own raw gas list.
      if (ids.length >= 2 && ids.contains(diveId)) {
        // The dives row already holds the new list; the old one is [oldMixes].
        final others = [
          for (final r in rows) decodeStoredMixes(r['gas_mixes_json'] as String?),
        ];
        List<List<DiveGasMix>> listsWith(List<DiveGasMix> mine) => [
              for (var i = 0; i < ids.length; i++)
                ids[i] == diveId ? mine : others[i],
            ];
        final oldMerged = mergeGasMixLists(listsWith(oldMixes)).mixes;
        final newMerged = mergeGasMixLists(listsWith(newMixes)).mixes;
        await _remapDiveCylindersTx(tx, ids.first, oldMerged, newMerged, nowMs);
        if (ids.first == diveId) return;
      }
    }
    await _remapDiveCylindersTx(tx, diveId, oldMixes, newMixes, nowMs);
  }

  Future<void> _remapDiveCylindersTx(
    dynamic tx,
    String diveId,
    List<DiveGasMix> oldMixes,
    List<DiveGasMix> newMixes,
    int nowMs,
  ) =>
      remapDiveCylindersTx(
        tx,
        ownerId: _ownerId,
        diveId: diveId,
        oldMixes: oldMixes,
        newMixes: newMixes,
        nowMs: nowMs,
      );

  /// Writes the raw blob under [diveId]. If the local write throws, the dive
  /// is marked `rawBlobMissing` and the import still succeeds (spec section
  /// 6); a successful write clears the mark.
  Future<void> _storeRawBlob(String diveId, Uint8List rawBlob) async {
    try {
      await _drift.into(_drift.diveRawBlobs).insertOnConflictUpdate(
            DiveRawBlobsCompanion.insert(diveId: diveId, rawBlob: rawBlob),
          );
    } catch (e, st) {
      developer.log('raw blob write failed for $diveId',
          error: e, stackTrace: st);
      try {
        await _drift.into(_drift.diveImportMarks).insertOnConflictUpdate(
              DiveImportMarksCompanion(
                diveId: Value(diveId),
                rawBlobMissing: const Value(true),
              ),
            );
      } catch (e2, st2) {
        developer.log('raw-blob-missing mark failed for $diveId',
            error: e2, stackTrace: st2);
      }
      return;
    }
    try {
      await (_drift.update(_drift.diveImportMarks)
            ..where((t) => t.diveId.equals(diveId)))
          .write(const DiveImportMarksCompanion(
              rawBlobMissing: Value(false)));
    } catch (_) {
      // The blob is stored; a stale mark only re-lists the dive once.
    }
  }
}
