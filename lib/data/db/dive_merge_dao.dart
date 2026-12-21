/// CRUD for dive merge groups, stored in the synced `dive_merge_links`
/// table. A dive belongs to at most one group (PK = dive id). Unmerge is a
/// soft delete so it syncs and is undoable.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:powersync/powersync.dart' show PowerSyncDatabase;
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;

import '../../sync/cloud/ccrlogger_backend_connector.dart' show SessionSource;
import '../../analysis/merge/merged_gas_mixes.dart';
import 'database.dart';
import 'dive_cylinder_remap.dart';

/// A single active dive->group link.
class MergeLink {
  final String diveId;
  final String groupId;
  const MergeLink({required this.diveId, required this.groupId});
}

/// Deterministic group id from the set of dive ids (order-independent), so
/// the same merge performed on two devices yields the same group id and
/// PowerSync reconciles cleanly.
String generateMergeGroupId(List<String> diveIds) {
  final sorted = [...diveIds]..sort();
  return sha256
      .convert(utf8.encode('merge:${sorted.join(":")}'))
      .toString()
      .substring(0, 32);
}

class DiveMergeDao {
  // ignore: unused_field
  final AppDatabase _drift; // reserved for future Drift-side queries (raw blobs)
  final PowerSyncDatabase _ps;
  final SessionSource _session;

  DiveMergeDao(this._drift, this._ps, this._session);

  String? get _ownerId => _session.currentSession?.user.id;

  /// Links [diveIds] into one group. Reactivates soft-deleted links.
  /// Returns the group id.
  Future<String> mergeDives(List<String> diveIds) async {
    if (diveIds.isEmpty) {
      throw ArgumentError('diveIds must not be empty');
    }
    final groupId = generateMergeGroupId(diveIds);
    final now = DateTime.now().millisecondsSinceEpoch;
    final placeholders = List.filled(diveIds.length, '?').join(',');
    await _ps.writeTransaction((tx) async {
      final affected = await _withGroupMembers(tx, diveIds);
      final before = await _mixLayouts(tx, affected);
      // Read existing rows INSIDE the transaction so a concurrent sync-down
      // can't slip a row in between the check and the write (which would make
      // the INSERT branch hit a primary-key conflict).
      final existingRows = await tx.getAll(
        'SELECT id FROM dive_merge_links WHERE id IN ($placeholders)',
        diveIds,
      );
      final existing = existingRows.map((r) => r['id'] as String).toSet();
      for (final diveId in diveIds) {
        if (existing.contains(diveId)) {
          await tx.execute(
            'UPDATE dive_merge_links SET group_id = ?, owner_id = COALESCE(owner_id, ?), '
            'deleted_at = NULL, updated_at = ?, '
            'version = COALESCE(version, 0) + 1, '
            'sync_status = 0 WHERE id = ?',
            [groupId, _ownerId, now, diveId],
          );
        } else {
          await tx.execute(
            'INSERT INTO dive_merge_links '
            '(id, owner_id, group_id, created_at, updated_at, deleted_at, '
            ' version, sync_status) '
            'VALUES (?, ?, ?, ?, ?, NULL, 1, 0)',
            [diveId, _ownerId, groupId, now, now],
          );
        }
      }
      await _followMixes(tx, before, await _mixLayouts(tx, affected), now);
    });
    return groupId;
  }

  /// [diveIds] plus every member of the groups they are in now.
  Future<Set<String>> _withGroupMembers(
      dynamic tx, Iterable<String> diveIds) async {
    final out = {...diveIds};
    for (final id in diveIds) {
      final rows = await tx.getAll(
        'SELECT id FROM dive_merge_links WHERE deleted_at IS NULL '
        'AND group_id = (SELECT group_id FROM dive_merge_links '
        'WHERE id = ? AND deleted_at IS NULL)',
        [id],
      );
      out.addAll([for (final r in rows) r['id'] as String]);
    }
    return out;
  }

  /// Per dive, the gas list its `dive_cylinders` rows are keyed by: the
  /// merged list for the earliest member of a group (that is where the
  /// merged dive's rows live), its own list otherwise.
  Future<Map<String, List<DiveGasMix>>> _mixLayouts(
      dynamic tx, Set<String> diveIds) async {
    final marks = List.filled(diveIds.length, '?').join(',');
    final rows = await tx.getAll(
      'SELECT d.id AS id, d.gas_mixes_json AS mixes, l.group_id AS group_id '
      'FROM dives d LEFT JOIN dive_merge_links l '
      'ON l.id = d.id AND l.deleted_at IS NULL '
      'WHERE d.id IN ($marks) AND d.deleted_at IS NULL '
      'ORDER BY d.start_time ASC, d.id ASC',
      diveIds.toList(),
    );
    final out = <String, List<DiveGasMix>>{};
    final groups = <String, List<String>>{};
    for (final r in rows) {
      final id = r['id'] as String;
      out[id] = decodeStoredMixes(r['mixes'] as String?);
      final group = r['group_id'] as String?;
      if (group != null) (groups[group] ??= []).add(id);
    }
    for (final ids in groups.values) {
      if (ids.length < 2) continue;
      out[ids.first] = mergeGasMixLists([for (final id in ids) out[id]!]).mixes;
    }
    return out;
  }

  /// Merging folds duplicate mixes into one, so the indexes after them shift.
  /// Moves the cylinder links along, or a link would point at another gas
  /// (#434). A list that only got longer at its end keeps every index, so
  /// nothing moves. On an unmerge the list may also just get shorter
  /// ([unmerging]): links of the gases that are gone stay stored, so merging
  /// again brings them back.
  Future<void> _followMixes(
    dynamic tx,
    Map<String, List<DiveGasMix>> before,
    Map<String, List<DiveGasMix>> after,
    int now, {
    bool unmerging = false,
  }) async {
    for (final e in before.entries) {
      final newMixes = after[e.key];
      if (newMixes == null) continue;
      if (_sameStart(e.value, newMixes) &&
          (unmerging || newMixes.length >= e.value.length)) {
        continue;
      }
      await remapDiveCylindersTx(
        tx,
        ownerId: _ownerId,
        diveId: e.key,
        oldMixes: e.value,
        newMixes: newMixes,
        nowMs: now,
        collapseDuplicates: true,
      );
    }
  }

  static bool _sameStart(List<DiveGasMix> a, List<DiveGasMix> b) {
    for (var i = 0; i < a.length && i < b.length; i++) {
      if (a[i].oxygenPercent != b[i].oxygenPercent ||
          a[i].heliumPercent != b[i].heliumPercent ||
          a[i].isDiluent != b[i].isDiluent) {
        return false;
      }
    }
    return true;
  }

  /// All non-deleted links.
  Future<List<MergeLink>> getActiveLinks() async {
    final rows = await _ps.getAll(
      'SELECT id, group_id FROM dive_merge_links WHERE deleted_at IS NULL',
    );
    return rows
        .map((r) =>
            MergeLink(diveId: r['id'] as String, groupId: r['group_id'] as String))
        .toList();
  }

  /// Soft-deletes every link in [groupId].
  Future<void> unmerge(String groupId) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    await _ps.writeTransaction((tx) async {
      final members = await tx.getAll(
        'SELECT id FROM dive_merge_links '
        'WHERE group_id = ? AND deleted_at IS NULL',
        [groupId],
      );
      final ids = {for (final r in members) r['id'] as String};
      final before = await _mixLayouts(tx, ids);
      await tx.execute(
        'UPDATE dive_merge_links SET deleted_at = ?, updated_at = ?, '
        'version = COALESCE(version, 0) + 1 '
        'WHERE group_id = ? AND deleted_at IS NULL',
        [now, now, groupId],
      );
      await _followMixes(tx, before, await _mixLayouts(tx, ids), now,
          unmerging: true);
    });
  }

  /// Fires whenever the links table changes (local edit or cloud sync).
  Stream<void> watchChanges() =>
      _ps.watch('SELECT 1 FROM dive_merge_links LIMIT 1').map((_) {});
}
