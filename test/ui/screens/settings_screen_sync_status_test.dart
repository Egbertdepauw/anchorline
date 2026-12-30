import 'dart:async';

import 'package:ccrlogger/sync/cloud/auth_service.dart';
import 'package:ccrlogger/sync/cloud/sync_status_source.dart';
import 'package:ccrlogger/ui/notifiers/settings_notifier.dart';
import 'package:ccrlogger/ui/screens/settings_screen.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../_helpers/fake_auth.dart';

class _FakeSyncStatusSource implements SyncStatusSource {
  final _ctrl = StreamController<SyncStatusSnapshot>.broadcast();
  SyncStatusSnapshot _status;
  _FakeSyncStatusSource(this._status);

  @override
  SyncStatusSnapshot get currentStatus => _status;
  @override
  Stream<SyncStatusSnapshot> get statusStream => _ctrl.stream;

  void emit(SyncStatusSnapshot s) {
    _status = s;
    _ctrl.add(s);
  }

  void dispose() => _ctrl.close();
}

Future<({SettingsNotifier settings, AuthService auth, FakeAuthClient client})>
    _buildSignedIn() async {
  SharedPreferences.setMockInitialValues({});
  final settings = SettingsNotifier();
  await settings.load();
  final client = FakeAuthClient();
  final u = testUser('uid', 'me@example.test');
  client.user = u;
  client.session = testSession(u);
  final auth = AuthService(client: client);
  return (settings: settings, auth: auth, client: client);
}

Future<void> _pump(
  WidgetTester tester,
  SettingsNotifier s,
  AuthService a,
  SyncStatusSource src,
) {
  return tester.pumpWidget(MaterialApp(
    home: SettingsScreen(
      notifier: s,
      authService: a,
      syncStatusSource: src,
      onHome: () {},
    ),
  )).then((_) async {
    await tester.tap(find.byKey(const ValueKey('settings-tab-sync')));
    await tester.pumpAndSettle();
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('renders Synced when connected and idle', (tester) async {
    final h = await _buildSignedIn();
    final src = _FakeSyncStatusSource(SyncStatusSnapshot(
      connected: true,
      lastSyncedAt: DateTime.now().subtract(const Duration(minutes: 5)),
    ));
    addTearDown(() {
      h.auth.dispose();
      h.client.dispose();
      src.dispose();
    });

    await _pump(tester, h.settings, h.auth, src);
    expect(find.textContaining('🟢 Synced'), findsOneWidget);
    expect(find.textContaining('5 min ago'), findsOneWidget);
  });

  testWidgets('renders Syncing while uploading', (tester) async {
    final h = await _buildSignedIn();
    final src = _FakeSyncStatusSource(
      const SyncStatusSnapshot(connected: true, uploading: true),
    );
    addTearDown(() {
      h.auth.dispose();
      h.client.dispose();
      src.dispose();
    });

    await _pump(tester, h.settings, h.auth, src);
    expect(find.textContaining('🟡 Syncing'), findsOneWidget);
  });

  testWidgets('renders Syncing while downloading', (tester) async {
    final h = await _buildSignedIn();
    final src = _FakeSyncStatusSource(
      const SyncStatusSnapshot(connected: true, downloading: true),
    );
    addTearDown(() {
      h.auth.dispose();
      h.client.dispose();
      src.dispose();
    });

    await _pump(tester, h.settings, h.auth, src);
    expect(find.textContaining('🟡 Syncing'), findsOneWidget);
  });

  testWidgets('renders Offline when not connected', (tester) async {
    final h = await _buildSignedIn();
    final src = _FakeSyncStatusSource(const SyncStatusSnapshot());
    addTearDown(() {
      h.auth.dispose();
      h.client.dispose();
      src.dispose();
    });

    await _pump(tester, h.settings, h.auth, src);
    expect(find.textContaining('🔴 Offline'), findsOneWidget);
  });

  testWidgets('reacts to status stream emissions', (tester) async {
    final h = await _buildSignedIn();
    final src = _FakeSyncStatusSource(const SyncStatusSnapshot());
    addTearDown(() {
      h.auth.dispose();
      h.client.dispose();
      src.dispose();
    });

    await _pump(tester, h.settings, h.auth, src);
    expect(find.textContaining('🔴 Offline'), findsOneWidget);

    src.emit(const SyncStatusSnapshot(connected: true, uploading: true));
    await tester.pumpAndSettle();

    expect(find.textContaining('🟡 Syncing'), findsOneWidget);
  });
}
