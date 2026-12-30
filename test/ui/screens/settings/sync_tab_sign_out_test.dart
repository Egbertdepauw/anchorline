import 'package:ccrlogger/sync/cloud/auth_service.dart';
import 'package:ccrlogger/ui/screens/settings/sync_tab.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../_helpers/fake_auth.dart';

/// Pumps a signed-in Sync tab whose upload queue holds [pending] changes,
/// and opens the sign-out dialog.
Future<void> _openSignOut(WidgetTester tester, int pending) async {
  final client = FakeAuthClient();
  final u = testUser('uid', 'me@example.test');
  client.user = u;
  client.session = testSession(u);
  final auth = AuthService(client: client);
  addTearDown(() {
    auth.dispose();
    client.dispose();
  });

  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SyncTab(
        authService: auth,
        countPendingUploads: () async => pending,
        onReassign: () {},
        onPushStuck: () {},
      ),
    ),
  ));
  await tester.tap(find.text('Sign out'));
  await tester.pumpAndSettle();
}

/// Finds text inside the open sign-out dialog only: the tab behind it has
/// its own lines about other accounts.
Finder _inDialog(String text) => find.descendant(
    of: find.byType(AlertDialog), matching: find.textContaining(text));

void main() {
  testWidgets('warns when changes still wait to upload', (tester) async {
    await _openSignOut(tester, 3);

    expect(_inDialog("3 changes haven't uploaded yet"), findsOneWidget);
    expect(_inDialog('another account'), findsOneWidget);
  });

  testWidgets('says "1 change hasn\'t" for a single change', (tester) async {
    await _openSignOut(tester, 1);

    expect(_inDialog("1 change hasn't uploaded yet"), findsOneWidget);
  });

  testWidgets('does not warn when nothing waits to upload', (tester) async {
    await _openSignOut(tester, 0);

    expect(_inDialog('uploaded yet'), findsNothing);
    expect(_inDialog('Your local dives stay on the device'), findsOneWidget);
  });
}
