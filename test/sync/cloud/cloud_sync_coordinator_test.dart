import 'dart:async';

import 'package:ccrlogger/sync/cloud/auth_service.dart';
import 'package:ccrlogger/sync/cloud/ccrlogger_backend_connector.dart';
import 'package:ccrlogger/sync/cloud/cloud_sync_coordinator.dart';
import 'package:ccrlogger/sync/cloud/sync_params.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:powersync/powersync.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _FakeAuthClient implements AuthClient {
  User? user;
  Session? session;
  final _ctrl = StreamController<AuthState>.broadcast();
  AuthResponse Function()? signInResponder;

  @override
  User? get currentUser => user;
  @override
  Session? get currentSession => session;
  @override
  Stream<AuthState> get onAuthStateChange => _ctrl.stream;

  @override
  Future<AuthResponse> signInWithPassword({
    required String email,
    required String password,
  }) async {
    final r = signInResponder!();
    if (r.session != null) {
      session = r.session;
      user = r.user;
    }
    return r;
  }

  @override
  Future<AuthResponse> signUp({
    required String email,
    required String password,
  }) async =>
      AuthResponse();

  @override
  Future<AuthResponse> verifyEmailCode({
    required String email,
    required String code,
  }) async =>
      AuthResponse();

  @override
  Future<void> resendEmailCode({required String email}) async {}

  @override
  Future<void> setPassword(String password) async {}

  @override
  Future<void> signOut() async {
    user = null;
    session = null;
  }

  void dispose() => _ctrl.close();
}

class _RecordingTarget implements CloudSyncTarget {
  int connectCalls = 0;
  int disconnectCalls = 0;

  /// When set, [disconnect] waits for it, to hold a reconnect mid-flight.
  Completer<void>? disconnectGate;
  PowerSyncBackendConnector? lastConnector;
  Map<String, Object?>? lastParams;

  @override
  Future<void> connect(
    PowerSyncBackendConnector connector, {
    Map<String, Object?>? params,
  }) async {
    connectCalls++;
    lastConnector = connector;
    lastParams = params;
  }

  @override
  Future<void> disconnect() async {
    disconnectCalls++;
    await disconnectGate?.future;
  }
}

class _FakeSessions implements SessionSource {
  Session? session;
  @override
  Session? get currentSession => session;
  @override
  Future<void> refreshSession() async {}
}

class _NoopUploader implements SupabaseRestUploader {
  @override
  Future<void> upsert(String table, Map<String, dynamic> data) async {}
  @override
  Future<void> update(String table, String id, Map<String, dynamic> data) async {}
  @override
  Future<void> delete(String table, String id) async {}
}

User _user(String id, String email) => User(
      id: id,
      appMetadata: const {},
      userMetadata: const {},
      aud: 'authenticated',
      email: email,
      createdAt: DateTime.now().toIso8601String(),
    );

typedef _Harness = ({
  AuthService auth,
  _FakeAuthClient client,
  _RecordingTarget target,
  CloudSyncCoordinator coord,
});

_Harness _build({
  bool signedIn = false,
  Future<void> Function(String userId)? backfill,
}) {
  final client = _FakeAuthClient();
  if (signedIn) {
    final u = _user('uid', 'me@test.test');
    client.user = u;
    client.session = Session(accessToken: 't', tokenType: 'bearer', user: u);
  }
  final auth = AuthService(client: client);
  final target = _RecordingTarget();
  final connector = CcrloggerBackendConnector.forTesting(
    sessions: _FakeSessions(),
    uploader: _NoopUploader(),
  );
  final coord = CloudSyncCoordinator.forTesting(
    target: target,
    connector: connector,
    authService: auth,
    backfill: backfill,
  );
  return (auth: auth, client: client, target: target, coord: coord);
}

void main() {
  test('start() with signed-out auth does nothing', () async {
    final h = _build(signedIn: false);
    addTearDown(() {
      h.coord.dispose();
      h.auth.dispose();
      h.client.dispose();
    });

    h.coord.start();
    await Future<void>.delayed(Duration.zero);

    expect(h.target.connectCalls, 0);
    expect(h.target.disconnectCalls, 0);
    expect(h.coord.isConnected, isFalse);
  });

  test('start() with already-signed-in user connects immediately', () async {
    final h = _build(signedIn: true);
    addTearDown(() {
      h.coord.dispose();
      h.auth.dispose();
      h.client.dispose();
    });

    h.coord.start();
    await Future<void>.delayed(Duration.zero);

    expect(h.target.connectCalls, 1);
    expect(h.target.lastConnector, isA<CcrloggerBackendConnector>());
    expect(h.coord.isConnected, isTrue);
  });

  test('connect passes {dc_engines: 2}', () async {
    final h = _build(signedIn: true);
    addTearDown(() {
      h.coord.dispose();
      h.auth.dispose();
      h.client.dispose();
    });

    h.coord.start();
    await Future<void>.delayed(Duration.zero);

    expect(h.target.lastParams, {'dc_engines': 2});
    expect(h.target.lastParams, kSyncConnectionParams);
  });

  test('successful sign-in triggers connect; sign-out triggers disconnect',
      () async {
    final h = _build(signedIn: false);
    addTearDown(() {
      h.coord.dispose();
      h.auth.dispose();
      h.client.dispose();
    });

    h.coord.start();
    await Future<void>.delayed(Duration.zero);
    expect(h.target.connectCalls, 0);

    final u = _user('uid', 'me@test.test');
    h.client.signInResponder =
        () => AuthResponse(session: Session(
              accessToken: 't',
              tokenType: 'bearer',
              user: u,
            ), user: u);
    await h.auth.signIn(email: 'me@test.test', password: 'pw');
    await Future<void>.delayed(Duration.zero);

    expect(h.target.connectCalls, 1);
    expect(h.target.disconnectCalls, 0);
    expect(h.coord.isConnected, isTrue);

    await h.auth.signOut();
    await Future<void>.delayed(Duration.zero);

    expect(h.target.disconnectCalls, 1);
    expect(h.coord.isConnected, isFalse);
  });

  test('repeated sign-ins do not double-connect', () async {
    final h = _build(signedIn: true);
    addTearDown(() {
      h.coord.dispose();
      h.auth.dispose();
      h.client.dispose();
    });

    h.coord.start();
    await Future<void>.delayed(Duration.zero);
    expect(h.target.connectCalls, 1);

    // Force a redundant notify.
    final u = _user('uid', 'me@test.test');
    h.client.signInResponder =
        () => AuthResponse(session: Session(
              accessToken: 't',
              tokenType: 'bearer',
              user: u,
            ), user: u);
    await h.auth.signIn(email: 'me@test.test', password: 'pw');
    await Future<void>.delayed(Duration.zero);

    expect(h.target.connectCalls, 1, reason: 'still already connected');
  });

  test('forceReconnect when signed in: disconnect then connect', () async {
    final h = _build(signedIn: true);
    addTearDown(() {
      h.coord.dispose();
      h.auth.dispose();
      h.client.dispose();
    });

    h.coord.start();
    await Future<void>.delayed(Duration.zero);
    expect(h.target.connectCalls, 1);
    expect(h.target.disconnectCalls, 0);

    await h.coord.forceReconnect();

    expect(h.target.disconnectCalls, 1);
    expect(h.target.connectCalls, 2,
        reason: 'should reconnect with a fresh socket');
    expect(h.coord.isConnected, isTrue);
  });

  test('forceReconnect when signed out is a no-op', () async {
    final h = _build(signedIn: false);
    addTearDown(() {
      h.coord.dispose();
      h.auth.dispose();
      h.client.dispose();
    });

    h.coord.start();
    await Future<void>.delayed(Duration.zero);

    await h.coord.forceReconnect();

    expect(h.target.connectCalls, 0);
    expect(h.target.disconnectCalls, 0);
  });

  group('owner-id backfill', () {
    test('signed-in start backfills before it connects', () async {
      final order = <String>[];
      late _Harness h;
      h = _build(signedIn: true, backfill: (id) async {
        order.add('backfill:$id connects=${h.target.connectCalls}');
      });
      addTearDown(() {
        h.coord.dispose();
        h.auth.dispose();
        h.client.dispose();
      });

      h.coord.start();
      await Future<void>.delayed(Duration.zero);

      expect(order, ['backfill:uid connects=0']);
      expect(h.target.connectCalls, 1);
    });

    test('a slow backfill holds the connect until it completes', () async {
      final gate = Completer<void>();
      final h = _build(signedIn: true, backfill: (_) => gate.future);
      addTearDown(() {
        h.coord.dispose();
        h.auth.dispose();
        h.client.dispose();
      });

      h.coord.start();
      await Future<void>.delayed(Duration.zero);
      expect(h.target.connectCalls, 0);

      gate.complete();
      await Future<void>.delayed(Duration.zero);
      expect(h.target.connectCalls, 1);
    });

    test('sign-out during the backfill cancels the connect', () async {
      final gate = Completer<void>();
      final h = _build(signedIn: true, backfill: (_) => gate.future);
      addTearDown(() {
        h.coord.dispose();
        h.auth.dispose();
        h.client.dispose();
      });

      h.coord.start();
      await Future<void>.delayed(Duration.zero);
      await h.auth.signOut();
      gate.complete();
      await Future<void>.delayed(Duration.zero);

      expect(h.target.connectCalls, 0);
    });

    test('a throwing backfill still connects and is retried next time',
        () async {
      var calls = 0;
      final h = _build(signedIn: true, backfill: (_) async {
        calls++;
        if (calls == 1) throw StateError('boom');
      });
      addTearDown(() {
        h.coord.dispose();
        h.auth.dispose();
        h.client.dispose();
      });

      h.coord.start();
      await Future<void>.delayed(Duration.zero);
      expect(calls, 1);
      expect(h.target.connectCalls, 1, reason: 'sync is not blocked');

      await h.coord.forceReconnect();
      expect(calls, 2, reason: 'retried on the next connect');
      expect(h.target.connectCalls, 2);

      await h.coord.forceReconnect();
      expect(calls, 2, reason: 'done once it has succeeded');
    });
  });

  group('pause', () {
    test('pause disconnects a connected coordinator', () async {
      final h = _build(signedIn: true);
      addTearDown(() {
        h.coord.dispose();
        h.auth.dispose();
        h.client.dispose();
      });

      h.coord.start();
      await Future<void>.delayed(Duration.zero);
      expect(h.coord.isConnected, isTrue);

      await h.coord.pause();

      expect(h.target.disconnectCalls, 1);
      expect(h.coord.isConnected, isFalse);
    });

    test('auth changes do not reconnect while paused', () async {
      final h = _build(signedIn: true);
      addTearDown(() {
        h.coord.dispose();
        h.auth.dispose();
        h.client.dispose();
      });

      h.coord.start();
      await Future<void>.delayed(Duration.zero);
      await h.coord.pause();
      expect(h.target.connectCalls, 1);

      final u = _user('uid', 'me@test.test');
      h.client.signInResponder =
          () => AuthResponse(session: Session(
                accessToken: 't2',
                tokenType: 'bearer',
                user: u,
              ), user: u);
      await h.auth.signIn(email: 'me@test.test', password: 'pw');
      await Future<void>.delayed(Duration.zero);

      expect(h.target.connectCalls, 1);
      expect(h.coord.isConnected, isFalse);
    });

    test('forceReconnect is a no-op while paused', () async {
      final h = _build(signedIn: true);
      addTearDown(() {
        h.coord.dispose();
        h.auth.dispose();
        h.client.dispose();
      });

      h.coord.start();
      await Future<void>.delayed(Duration.zero);
      await h.coord.pause();

      await h.coord.forceReconnect();

      expect(h.target.connectCalls, 1);
      expect(h.target.disconnectCalls, 1);
      expect(h.coord.isConnected, isFalse);
    });

    test('pause during a forceReconnect keeps sync disconnected', () async {
      final h = _build(signedIn: true);
      addTearDown(() {
        h.coord.dispose();
        h.auth.dispose();
        h.client.dispose();
      });

      h.coord.start();
      await Future<void>.delayed(Duration.zero);
      expect(h.target.connectCalls, 1);

      h.target.disconnectGate = Completer<void>();
      final reconnect = h.coord.forceReconnect();
      await Future<void>.delayed(Duration.zero);
      // Account deletion starts while the reconnect awaits its disconnect.
      final paused = h.coord.pause();
      h.target.disconnectGate!.complete();
      await reconnect;
      await paused;

      expect(h.target.connectCalls, 1, reason: 'must not reconnect');
      expect(h.coord.isConnected, isFalse);
    });

    test('resume reconnects when signed in', () async {
      final h = _build(signedIn: true);
      addTearDown(() {
        h.coord.dispose();
        h.auth.dispose();
        h.client.dispose();
      });

      h.coord.start();
      await Future<void>.delayed(Duration.zero);
      await h.coord.pause();

      await h.coord.resume();
      await Future<void>.delayed(Duration.zero);

      expect(h.target.connectCalls, 2);
      expect(h.coord.isConnected, isTrue);
    });

    test('resume stays disconnected when signed out', () async {
      final h = _build(signedIn: true);
      addTearDown(() {
        h.coord.dispose();
        h.auth.dispose();
        h.client.dispose();
      });

      h.coord.start();
      await Future<void>.delayed(Duration.zero);
      await h.coord.pause();
      await h.auth.signOut();

      await h.coord.resume();
      await Future<void>.delayed(Duration.zero);

      expect(h.target.connectCalls, 1);
      expect(h.coord.isConnected, isFalse);
    });
  });
}
