import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:ccrlogger/analysis/breathed_gas_series.dart';
import 'package:ccrlogger/data/db/database.dart';
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix, DiveTank;
import 'package:subsurface_core/data/models/sample_set.dart';
import 'package:subsurface_core/shearwater/parser/dive_converter.dart';
import 'package:ccrlogger/shearwater/parser/dive_parser.dart';
import 'package:subsurface_core/shearwater/parser/hardware.dart';
import 'package:ccrlogger/ui/notifiers/settings_notifier.dart';
import 'package:ccrlogger/ui/widgets/trace_segmented_bar.dart' show TraceType;
import 'package:ccrlogger/ui/theme/active_theme_builder.dart';
import 'package:ccrlogger/ui/theme/app_themes.dart';
import 'package:ccrlogger/ui/theme/tokens.dart';
import 'package:ccrlogger/ui/util/tank_labels.dart';
import 'package:ccrlogger/ui/widgets/profile_chart.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

SampleSet _loadSamples() {
  final data = File('test/fixtures/dives/dive_718.bin').readAsBytesSync();
  final parser = ShearwaterDiveParser(model: ShearwaterModel.petrel3);
  final parsed = parser.parse(data);
  return DiveConverter.convert(
          parsed: parsed,
          dcSerial: 0xB89641E4,
          dcDiveNumber: 718,
          dcModel: ShearwaterModel.petrel3)
      .samples;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('the density and END traces use the given surface pressure',
      (tester) async {
    final samples = _loadSamples();
    // One mix per index the fixture uses; a missing one would give NaN.
    final mixes = List.filled(
      samples.gasMixIndex.reduce(math.max) + 1,
      DiveGasMix(oxygenPercent: 10, heliumPercent: 50, isDiluent: true),
    );
    const altitudeMbar = 850;
    await tester.pumpWidget(MaterialApp(
        home: ProfileChart(
            samples: samples,
            visibleTraces: {TraceType.density, TraceType.end},
            crosshairIndex: null,
            gasMixes: mixes,
            isCcr: true,
            surfacePressureMbar: altitudeMbar)));
    final painter = tester
        .widgetList<CustomPaint>(find.descendant(
            of: find.byType(ProfileChart), matching: find.byType(CustomPaint)))
        .map((c) => c.painter)
        .whereType<ProfileChartPainter>()
        .single;

    BreathedGasSeries at(int mbar) => BreathedGasSeries(
        samples: samples,
        gasMixes: mixes,
        isCcr: true,
        endCountsOxygen: true,
        surfacePressureMbar: mbar);
    expect(painter.densitySeries, at(altitudeMbar).density);
    expect(painter.endSeries, at(altitudeMbar).end);
    expect(painter.densitySeries, isNot(at(1013).density));
    expect(painter.endSeries, isNot(at(1013).end));
  });

  testWidgets('an open ProfileChart repaints in the new palette on a theme switch',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final settings = SettingsNotifier();
    await settings.load();
    final samples = _loadSamples();

    ProfileChartPainter painter() => tester
        .widgetList<CustomPaint>(find.descendant(
            of: find.byType(ProfileChart), matching: find.byType(CustomPaint)))
        .map((c) => c.painter)
        .whereType<ProfileChartPainter>()
        .single;

    await tester.pumpWidget(ActiveThemeBuilder(
      settings: settings,
      enabled: true,
      child: Scaffold(
          body: SizedBox(
              width: 400,
              height: 300,
              child: ProfileChart(
                  samples: samples,
                  visibleTraces: {TraceType.ppo2},
                  crosshairIndex: null))),
      builder: (context, theme, child) =>
          MaterialApp(theme: theme, home: child),
    ));
    final before = painter();
    expect(before.palette, same(AppColors.wreck));

    await settings.setThemeId('catppuccin');
    await tester.pumpAndSettle();

    final after = painter();
    expect(after.palette.surfaceBg,
        AppThemes.byId('catppuccin').palette.surfaceBg);
    expect(after.palette.chartTracePpo2,
        AppThemes.byId('catppuccin').palette.chartTracePpo2);
    expect(before.shouldRepaint(after) || after.shouldRepaint(before), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('ProfileChart renders with real dive data', (tester) async {
    final samples = _loadSamples();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SizedBox(
                width: 360,
                height: 250,
                child: ProfileChart(
                    samples: samples,
                    visibleTraces: {
                      TraceType.ppo2,
                      TraceType.setpoint,
                      TraceType.deco
                    },
                    crosshairIndex: null)))));
    expect(find.byType(ProfileChart), findsOneWidget);
  });

  testWidgets('ProfileChart renders with crosshair', (tester) async {
    final samples = _loadSamples();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SizedBox(
                width: 360,
                height: 250,
                child: ProfileChart(
                    samples: samples,
                    visibleTraces: {TraceType.ppo2},
                    crosshairIndex: 50)))));
    expect(find.byType(ProfileChart), findsOneWidget);
  });

  testWidgets('ProfileChart renders with cells', (tester) async {
    final samples = _loadSamples();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SizedBox(
                width: 360,
                height: 250,
                child: ProfileChart(
                    samples: samples,
                    visibleTraces: {TraceType.ppo2, TraceType.cells},
                    crosshairIndex: null)))));
    expect(find.byType(ProfileChart), findsOneWidget);
  });

  testWidgets('ProfileChart renders with empty traces', (tester) async {
    final samples = _loadSamples();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SizedBox(
                width: 360,
                height: 250,
                child: ProfileChart(
                    samples: samples,
                    visibleTraces: {},
                    crosshairIndex: null)))));
    expect(find.byType(ProfileChart), findsOneWidget);
  });

  testWidgets('ProfileChart renders with waterTemp trace visible',
      (tester) async {
    // Issue #11: the dive's recorded temperature trace should render
    // when TraceType.waterTemp is in visibleTraces. Smoke test — we
    // can't read pixel data from a CustomPainter in widget tests, so
    // we assert the widget tree builds without throwing and finds the
    // chart. Auto-scaling math is exercised by drawing a real dive.
    final samples = _loadSamples();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SizedBox(
                width: 360,
                height: 250,
                child: ProfileChart(
                    samples: samples,
                    visibleTraces: const {TraceType.waterTemp},
                    crosshairIndex: null)))));
    expect(find.byType(ProfileChart), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('ProfileChart renders with speed-coloured graph on',
      (tester) async {
    final samples = _loadSamples();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SizedBox(
                width: 360,
                height: 250,
                child: ProfileChart(
                    samples: samples,
                    visibleTraces: const {},
                    crosshairIndex: null,
                    useSpeedColoredGraph: true)))));
    expect(find.byType(ProfileChart), findsOneWidget);
  });

  testWidgets('ProfileChart renders with speed-coloured graph off',
      (tester) async {
    final samples = _loadSamples();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SizedBox(
                width: 360,
                height: 250,
                child: ProfileChart(
                    samples: samples,
                    visibleTraces: const {},
                    crosshairIndex: null,
                    useSpeedColoredGraph: false)))));
    expect(find.byType(ProfileChart), findsOneWidget);
  });

  testWidgets('shows cell label when cellsBySlot is provided', (tester) async {
    final samples = _loadSamples();
    final now = DateTime.now().millisecondsSinceEpoch;
    final cell1 = OxygenCell(
      id: 'c1',
      slot: 1,
      label: 'Top R-22D',
      installedDate: null,
      retiredDate: null,
      notes: null,
      createdAt: now,
      updatedAt: now,
      deletedAt: null,
      version: 1,
      syncStatus: 0,
    );
    final cell2 = OxygenCell(
      id: 'c2',
      slot: 2,
      label: '',
      installedDate: null,
      retiredDate: null,
      notes: null,
      createdAt: now,
      updatedAt: now,
      deletedAt: null,
      version: 1,
      syncStatus: 0,
    );
    final cellsBySlot = {1: cell1, 2: cell2};

    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SizedBox(
                width: 360,
                height: 250,
                child: ProfileChart(
                    samples: samples,
                    visibleTraces: const {TraceType.cells},
                    crosshairIndex: null,
                    cellsBySlot: cellsBySlot)))));

    expect(find.text('Top R-22D'), findsOneWidget);
    // Empty label falls back to "Slot N".
    expect(find.text('Slot 2'), findsOneWidget);
    // No cell at slot 3 → "—".
    expect(find.text('—'), findsOneWidget);
  });

  test('cellTraceLabelForSlot fallbacks', () {
    expect(cellTraceLabelForSlot(null, 1), '—');
    expect(cellTraceLabelForSlot(const {}, 2), '—');
  });

  testWidgets('renders tank traces and labels them DIL/O2', (tester) async {
    const n = 60;
    final ch0 = Float32List(n);
    final ch1 = Float32List(n);
    for (var i = 0; i < n; i++) {
      ch0[i] = 230.0 - 0.5 * i;
      ch1[i] = 200.0 - 0.7 * i;
    }
    final samples = SampleSet(
      diveId: 't',
      sampleCount: n,
      sampleIntervalMs: 10000,
      depthMeters: Float32List(n),
      temperatureCelsius: Float32List(n),
      ppo2Bar: Float32List(n),
      cellMv0: Float32List(n),
      cellMv1: Float32List(n),
      cellMv2: Float32List(n),
      setpointBar: Float32List(n),
      cns: Float32List(n),
      decoStopDepthMeters: Float32List(n),
      decoTimeSeconds: Int32List(n),
      ttsSeconds: Int32List(n),
      gasMixIndex: Uint8List(n),
      statusFlags: Uint8List(n),
      tankPressuresBar: [ch0, ch1],
    );
    final tanks = [
      DiveTank(
        slot: 0,
        usage: TankUsage.diluent,
        name: '',
        serial: 0,
        beginPressureBar: 230,
        endPressureBar: 200,
        pressureMaxBar: 300,
        pressureReserveBar: 50,
      ),
      DiveTank(
        slot: 1,
        usage: TankUsage.oxygen,
        name: '',
        serial: 0,
        beginPressureBar: 200,
        endPressureBar: 160,
        pressureMaxBar: 300,
        pressureReserveBar: 40,
      ),
    ];

    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SizedBox(
                width: 360,
                height: 250,
                child: ProfileChart(
                    samples: samples,
                    visibleTraces: const {TraceType.tanks},
                    crosshairIndex: null,
                    tanks: tanks)))));
    expect(find.byType(ProfileChart), findsOneWidget);
    expect(find.text('DIL'), findsOneWidget);
    expect(find.text('O2'), findsOneWidget);
  });

  test('tankTraceLabelFor maps usage to compact labels', () {
    DiveTank mk(TankUsage u, {int slot = 0}) => DiveTank(
          slot: slot,
          usage: u,
          name: '',
          serial: 0,
          beginPressureBar: 0,
          endPressureBar: 0,
          pressureMaxBar: 0,
          pressureReserveBar: 0,
        );
    expect(tankTraceLabelFor(mk(TankUsage.diluent)), 'DIL');
    expect(tankTraceLabelFor(mk(TankUsage.oxygen)), 'O2');
    expect(tankTraceLabelFor(mk(TankUsage.sidemount)), 'BO');
    expect(tankTraceLabelFor(mk(TankUsage.none, slot: 4)), 'T4');
  });

  testWidgets(
      'ProfileChart with TraceType.density visible builds without error',
      (tester) async {
    const n = 60;
    final depth = Float32List(n);
    final gasMixIdx = Uint8List(n); // all zeros → mix index 0
    for (var i = 0; i < n; i++) {
      depth[i] = i < 10 ? i * 3.0 : (i < 50 ? 30.0 : (60 - i) * 3.0);
    }
    final samples = SampleSet(
      diveId: 'density-test',
      sampleCount: n,
      sampleIntervalMs: 10000,
      depthMeters: depth,
      temperatureCelsius: Float32List(n),
      ppo2Bar: Float32List(n),
      cellMv0: Float32List(n),
      cellMv1: Float32List(n),
      cellMv2: Float32List(n),
      setpointBar: Float32List(n),
      cns: Float32List(n),
      decoStopDepthMeters: Float32List(n),
      decoTimeSeconds: Int32List(n),
      ttsSeconds: Int32List(n),
      gasMixIndex: gasMixIdx,
      statusFlags: Uint8List(n),
      tankPressuresBar: [],
    );
    final gasMixes = [
      DiveGasMix(oxygenPercent: 21, heliumPercent: 35, isDiluent: true),
    ];

    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SizedBox(
                width: 360,
                height: 250,
                child: ProfileChart(
                    samples: samples,
                    visibleTraces: {TraceType.density},
                    crosshairIndex: null,
                    gasMixes: gasMixes)))));

    expect(tester.takeException(), isNull);
    expect(find.byType(ProfileChart), findsOneWidget);
  });

  testWidgets('ProfileChart with TraceType.end visible builds without error',
      (tester) async {
    const n = 60;
    final depth = Float32List(n);
    final gasMixIdx = Uint8List(n);
    for (var i = 0; i < n; i++) {
      depth[i] = i < 10 ? i * 3.0 : (i < 50 ? 30.0 : (60 - i) * 3.0);
    }
    final samples = SampleSet(
      diveId: 'end-test',
      sampleCount: n,
      sampleIntervalMs: 10000,
      depthMeters: depth,
      temperatureCelsius: Float32List(n),
      ppo2Bar: Float32List(n),
      cellMv0: Float32List(n),
      cellMv1: Float32List(n),
      cellMv2: Float32List(n),
      setpointBar: Float32List(n),
      cns: Float32List(n),
      decoStopDepthMeters: Float32List(n),
      decoTimeSeconds: Int32List(n),
      ttsSeconds: Int32List(n),
      gasMixIndex: gasMixIdx,
      statusFlags: Uint8List(n),
      tankPressuresBar: [],
    );
    final gasMixes = [
      DiveGasMix(oxygenPercent: 21, heliumPercent: 35, isDiluent: true),
    ];

    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SizedBox(
                width: 360,
                height: 250,
                child: ProfileChart(
                    samples: samples,
                    visibleTraces: {TraceType.end},
                    crosshairIndex: null,
                    gasMixes: gasMixes,
                    endCountsOxygen: false)))));

    expect(tester.takeException(), isNull);
    expect(find.byType(ProfileChart), findsOneWidget);
  });

  test('shouldRepaint detects changes', () {
    final samples = _loadSamples();
    final p1 = ProfileChartPainter(
        samples: samples,
        visibleTraces: {TraceType.ppo2},
        crosshairIndex: null,
        palette: AppColors.wreck);
    final p2 = ProfileChartPainter(
        samples: samples,
        visibleTraces: {TraceType.ppo2, TraceType.cells},
        crosshairIndex: null,
        palette: AppColors.wreck);
    final p3 = ProfileChartPainter(
        samples: samples,
        visibleTraces: {TraceType.ppo2},
        crosshairIndex: 10,
        palette: AppColors.wreck);
    final p4 = ProfileChartPainter(
        samples: samples,
        visibleTraces: {TraceType.ppo2},
        crosshairIndex: null,
        palette: AppColors.wreck,
        useSpeedColoredGraph: false);
    expect(p1.shouldRepaint(p2), isTrue);
    expect(p1.shouldRepaint(p3), isTrue);
    expect(p1.shouldRepaint(p4), isTrue);
    expect(p1.shouldRepaint(p1), isFalse);
  });

  test('shouldRepaint detects a palette change', () {
    final samples = _loadSamples();
    final wreck = ProfileChartPainter(
        samples: samples,
        visibleTraces: {TraceType.ppo2},
        crosshairIndex: null,
        palette: AppColors.wreck);
    final catppuccin = ProfileChartPainter(
        samples: samples,
        visibleTraces: {TraceType.ppo2},
        crosshairIndex: null,
        palette: AppThemes.byId('catppuccin').palette);
    expect(wreck.shouldRepaint(catppuccin), isTrue);
    expect(catppuccin.shouldRepaint(catppuccin), isFalse);
  });

  testWidgets('ProfileChart hands the active palette to its painter',
      (tester) async {
    final samples = _loadSamples();
    final theme = AppThemes.byId('ethereal');
    await tester.pumpWidget(MaterialApp(
        theme: theme.themeData,
        home: Scaffold(
            body: SizedBox(
                width: 400,
                height: 300,
                child: ProfileChart(
                    samples: samples,
                    visibleTraces: {TraceType.ppo2},
                    crosshairIndex: null)))));

    final painters = tester
        .widgetList<CustomPaint>(find.descendant(
            of: find.byType(ProfileChart), matching: find.byType(CustomPaint)))
        .map((c) => c.painter)
        .whereType<ProfileChartPainter>()
        .toList();
    expect(painters, hasLength(1));
    expect(painters.single.palette, same(theme.palette));
    expect(tester.takeException(), isNull);
  });
}
