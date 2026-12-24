import 'dart:async';

import 'package:ccrlogger/sync/attachments/attachment_signer.dart';
import 'package:ccrlogger/sync/cloud/auth_service.dart';
import 'package:ccrlogger/ui/screens/settings/sync_tab.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _FakeAuthClient implements AuthClient {
  User? user;
  Session? session;
  final _ctrl = StreamController<AuthState>.broadcast();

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
  }) async =>
      AuthResponse();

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

AuthService _signedInAuth() {
  final client = _FakeAuthClient();
  final u = User(
    id: 'uid',
    appMetadata: const {},
    userMetadata: const {},
    aud: 'authenticated',
    email: 'me@example.test',
    createdAt: DateTime.now().toIso8601String(),
  );
  client.user = u;
  client.session = Session(accessToken: 'token', tokenType: 'bearer', user: u);
  final auth = AuthService(client: client);
  addTearDown(() {
    auth.dispose();
    client.dispose();
  });
  return auth;
}

Future<void> _pump(
  WidgetTester tester, {
  required Future<int> Function() count,
  Future<void> Function()? onRetry,
  Future<AttachmentUsage> Function()? loadAttachmentUsage,
}) =>
    tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SyncTab(
          authService: _signedInAuth(),
          countUnsyncedChanges: count,
          onRetryUnsyncedChanges: onRetry ?? () async {},
          loadAttachmentUsage: loadAttachmentUsage,
          onReassign: () {},
          onPushStuck: () {},
        ),
      ),
    ));

const _rowKey = ValueKey('settings-account-unsynced');

void main() {
  // Both rows were keyed by the account id alone, so a Column holding both
  // threw "Duplicate keys found" in debug builds.
  testWidgets('shows next to the attachment usage row', (tester) async {
    await _pump(tester,
        count: () async => 3,
        loadAttachmentUsage: () async => const AttachmentUsage(
            usedBytes: 0, limitBytes: 1, usedFiles: 0, limitFiles: 1));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byKey(_rowKey), findsOneWidget);
    expect(find.byKey(const ValueKey('settings-account-attachments')),
        findsOneWidget);
  });

  testWidgets('shows the count and the retry action when above 0',
      (tester) async {
    await _pump(tester, count: () async => 3);
    await tester.pumpAndSettle();

    expect(find.byKey(_rowKey), findsOneWidget);
    expect(find.text("Retry changes that couldn't sync"), findsOneWidget);
    expect(find.text("3 changes couldn't sync"), findsOneWidget);
  });

  testWidgets('says "1 change" for a single one', (tester) async {
    await _pump(tester, count: () async => 1);
    await tester.pumpAndSettle();

    expect(find.text("1 change couldn't sync"), findsOneWidget);
  });

  testWidgets('hides the row at 0', (tester) async {
    await _pump(tester, count: () async => 0);
    await tester.pumpAndSettle();

    expect(find.byKey(_rowKey), findsNothing);
    expect(find.text("Retry changes that couldn't sync"), findsNothing);
  });

  testWidgets('tapping retries and then counts again', (tester) async {
    var n = 2;
    var retries = 0;
    await _pump(
      tester,
      count: () async => n,
      onRetry: () async {
        retries++;
        n = 0;
      },
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(_rowKey));
    await tester.pumpAndSettle();

    expect(retries, 1);
    expect(find.byKey(_rowKey), findsNothing);
  });
}
