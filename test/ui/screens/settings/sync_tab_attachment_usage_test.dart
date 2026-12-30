import 'dart:async';

import 'package:ccrlogger/sync/attachments/attachment_signer.dart';
import 'package:ccrlogger/sync/cloud/auth_service.dart';
import 'package:ccrlogger/ui/screens/settings/sync_tab.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../_helpers/fake_auth.dart';

({AuthService auth, FakeAuthClient client}) _signedIn({bool signedIn = true}) {
  final client = FakeAuthClient();
  if (signedIn) {
    final u = testUser('uid', 'me@example.test');
    client.user = u;
    client.session =
        testSession(u);
  }
  return (auth: AuthService(client: client), client: client);
}

Future<void> _pump(
  WidgetTester tester,
  AuthService auth,
  Future<AttachmentUsage> Function()? loader,
) {
  return tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SyncTab(
        authService: auth,
        loadAttachmentUsage: loader,
        onReassign: () {},
        onPushStuck: () {},
      ),
    ),
  ));
}

const _rowKey = ValueKey('settings-account-attachments');

void main() {
  testWidgets('shows the usage line once loaded', (tester) async {
    final h = _signedIn();
    addTearDown(() {
      h.auth.dispose();
      h.client.dispose();
    });
    var calls = 0;
    final completer = Completer<AttachmentUsage>();
    await _pump(tester, h.auth, () {
      calls++;
      return completer.future;
    });

    expect(find.byKey(_rowKey), findsOneWidget);
    expect(find.text('Attachments'), findsOneWidget);
    expect(find.text('…'), findsOneWidget);

    completer.complete(const AttachmentUsage(
      usedBytes: 400000000,
      limitBytes: 1000000000,
      usedFiles: 120,
      limitFiles: 1000,
    ));
    await tester.pumpAndSettle();

    expect(find.text('0.4 GB of 1 GB · 120 of 1,000 files'), findsOneWidget);
    expect(find.text('…'), findsNothing);
    expect(calls, 1);
  });

  testWidgets('a direct switch to another account loads its usage',
      (tester) async {
    final h = _signedIn();
    addTearDown(() {
      h.auth.dispose();
      h.client.dispose();
    });
    var calls = 0;
    await _pump(tester, h.auth, () async {
      calls++;
      return AttachmentUsage(
        usedBytes: calls * 100000000,
        limitBytes: 1000000000,
        usedFiles: calls,
        limitFiles: 1000,
      );
    });
    await tester.pumpAndSettle();
    expect(find.text('0.1 GB of 1 GB · 1 of 1,000 files'), findsOneWidget);

    // Another account signs in without a sign-out in between.
    final other = testUser('other-uid', 'other@example.test');
    h.client.user = other;
    h.client.session =
        testSession(other, accessToken: 'token-2');
    h.client.emit(AuthState(AuthChangeEvent.signedIn, h.client.session));
    await tester.pumpAndSettle();

    expect(calls, 2);
    expect(find.byKey(_rowKey), findsOneWidget);
    expect(find.text('0.2 GB of 1 GB · 2 of 1,000 files'), findsOneWidget);
  });

  testWidgets('shows Unavailable when the loader throws', (tester) async {
    final h = _signedIn();
    addTearDown(() {
      h.auth.dispose();
      h.client.dispose();
    });
    await _pump(tester, h.auth, () async => throw Exception('offline'));
    await tester.pumpAndSettle();

    expect(find.byKey(_rowKey), findsOneWidget);
    expect(find.text('Unavailable'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('has no row without a loader', (tester) async {
    final h = _signedIn();
    addTearDown(() {
      h.auth.dispose();
      h.client.dispose();
    });
    await _pump(tester, h.auth, null);
    await tester.pumpAndSettle();

    expect(find.byKey(_rowKey), findsNothing);
  });

  testWidgets('has no row when signed out, and does not load',
      (tester) async {
    final h = _signedIn(signedIn: false);
    addTearDown(() {
      h.auth.dispose();
      h.client.dispose();
    });
    var calls = 0;
    await _pump(tester, h.auth, () async {
      calls++;
      throw StateError('should not be called');
    });
    await tester.pumpAndSettle();

    expect(find.byKey(_rowKey), findsNothing);
    expect(calls, 0);
  });
}
