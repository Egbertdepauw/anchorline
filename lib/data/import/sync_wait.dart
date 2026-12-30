import 'dart:async';

import '../../sync/cloud/sync_status_source.dart';

/// What the sync status looked like before this launch's sync could start.
/// Capture it before `CloudSyncCoordinator.start()`: a first sync that
/// finishes before the wait begins would otherwise read as the previous
/// session's value and never count.
class SyncBaseline {
  const SyncBaseline({required this.startedAt, required this.lastSyncedAt});

  /// The instant the baseline was taken.
  final DateTime startedAt;

  /// `lastSyncedAt` at that instant (persisted from an earlier session).
  final DateTime? lastSyncedAt;

  factory SyncBaseline.capture(SyncStatusSource status,
          {DateTime Function() now = DateTime.now}) =>
      SyncBaseline(startedAt: now(), lastSyncedAt: status.currentStatus.lastSyncedAt);
}

/// The app's `waitUntilSynced` for a `StoredDiveReparser`.
///
/// Signed out: completes `true` at once (nothing to wait for).
/// Signed in: completes `true` once the sync status shows `connected` and not
/// `downloading` with a `lastSyncedAt` after this call, so the dive list the
/// re-parse reads is this launch's, not last session's; `false` after
/// [timeout], and the re-parse then waits for the next launch.
///
/// [baseline] is taken before sync starts; without it the start and the
/// previous value are read when the returned function is called.
Future<bool> Function() waitUntilSyncedFor({
  SyncBaseline? baseline,
  required bool Function() isSignedIn,
  required SyncStatusSource status,
  DateTime Function() now = DateTime.now,
  Duration timeout = const Duration(minutes: 2),
}) {
  return () async {
    if (!isSignedIn()) return true;
    // PowerSync builds lastSyncedAt from whole seconds, so compare against
    // the start rounded down to the second. The value present at the start
    // belongs to an earlier session (even one under a second ago) and never
    // counts.
    final startedAt = baseline?.startedAt ?? now();
    final startedSecond = DateTime.fromMillisecondsSinceEpoch(
        startedAt.millisecondsSinceEpoch ~/ 1000 * 1000,
        isUtc: startedAt.isUtc);
    final previous =
        baseline != null ? baseline.lastSyncedAt : status.currentStatus.lastSyncedAt;
    bool synced(SyncStatusSnapshot s) =>
        s.connected &&
        !s.downloading &&
        s.lastSyncedAt != null &&
        !s.lastSyncedAt!.isBefore(startedSecond) &&
        s.lastSyncedAt != previous;
    if (synced(status.currentStatus)) return true;
    final done = Completer<bool>();
    final sub = status.statusStream.listen((s) {
      if (!done.isCompleted && synced(s)) done.complete(true);
    });
    final timer = Timer(timeout, () {
      if (!done.isCompleted) done.complete(false);
    });
    try {
      return await done.future;
    } finally {
      timer.cancel();
      await sub.cancel();
    }
  };
}
