import 'dart:async';

import 'package:ccrlogger/data/import/sync_wait.dart';
import 'package:ccrlogger/sync/cloud/sync_status_source.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('waitUntilSynced', () {
    late StreamController<SyncStatusSnapshot> controller;
    late DateTime clock;
    var current = const SyncStatusSnapshot();

    setUp(() {
      controller = StreamController<SyncStatusSnapshot>.broadcast();
      clock = DateTime.utc(2026, 11, 16, 12);
      current = const SyncStatusSnapshot();
    });
    tearDown(() => controller.close());

    Future<bool> Function() wait({bool signedIn = true}) =>
        waitUntilSyncedFor(
          isSignedIn: () => signedIn,
          status: _FakeStatus(() => current, controller.stream),
          now: () => clock,
          timeout: const Duration(milliseconds: 200),
        );

    test('signed out completes true at once', () async {
      expect(await wait(signedIn: false)(), isTrue);
    });

    test('completes true when connected, idle and synced after the start',
        () async {
      final w = wait()();
      controller.add(SyncStatusSnapshot(
          connected: true, downloading: true, lastSyncedAt: clock));
      // Persisted from before the launch: does not count.
      controller.add(SyncStatusSnapshot(
          connected: true,
          lastSyncedAt: clock.subtract(const Duration(hours: 1))));
      controller.add(SyncStatusSnapshot(
          connected: true,
          lastSyncedAt: clock.add(const Duration(seconds: 3))));
      expect(await w, isTrue);
    });

    test('a lastSyncedAt truncated to the second, in the start second, counts',
        () async {
      clock = DateTime.utc(2026, 11, 16, 12, 0, 0, 700, 300);
      final w = wait()();
      controller.add(SyncStatusSnapshot(
          connected: true, lastSyncedAt: DateTime.utc(2026, 11, 16, 12)));
      expect(await w, isTrue);
    });

    test('the value present at the start never counts', () async {
      clock = DateTime.utc(2026, 11, 16, 12, 0, 0, 700);
      final previous = DateTime.utc(2026, 11, 16, 12);
      current = SyncStatusSnapshot(connected: true, lastSyncedAt: previous);
      final w = wait()();
      controller.add(SyncStatusSnapshot(connected: true, lastSyncedAt: previous));
      expect(await w, isFalse);
    });

    test('a sync already shown after the baseline completes true at once',
        () async {
      clock = DateTime.utc(2026, 11, 16, 12, 0, 5);
      final baseline = SyncBaseline(
          startedAt: DateTime.utc(2026, 11, 16, 12),
          lastSyncedAt: DateTime.utc(2026, 11, 15));
      current = SyncStatusSnapshot(
          connected: true, lastSyncedAt: DateTime.utc(2026, 11, 16, 12, 0, 2));
      final w = waitUntilSyncedFor(
        isSignedIn: () => true,
        status: _FakeStatus(() => current, controller.stream),
        now: () => clock,
        baseline: baseline,
        timeout: const Duration(seconds: 30),
      );
      // No stream event: the immediate check must be enough.
      expect(await w(), isTrue);
    });

    test('not connected never counts, even with a fresh lastSyncedAt',
        () async {
      final w = wait()();
      controller.add(SyncStatusSnapshot(
          connected: false, lastSyncedAt: clock.add(const Duration(seconds: 3))));
      expect(await w, isFalse);
    });

    test('completes false after the timeout', () async {
      final w = wait()();
      controller.add(SyncStatusSnapshot(
          connected: true,
          lastSyncedAt: clock.subtract(const Duration(hours: 1))));
      expect(await w, isFalse);
    });
  });
}

class _FakeStatus implements SyncStatusSource {
  _FakeStatus(this._current, this._stream);
  final SyncStatusSnapshot Function() _current;
  final Stream<SyncStatusSnapshot> _stream;
  @override
  SyncStatusSnapshot get currentStatus => _current();
  @override
  Stream<SyncStatusSnapshot> get statusStream => _stream;
}
