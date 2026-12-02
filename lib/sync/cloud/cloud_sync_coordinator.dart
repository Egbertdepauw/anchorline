/// Connects/disconnects the PowerSync database in step with auth state.
///
/// AuthService doesn't know about PowerSync — it just notifies listeners
/// on sign-in/sign-out. This coordinator listens to it, calls
/// `database.connect(connector:)` when signed in, `disconnect()` when not.
///
/// If the user is already signed in at app launch, [start] connects
/// immediately so the first sync doesn't wait for a fresh login.
///
/// The coordinator can be paused ([SyncPause]) so account deletion can keep
/// PowerSync disconnected while local data is wiped; otherwise token
/// refreshes and lifecycle resumes would reconnect it mid-delete.
///
/// Before connecting, the coordinator runs the owner-id backfill for the
/// signed-in user. Rows written while signed out, or a backfill that was
/// killed or failed after sign-in, would otherwise upload without an
/// `owner_id` and hit RLS (42501) forever. A failing backfill is reported
/// but doesn't block sync; the next connect attempt retries it.
library;

import 'package:flutter/foundation.dart';
import 'package:powersync/powersync.dart';

import '../../diagnostics/sentry_redaction.dart';
import 'auth_service.dart';
import 'ccrlogger_backend_connector.dart';
import 'sync_params.dart';

/// Thin abstraction over the parts of [PowerSyncDatabase] the coordinator
/// uses, so tests can inject a recording fake without faking the whole DB.
abstract class CloudSyncTarget {
  Future<void> connect(
    PowerSyncBackendConnector connector, {
    Map<String, Object?>? params,
  });
  Future<void> disconnect();
}

class PowerSyncCloudSyncTarget implements CloudSyncTarget {
  final PowerSyncDatabase _db;
  PowerSyncCloudSyncTarget(this._db);

  @override
  Future<void> connect(
    PowerSyncBackendConnector connector, {
    Map<String, Object?>? params,
  }) =>
      _db.connect(connector: connector, params: params);

  @override
  Future<void> disconnect() => _db.disconnect();
}

/// Lets a long-running operation (account deletion) hold sync disconnected.
abstract class SyncPause {
  /// Disconnects and stays disconnected until [resume].
  Future<void> pause();

  /// Lifts the pause and reconnects if the user is signed in.
  Future<void> resume();
}

class CloudSyncCoordinator implements SyncPause {
  final CloudSyncTarget _target;
  final CcrloggerBackendConnector _connector;
  final AuthService _auth;
  bool _connected = false;
  bool _paused = false;

  /// Idempotent; stamps `owner_id` on rows that lack it. Null in tests that
  /// don't care.
  final Future<void> Function(String userId)? _backfill;

  /// The user whose backfill last finished, so resume-time reconnects don't
  /// repeat it. Stays unset after a failure, which makes the next connect retry.
  String? _backfilledFor;

  /// Bumped whenever a connect attempt is invalidated (disconnect), so one
  /// that was waiting on the backfill doesn't connect afterwards.
  int _epoch = 0;

  CloudSyncCoordinator({
    required PowerSyncDatabase database,
    required CcrloggerBackendConnector connector,
    required AuthService authService,
    Future<void> Function(String userId)? backfill,
  }) : this._withTarget(
          target: PowerSyncCloudSyncTarget(database),
          connector: connector,
          authService: authService,
          backfill: backfill,
        );

  CloudSyncCoordinator._withTarget({
    required CloudSyncTarget target,
    required CcrloggerBackendConnector connector,
    required AuthService authService,
    Future<void> Function(String userId)? backfill,
  })  : _target = target,
        _connector = connector,
        _auth = authService,
        _backfill = backfill;

  /// Test-only constructor — accepts a [CloudSyncTarget] fake directly.
  @visibleForTesting
  factory CloudSyncCoordinator.forTesting({
    required CloudSyncTarget target,
    required CcrloggerBackendConnector connector,
    required AuthService authService,
    Future<void> Function(String userId)? backfill,
  }) =>
      CloudSyncCoordinator._withTarget(
        target: target,
        connector: connector,
        authService: authService,
        backfill: backfill,
      );

  /// Subscribe to [AuthService] and reconcile current state. Call once.
  void start() {
    _auth.addListener(_reconcile);
    // Run immediately so an already-signed-in user starts syncing on launch.
    _reconcile();
  }

  void dispose() {
    _auth.removeListener(_reconcile);
  }

  bool get isConnected => _connected;

  void _reconcile() {
    if (_paused) return;
    if (_auth.isSignedIn) {
      _connect();
    } else {
      _disconnect();
    }
  }

  Future<void> _connect() async {
    // Also guards callers that awaited something before getting here: a
    // pause() may have landed meanwhile (account deletion).
    if (_paused || _connected) return;
    _connected = true;
    final epoch = _epoch;
    await _runBackfill();
    // A disconnect or pause during the backfill cancels this attempt.
    if (epoch != _epoch || _paused || !_auth.isSignedIn) return;
    try {
      await _target.connect(_connector, params: kSyncConnectionParams);
    } catch (e, st) {
      _connected = false;
      debugPrint('CloudSyncCoordinator.connect failed: $e\n$st');
    }
  }

  Future<void> _runBackfill() async {
    final backfill = _backfill;
    final userId = _auth.currentUser?.id;
    if (backfill == null || userId == null || _backfilledFor == userId) return;
    try {
      await backfill(userId);
      _backfilledFor = userId;
    } catch (e, st) {
      // Connect anyway: uploads of already-stamped rows still work.
      debugPrint('CloudSyncCoordinator.backfill failed: $e');
      await captureRedactedException(
        e,
        st,
        tags: const {'area': 'owner_id_backfill'},
      );
    }
  }

  Future<void> _disconnect() async {
    if (!_connected) return;
    _connected = false;
    _epoch++;
    try {
      await _target.disconnect();
    } catch (e, st) {
      debugPrint('CloudSyncCoordinator.disconnect failed: $e\n$st');
    }
  }

  @override
  Future<void> pause() async {
    _paused = true;
    await _disconnect();
  }

  @override
  Future<void> resume() async {
    _paused = false;
    _reconcile();
  }

  /// Forces a fresh PowerSync connection. Used to recover from stale
  /// WebSockets after the app was backgrounded / the Mac came back from
  /// sleep — the indicator can falsely report "connected" while the
  /// underlying socket is dead. No-op when signed out.
  Future<void> forceReconnect() async {
    if (_paused || !_auth.isSignedIn) return;
    await _disconnect();
    await _connect();
  }
}
