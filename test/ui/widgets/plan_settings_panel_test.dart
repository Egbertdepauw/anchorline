import 'package:ccrlogger/data/models/dive_plan.dart';
import 'package:ccrlogger/ui/notifiers/settings_notifier.dart';
import 'package:ccrlogger/ui/widgets/plan_settings_panel.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('shows resolved one-line summary collapsed by default',
      (tester) async {
    final settings = SettingsNotifier();
    await settings.load();
    DivePlanSettings? captured;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: PlanSettingsPanel(
          settings: settings,
          overrides: const DivePlanSettings(),
          onChange: (s) => captured = s,
        ),
      ),
    ));
    expect(find.text('30/85'), findsOneWidget,
        reason: 'shows resolved GF in the summary');
    expect(find.text('1.3 / 0.7 / 1.4'), findsOneWidget,
        reason: 'shows resolved bottom/ascent/deco setpoints');
    captured; // not asserted; just keep the closure alive.
  });

  testWidgets('tapping the summary expands the override controls',
      (tester) async {
    final settings = SettingsNotifier();
    await settings.load();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: PlanSettingsPanel(
          settings: settings,
          overrides: const DivePlanSettings(),
          onChange: (_) {},
        ),
      ),
    ));
    await tester.tap(find.byKey(const ValueKey('plan-settings-toggle')));
    await tester.pumpAndSettle();
    expect(find.text('GF Low'), findsOneWidget);
    expect(find.text('GF High'), findsOneWidget);
    expect(find.text('Last stop'), findsOneWidget);
    expect(find.text('Mode'), findsOneWidget);
    expect(find.text('Algorithm'), findsOneWidget);
  });

  testWidgets('selecting VPM-B reveals a Conservatism control and hides GF',
      (tester) async {
    final settings = SettingsNotifier();
    await settings.load();
    DivePlanSettings overrides = const DivePlanSettings();
    await tester.pumpWidget(
      StatefulBuilder(builder: (context, setState) {
        return MaterialApp(
          home: Scaffold(
            body: PlanSettingsPanel(
              settings: settings,
              overrides: overrides,
              onChange: (s) => setState(() => overrides = s),
            ),
          ),
        );
      }),
    );
    await tester.tap(find.byKey(const ValueKey('plan-settings-toggle')));
    await tester.pumpAndSettle();
    // Default = ZHL → GF rows visible, no Conservatism.
    expect(find.text('Conservatism'), findsNothing);
    expect(find.byKey(const ValueKey('gf-low')), findsOneWidget);
    // Tap the VPM-B segment.
    await tester.tap(find.text('VPM-B'));
    await tester.pumpAndSettle();
    expect(overrides.useVpmb, isTrue);
    expect(find.text('Conservatism'), findsOneWidget);
    expect(find.byKey(const ValueKey('vpmb-conservatism')), findsOneWidget);
    expect(find.byKey(const ValueKey('gf-low')), findsNothing);
  });

  testWidgets('the summary says ZHL-16C is used while VPM-B is selected',
      (tester) async {
    final settings = SettingsNotifier();
    await settings.load();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: PlanSettingsPanel(
          settings: settings,
          overrides: const DivePlanSettings(useVpmb: true),
          onChange: (_) {},
        ),
      ),
    ));
    expect(find.textContaining('VPM-B not yet'), findsOneWidget);
    expect(find.textContaining('VPM-B+'), findsNothing);
  });

  testWidgets('switching to OC hides the setpoint rows', (tester) async {
    final settings = SettingsNotifier();
    await settings.load();
    DivePlanMode mode = DivePlanMode.cc;
    await tester.pumpWidget(
      StatefulBuilder(builder: (context, setState) {
        return MaterialApp(
          home: Scaffold(
            body: PlanSettingsPanel(
              settings: settings,
              overrides: const DivePlanSettings(),
              onChange: (_) {},
              mode: mode,
              onModeChange: (m) => setState(() => mode = m),
            ),
          ),
        );
      }),
    );
    await tester.tap(find.byKey(const ValueKey('plan-settings-toggle')));
    await tester.pumpAndSettle();
    expect(find.text('Bottom SP'), findsOneWidget);
    await tester.tap(find.text('OC'));
    await tester.pumpAndSettle();
    expect(mode, DivePlanMode.oc);
    expect(find.text('Bottom SP'), findsNothing);
    expect(find.text('Deco SP'), findsNothing);
  });

  testWidgets('with expanded set, header taps go to onExpandedChanged (#183)',
      (tester) async {
    final settings = SettingsNotifier();
    await settings.load();
    bool? requested;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: PlanSettingsPanel(
          settings: settings,
          overrides: const DivePlanSettings(),
          onChange: (_) {},
          expanded: true,
          onExpandedChanged: (v) => requested = v,
        ),
      ),
    ));
    expect(find.text('GF Low'), findsOneWidget,
        reason: 'open because the caller says so');
    await tester.tap(find.byKey(const ValueKey('plan-settings-toggle')));
    await tester.pumpAndSettle();
    expect(requested, isFalse);
    expect(find.text('GF Low'), findsOneWidget,
        reason: 'stays open until the caller changes expanded');
  });

  testWidgets('a GF above 100 is flagged and not passed on (#183)',
      (tester) async {
    final settings = SettingsNotifier();
    await settings.load();
    DivePlanSettings? captured;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: PlanSettingsPanel(
            settings: settings,
            overrides: const DivePlanSettings(),
            onChange: (s) => captured = s,
            expanded: true,
            onExpandedChanged: (_) {},
          ),
        ),
      ),
    ));
    await tester.enterText(find.byKey(const ValueKey('gf-low')), '350');
    await tester.pump();
    expect(captured, isNull);
    expect(find.text('At most 100'), findsOneWidget);

    await tester.enterText(find.byKey(const ValueKey('gf-low')), '40');
    await tester.pump();
    expect(captured?.gfLow, 40);
    expect(find.text('At most 100'), findsNothing);
  });

  testWidgets('a decimal comma is accepted in a setpoint-depth field (#309)',
      (tester) async {
    final settings = SettingsNotifier();
    await settings.load();
    DivePlanSettings? captured;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: PlanSettingsPanel(
            settings: settings,
            overrides: const DivePlanSettings(),
            onChange: (s) => captured = s,
            expanded: true,
            onExpandedChanged: (_) {},
          ),
        ),
      ),
    ));
    await tester.enterText(
        find.byKey(const ValueKey('deco-sp-switch-depth')), '21,5');
    await tester.pump();
    expect(captured?.decoSwitchDepthMeters, 21.5);
  });

  group('overhead (#417)', () {
    Future<void> pump(WidgetTester tester, SettingsNotifier settings,
        DivePlanSettings Function() get, ValueChanged<DivePlanSettings> set) {
      return tester.pumpWidget(StatefulBuilder(builder: (context, setState) {
        return MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: PlanSettingsPanel(
                settings: settings,
                overrides: get(),
                onChange: (s) => setState(() => set(s)),
                expanded: true,
                onExpandedChanged: (_) {},
              ),
            ),
          ),
        );
      }));
    }

    testWidgets('the switch shows, and the factor only while it is on',
        (tester) async {
      final settings = SettingsNotifier();
      await settings.load();
      var o = const DivePlanSettings();
      await pump(tester, settings, () => o, (s) => o = s);
      expect(find.text('Overhead: exit the way you came in'),
          findsOneWidget);
      expect(find.byKey(const ValueKey('plan-exit-time-factor')),
          findsNothing);
      await tester.tap(find.byKey(const ValueKey('plan-overhead')));
      await tester.pumpAndSettle();
      expect(o.overhead, isTrue);
      expect(find.byKey(const ValueKey('plan-exit-time-factor')),
          findsOneWidget);
    });

    testWidgets('editing the factor updates the overrides, in range only',
        (tester) async {
      final settings = SettingsNotifier();
      await settings.load();
      var o = const DivePlanSettings(overhead: true);
      await pump(tester, settings, () => o, (s) => o = s);
      await tester.enterText(
          find.byKey(const ValueKey('plan-exit-time-factor')), '1,5');
      await tester.pump();
      expect(o.exitTimeFactor, 1.5);
      expect(o.overhead, isTrue);
      await tester.enterText(
          find.byKey(const ValueKey('plan-exit-time-factor')), '3');
      await tester.pump();
      expect(o.exitTimeFactor, 1.5, reason: 'out of range is not passed on');
    });
  });
}
