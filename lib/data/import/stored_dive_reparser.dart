import 'dart:typed_data';

import 'package:drift/drift.dart' show Value, Variable;
import 'package:subsurface_core/subsurface_core.dart' show ConvertedDive;

import '../db/database.dart';
import '../db/dive_dao.dart';
import 'import_problem_reporter.dart';

/// After a reader update, re-parses each stored dive of one format from its
/// local raw blob and refreshes it in place ([DiveDao.refreshFromRawBlob]), so
/// ids, notes and cylinders are kept. Dives without a local raw blob (imported
/// on another device) are skipped: that device refreshes them and the refresh
/// syncs down.
///
/// Every dive is its own transaction, so a run that is killed carries on at
/// the next launch: refreshed dives are no longer below the current version.
///
/// Failures are reported through [ImportProblemReporter] (type and stack
/// only, see the global Sentry redaction); no file name, serial or dive data
/// goes in.
///
/// [C] is a candidate row: the dive's id plus what the format needs to find
/// the dive in its blob.
class StoredDiveReparser<C> {
  /// [parserVersion] is the format's current reader version; [candidates]
  /// lists its stored dives below that version. [convert] turns a candidate's
  /// raw blob into a dive, and throws only when the blob or the row itself is
  /// unusable, because a throw marks the dive as failed for this version.
  StoredDiveReparser({
    required DiveDao diveDao,
    required AppDatabase drift,
    required ImportProblemReporter report,
    required Future<bool> Function() waitUntilSynced,
    required int parserVersion,
    required Future<List<C>> Function(int belowVersion) candidates,
    required String Function(C candidate) idOf,
    required Future<ConvertedDive> Function(C candidate, Uint8List blob)
        convert,
  })  : _dao = diveDao,
        _drift = drift,
        _report = report,
        _waitUntilSynced = waitUntilSynced,
        _parserVersion = parserVersion,
        _candidates = candidates,
        _idOf = idOf,
        _convert = convert;

  final DiveDao _dao;
  final AppDatabase _drift;
  final ImportProblemReporter _report;
  final Future<bool> Function() _waitUntilSynced;
  final int _parserVersion;
  final Future<List<C>> Function(int belowVersion) _candidates;
  final String Function(C candidate) _idOf;
  final Future<ConvertedDive> Function(C candidate, Uint8List blob) _convert;

  /// `skipped` counts candidates that were not refreshed and did not fail: no
  /// usable local raw blob, a failure already recorded for this reader
  /// version, or a refresh that found nothing to change. When
  /// `waitUntilSynced` gives up, nothing is touched and all three are 0.
  Future<({int refreshed, int failed, int skipped})> run() async {
    if (!await _waitUntilSynced()) return (refreshed: 0, failed: 0, skipped: 0);

    final candidates = await _candidates(_parserVersion);
    // Nothing to do on most launches: skip the mark and blob scans.
    if (candidates.isEmpty) return (refreshed: 0, failed: 0, skipped: 0);
    final failedIds = {
      for (final r in await _drift.customSelect(
        'SELECT dive_id FROM dive_import_marks WHERE reparse_failed_version = ?',
        variables: [Variable.withInt(_parserVersion)],
      ).get())
        r.read<String>('dive_id'),
    };
    // An empty row is what Subsurface copies carry; it is not a raw blob.
    final blobIds = {
      for (final r in await _drift
          .customSelect('SELECT dive_id FROM dive_raw_blobs '
              'WHERE length(raw_blob) > 0')
          .get())
        r.read<String>('dive_id'),
    };
    var refreshed = 0, failed = 0, skipped = 0;
    for (final c in candidates) {
      final id = _idOf(c);
      if (failedIds.contains(id) || !blobIds.contains(id)) {
        skipped++;
        continue;
      }
      final blob = await _dao.getRawBlob(id);
      if (blob == null || blob.isEmpty) {
        skipped++;
        continue;
      }
      // Only a failed conversion and a parse the refresh rejects say the
      // stored dive itself is bad, so only they mark it.
      final ConvertedDive converted;
      try {
        converted = await _convert(c, blob);
      } catch (e, st) {
        failed++;
        await _markFailed(id);
        _report(e, st, 'reparse');
        continue;
      }
      final ImportOutcome outcome;
      try {
        outcome = await _dao.refreshFromRawBlob(
          diveId: id,
          converted: converted,
          parserVersion: _parserVersion,
        );
      } catch (e, st) {
        // A write error or a closed database says nothing about the blob:
        // report once, stop, and let the next launch retry unmarked.
        _report(e, st, 'reparse');
        return (refreshed: refreshed, failed: failed, skipped: skipped);
      }
      switch (outcome) {
        case ImportOutcome.refreshed:
          refreshed++;
        case ImportOutcome.rejected:
          failed++;
          await _markFailed(id);
          _report(const UnusableParse(), StackTrace.current, 'reparse');
        default:
          skipped++;
      }
    }
    return (refreshed: refreshed, failed: failed, skipped: skipped);
  }

  Future<void> _markFailed(String diveId) async {
    try {
      await _drift.into(_drift.diveImportMarks).insertOnConflictUpdate(
            DiveImportMarksCompanion(
              diveId: Value(diveId),
              reparseFailedVersion: Value(_parserVersion),
            ),
          );
    } catch (e, st) {
      // Worst case the dive is tried again next launch and reported again.
      _report(e, st, 'reparse');
    }
  }
}
