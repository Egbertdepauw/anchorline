import 'dart:convert';

import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;

import '../import/cylinder_remap.dart';

/// The gas list of a `gas_mixes_json` column; empty when it can't be read.
List<DiveGasMix> decodeStoredMixes(String? json) {
  if (json == null) return const [];
  try {
    return [
      for (final m in jsonDecode(json) as List)
        DiveGasMix.fromJson(Map<String, dynamic>.from(m as Map)),
    ];
  } catch (_) {
    return const [];
  }
}

/// Moves the live `dive_cylinders` rows of [diveId] to follow their gas mix
/// from [oldMixes] to [newMixes]. Ids are `'<dive_id>:<gas_mix_index>'`. A row
/// that moves is soft-deleted at its old id and written (or revived) at the
/// new one. [tx] is an open PowerSync write transaction.
///
/// With [collapseDuplicates], rows of the same mix that say the same thing
/// (one cylinder, or none) become one row first. A merge needs that, because
/// it folds duplicate mixes into one (#434).
Future<void> remapDiveCylindersTx(
  dynamic tx, {
  required String? ownerId,
  required String diveId,
  required List<DiveGasMix> oldMixes,
  required List<DiveGasMix> newMixes,
  required int nowMs,
  bool collapseDuplicates = false,
}) async {
  final rows = await tx.getAll(
    'SELECT gas_mix_index, cylinder_id FROM dive_cylinders '
    'WHERE dive_id = ? AND deleted_at IS NULL',
    [diveId],
  );
  if (rows.isEmpty) return;
  final oldRows = <int, String?>{
    for (final r in rows)
      (r['gas_mix_index'] as num).toInt(): r['cylinder_id'] as String?,
  };
  final newRows = remapCylinderRows(
    oldMixes: oldMixes,
    newMixes: newMixes,
    rowsByIndex:
        collapseDuplicates ? _collapse(oldMixes, oldRows) : oldRows,
  );

  for (final i in oldRows.keys) {
    if (newRows.containsKey(i)) continue;
    await tx.execute(
      'UPDATE dive_cylinders SET owner_id = COALESCE(owner_id, ?), '
      'deleted_at = ?, updated_at = ?, version = COALESCE(version, 0) + 1 '
      'WHERE id = ?',
      [ownerId, nowMs, nowMs, '$diveId:$i'],
    );
  }
  for (final e in newRows.entries) {
    if (oldRows.containsKey(e.key) && oldRows[e.key] == e.value) continue;
    // An empty row whose mix is gone says nothing worth keeping.
    if (e.key < 0 && e.value == null && !oldRows.containsKey(e.key)) {
      continue;
    }
    final id = '$diveId:${e.key}';
    final existing = await tx
        .getOptional('SELECT version FROM dive_cylinders WHERE id = ?', [id]);
    if (existing == null) {
      await tx.execute(
        'INSERT INTO dive_cylinders '
        '(id, owner_id, dive_id, gas_mix_index, cylinder_id, '
        'created_at, updated_at, deleted_at, version, sync_status) '
        'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
        [id, ownerId, diveId, e.key, e.value, nowMs, nowMs, null, 1, 0],
      );
    } else {
      await tx.execute(
        'UPDATE dive_cylinders SET owner_id = COALESCE(owner_id, ?), '
        'cylinder_id = ?, deleted_at = NULL, updated_at = ?, '
        'version = COALESCE(version, 0) + 1 WHERE id = ?',
        [ownerId, e.value, nowMs, id],
      );
    }
  }
}

/// Drops a row that another row of the same mix already covers: the same
/// cylinder, or no cylinder next to a row that has one.
Map<int, String?> _collapse(List<DiveGasMix> mixes, Map<int, String?> rows) {
  bool sameMix(int a, int b) =>
      mixes[a].oxygenPercent == mixes[b].oxygenPercent &&
      mixes[a].heliumPercent == mixes[b].heliumPercent &&
      mixes[a].isDiluent == mixes[b].isDiluent;
  final out = <int, String?>{};
  // Rows with a cylinder first, so an empty one never wins.
  final order = rows.keys.toList()
    ..sort((a, b) {
      final byCylinder =
          (rows[a] == null ? 1 : 0).compareTo(rows[b] == null ? 1 : 0);
      return byCylinder != 0 ? byCylinder : a.compareTo(b);
    });
  for (final i in order) {
    final inRange = i >= 0 && i < mixes.length;
    final covered = inRange &&
        out.keys.any((k) =>
            k >= 0 &&
            k < mixes.length &&
            sameMix(k, i) &&
            (rows[i] == null || rows[i] == rows[k]));
    if (!covered) out[i] = rows[i];
  }
  return out;
}
