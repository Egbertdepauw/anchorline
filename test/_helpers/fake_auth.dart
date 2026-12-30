/// Doubles for the two auth seams: the [AuthClient] the app signs in through
/// and the [SessionSource] the sync and account code reads.
library;

import 'dart:async';

import 'package:ccrlogger/sync/cloud/auth_service.dart';
import 'package:ccrlogger/sync/cloud/ccrlogger_backend_connector.dart'
    show SessionSource;
import 'package:supabase_flutter/supabase_flutter.dart';

User testUser(String id, [String? email]) => User(
      id: id,
      appMetadata: const {},
      userMetadata: const {},
      aud: 'authenticated',
      email: email,
      createdAt: DateTime.now().toIso8601String(),
    );

Session testSession(User user, {String accessToken = 'token'}) =>
    Session(accessToken: accessToken, tokenType: 'bearer', user: user);

/// Records the calls it gets. Each sign-in step answers through its
/// responder (an empty [AuthResponse] when unset), and a response that
/// carries a session signs the fake in, as Supabase does.
class FakeAuthClient implements AuthClient {
  User? user;
  Session? session;
  final _ctrl = StreamController<AuthState>.broadcast();

  AuthResponse Function()? signInResponder;
  AuthResponse Function()? signUpResponder;
  AuthResponse Function()? verifyResponder;
  void Function()? resendResponder;
  Object? setPasswordError;
  final signInCalls = <String>[];
  final verifyCalls = <({String email, String code})>[];
  final resendCalls = <String>[];
  final setPasswordCalls = <String>[];

  @override
  User? get currentUser => user;
  @override
  Session? get currentSession => session;
  @override
  Stream<AuthState> get onAuthStateChange => _ctrl.stream;

  AuthResponse _respond(AuthResponse Function()? responder) {
    final r = responder?.call() ?? AuthResponse();
    if (r.session != null) {
      session = r.session;
      user = r.user;
    }
    return r;
  }

  @override
  Future<AuthResponse> signInWithPassword({
    required String email,
    required String password,
  }) async {
    signInCalls.add(email);
    return _respond(signInResponder);
  }

  @override
  Future<AuthResponse> signUp({
    required String email,
    required String password,
  }) async =>
      _respond(signUpResponder);

  @override
  Future<AuthResponse> verifyEmailCode({
    required String email,
    required String code,
  }) async {
    verifyCalls.add((email: email, code: code));
    return _respond(verifyResponder);
  }

  @override
  Future<void> resendEmailCode({required String email}) async {
    resendCalls.add(email);
    resendResponder?.call();
  }

  @override
  Future<void> setPassword(String password) async {
    setPasswordCalls.add(password);
    final e = setPasswordError;
    if (e != null) throw e;
  }

  @override
  Future<void> signOut() async {
    user = null;
    session = null;
  }

  /// Sends [state] to the listeners without changing [user] or [session].
  void emit(AuthState state) => _ctrl.add(state);

  /// Flips to signed out and tells listeners, like a real sign-out.
  void emitSignedOut() {
    user = null;
    session = null;
    emit(const AuthState(AuthChangeEvent.signedOut, null));
  }

  void dispose() => _ctrl.close();
}

/// A [SessionSource] whose refresh can be observed, made to fail or made to
/// hand out a new session. Use `FakeSessionSource` from
/// `powersync_test_helper.dart` when a test only needs a user id.
class ScriptedSessionSource implements SessionSource {
  ScriptedSessionSource({this.session, this.onRefresh});

  Session? session;
  final void Function()? onRefresh;
  int refreshCount = 0;
  Object? refreshError;

  /// When set, a refresh replaces [session] with it.
  Session? refreshTo;

  @override
  Session? get currentSession => session;

  @override
  Future<void> refreshSession() async {
    refreshCount++;
    onRefresh?.call();
    final e = refreshError;
    if (e != null) throw e;
    if (refreshTo != null) session = refreshTo;
  }
}
