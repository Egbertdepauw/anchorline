import 'dart:io';
import 'dart:math' as math;

import 'package:ccrlogger/analysis/bailout/bailout_inputs.dart';
import 'package:ccrlogger/analysis/bailout/bailout_planner.dart';
import 'package:ccrlogger/analysis/bailout/tank_recommender.dart';
import 'package:ccrlogger/analysis/deco/replay_engine.dart';
import 'package:ccrlogger/analysis/deco/replay_result.dart';
import 'package:ccrlogger/analysis/deco/sample_set_stream.dart';
import 'package:ccrlogger/data/db/database.dart' hide DiveAnnotation;
import 'package:ccrlogger/data/db/dive_annotations_dao.dart';
import 'package:ccrlogger/data/db/dive_cylinder_remap.dart';
import 'package:ccrlogger/data/db/dive_dao.dart';
import 'package:ccrlogger/data/db/equipment_dao.dart';
import 'package:ccrlogger/shearwater/parser/dive_parser.dart';
import 'package:ccrlogger/ui/components/stat_tile.dart';
import 'package:ccrlogger/ui/notifiers/settings_notifier.dart';
import 'package:ccrlogger/ui/screens/dive_detail_pager.dart';
import 'package:ccrlogger/ui/screens/dive_detail_screen.dart';
import 'package:ccrlogger/ui/screens/fullscreen_chart_screen.dart';
import 'package:ccrlogger/ui/widgets/bailout_section.dart';
import 'package:ccrlogger/ui/widgets/crosshair_overlay.dart';
import 'package:ccrlogger/ui/widgets/crosshair_tooltip.dart';
import 'package:ccrlogger/ui/widgets/profile_chart.dart';
import 'package:ccrlogger/ui/widgets/tissue_saturation_heatmap.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart' show PointerScrollEvent;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;
import 'package:subsurface_core/data/models/sample_set.dart';
import 'package:subsurface_core/shearwater/parser/dive_converter.dart';
import 'package:subsurface_core/shearwater/parser/hardware.dart';

import '../../_helpers/powersync_test_helper.dart';

typedef _Seed = ({
  DiveDao dao,
  DiveAnnotationsDao annotationsDao,
  EquipmentDao equipmentDao,
  Dive dive,
  SampleSet samples,
});

// Values unlike the engine's defaults (1.013 bar, 30/85), so that a call
// that leaves one out gives another result.
const _surfaceMbar = 850;
const _gfLow = 40;
const _gfHigh = 70;

const _depthFactor = 3;

// DiveMode of an open-circuit technical dive.
const _openCircuitMode = 1;

const _tabs = [
  (Icons.info_outline, 'Details'),
  (Icons.thermostat_outlined, 'Information'),
  (Icons.photo_library_outlined, 'Media'),
  (Icons.scuba_diving_outlined, 'Equipment'),
];

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<_Seed> seed(WidgetTester tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(() async => db.close());
    late final _Seed s;
    await tester.runAsync(() async {
      final ps = await openPowerSyncForTest();
      final dao = DiveDao(db, ps, FakeSessionSource());
      final data = File('test/fixtures/dives/dive_718.bin').readAsBytesSync();
      await dao.importDive(
        converted: DiveConverter.convert(
          parsed: ShearwaterDiveParser(model: ShearwaterModel.petrel3)
              .parse(data),
          dcSerial: 0xB89641E4,
          dcDiveNumber: 718,
          dcModel: ShearwaterModel.petrel3,
        ),
        rawBlob: data,
        parserVersion: 1,
      );
      final row = (await dao.getAllDives()).single;
      s = (
        dao: dao,
        annotationsDao: DiveAnnotationsDao(ps, FakeSessionSource()),
        equipmentDao: EquipmentDao(db, ps, FakeSessionSource()),
        dive: row,
        samples: (await dao.getSamples(row.id))!,
      );
    });
    return s;
  }

  Future<void> pump(WidgetTester tester, Widget home) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(MaterialApp(home: home));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump();
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pump();
  }

  Future<void> leave(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  }

  DiveDetailScreen screenFor(_Seed s, Dive dive, SettingsNotifier settings) =>
      DiveDetailScreen(
        dive: dive,
        dao: s.dao,
        annotationsDao: s.annotationsDao,
        equipmentDao: s.equipmentDao,
        settingsNotifier: settings,
        preloadedSamples: s.samples,
      );

  for (final algorithm in DecoAlgorithm.values) {
    testPowerSyncWidgets('every deco readout uses the same $algorithm replay',
        (tester) async {
      final s = await seed(tester);
      final samples = s.samples;
      // The fixture is too shallow for the tissue state at the bailout point
      // to change the ascent, so make it a deep dive.
      for (var i = 0; i < samples.sampleCount; i++) {
        samples.depthMeters[i] *= _depthFactor;
      }
      final settings = SettingsNotifier();
      await tester.runAsync(() => settings.setTissueHeatmapExpanded(true));
      final dive = s.dive.copyWith(
        atmosphericPressureMbar: _surfaceMbar,
        gfLow: const Value(_gfLow),
        gfHigh: const Value(_gfHigh),
      );
      await pump(tester, screenFor(s, dive, settings));
      tester
          .widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
          .onChanged!(algorithm.name);
      await tester.pump();

      DecoReplayResult replay({int? trigger}) => DecoReplayEngine().replay(
            diveId: dive.id,
            samples: SampleSetStream(samples),
            gasMixes: decodeStoredMixes(dive.gasMixesJson),
            algorithm: algorithm,
            vpmbConservatism: settings.vpmbConservatism,
            gfLow: _gfLow,
            gfHigh: _gfHigh,
            triggerSampleIdx: trigger,
            surfacePressureBar: _surfaceMbar / 1000,
          );
      final expected = replay();

      final chart =
          tester.widget<ProfileChart>(find.byType(ProfileChart)).decoReplay!;
      expect(chart.surfaceGfFinal, expected.surfaceGfFinal);
      expect(chart.maxGf99, expected.maxGf99);
      expect(chart.ceilingMeters, expected.ceilingMeters);
      // The engine caches on every input but the samples, so one instance
      // means the same arguments.
      final heatmap = tester.widget<TissueSaturationHeatmap>(
          find.byType(TissueSaturationHeatmap, skipOffstage: false));
      expect(identical(heatmap.replay, chart), isTrue);
      final surfGf = tester
          .widgetList<StatTile>(find.byType(StatTile, skipOffstage: false))
          .firstWhere((t) => t.label == 'SurfGF');
      expect(surfGf.value, expected.surfaceGfFinal.round().toString());

      final bailout = tester.widget<BailoutSection>(
          find.byType(BailoutSection, skipOffstage: false));
      final trigger = bailoutTriggerIndex(samples.depthMeters);
      final atTrigger = replay(trigger: trigger);
      Duration ascentFrom(List<double> n2, List<double> he) => planBailout(
            maxDepthMeters: samples.depthMeters.reduce(math.max),
            triggerDepthMeters: samples.depthMeters[trigger],
            recordedDiluent: decodeStoredMixes(
                dive.gasMixesJson)[samples.gasMixIndex[trigger]],
            tissueN2Bar: n2,
            tissueHeBar: he,
            userBailoutTanks: const [],
            userTankVolumesL: const {},
            bailoutCapableDiluent: settings.bailoutCapableDiluent,
            gfLow: _gfLow,
            gfHigh: _gfHigh,
            sacBottom: settings.bailoutSacBottom,
            sacDeco: settings.bailoutSacDeco,
            ascentRateFast: settings.bailoutAscentRateFast,
            ascentRateSlow: settings.bailoutAscentRateSlow,
            availableTanks:
                aluminiumTanks(maxFillBar: settings.aluminiumMaxFillBar),
            decoPpo2Max: settings.plannerDecoPpo2Max,
            reserveBar: settings.bailoutReserveBar,
          ).totalTime;
      final fromTrigger =
          ascentFrom(atTrigger.triggerN2Bar, atTrigger.triggerHeBar);
      // Without the trigger the screen would fall back to these tissues.
      expect(fromTrigger,
          isNot(ascentFrom(expected.peakDepthN2Bar, expected.peakDepthHeBar)));
      expect(bailout.result!.totalTime, fromTrigger);
      await leave(tester);
    });
  }

  testPowerSyncWidgets('the bailout follows the bottom ppO₂ setting (#541)',
      (tester) async {
    final s = await seed(tester);
    for (var i = 0; i < s.samples.sampleCount; i++) {
      s.samples.depthMeters[i] *= _depthFactor;
    }
    final settings = SettingsNotifier();
    await pump(tester, screenFor(s, s.dive, settings));
    DiveGasMix startGas() => tester
        .widget<BailoutSection>(
            find.byType(BailoutSection, skipOffstage: false))
        .result!
        .stops
        .first
        .gas;
    // Tx12/65 is 1.53 bar at this dive's 117 m, over the 1.5 below 65 m.
    expect(startGas().oxygenPercent, 10);
    await tester.runAsync(() => settings.setBailoutBottomPpo2Max(1.6));
    await tester.pump();
    expect(startGas().oxygenPercent, 12);
    await leave(tester);
  });

  group('tabs', () {
    void expectTabs(WidgetTester tester, {required bool labels}) {
      final tabs = tester.widgetList<Tab>(find.byType(Tab)).toList();
      expect([for (final t in tabs) (t.icon! as Icon).icon],
          [for (final (icon, _) in _tabs) icon]);
      expect([for (final t in tabs) t.text],
          [for (final (_, label) in _tabs) labels ? label : null]);
      expect(
          DefaultTabController.of(tester.element(find.byType(TabBar))).length,
          _tabs.length);
      expect(
          tester.widget<TabBarView>(find.byType(TabBarView)).children.length,
          _tabs.length);
    }

    for (final openCircuit in [false, true]) {
      for (final inPager in [false, true]) {
        testPowerSyncWidgets(
            '${openCircuit ? 'OC' : 'CCR'} dive, '
            '${inPager ? 'pager' : 'single screen'}', (tester) async {
          final s = await seed(tester);
          final dive =
              openCircuit ? s.dive.copyWith(diveMode: _openCircuitMode) : s.dive;
          final settings = SettingsNotifier();
          addTearDown(tester.view.reset);
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = const Size(800, 900);
          await pump(
            tester,
            inPager
                ? DiveDetailPager(
                    dives: [dive],
                    initialIndex: 0,
                    diveDao: s.dao,
                    annotationsDao: s.annotationsDao,
                    equipmentDao: s.equipmentDao,
                    settingsNotifier: settings,
                  )
                : screenFor(s, dive, settings),
          );
          expectTabs(tester, labels: true);

          tester.view.physicalSize = const Size(479, 900);
          await tester.pump();
          expectTabs(tester, labels: false);
          await leave(tester);
        });
      }
    }
  });

  group('crosshair and plot edges', () {
    // The plot area starts 40 px from the left and ends 44 px from the right.
    const leftPad = 40.0;
    const rightPad = 44.0;

    Future<void> expectEdges(WidgetTester tester, SampleSet samples) async {
      final box = tester.getRect(find.byType(CrosshairOverlay));
      for (final (x, index) in [
        (box.left + leftPad, 0),
        (box.right - rightPad, samples.sampleCount - 1),
      ]) {
        final press = await tester.startGesture(Offset(x, box.center.dy));
        await tester.pump(const Duration(seconds: 1));
        final tip =
            tester.widget<CrosshairTooltip>(find.byType(CrosshairTooltip));
        expect(tip.sampleIndex, index);
        expect(tip.chartX, closeTo(x - box.left, 1e-6));
        await press.up();
        await tester.pump();
      }
    }

    testPowerSyncWidgets('inline chart', (tester) async {
      final s = await seed(tester);
      await pump(tester, screenFor(s, s.dive, SettingsNotifier()));
      await tester.ensureVisible(find.byType(CrosshairOverlay));
      await tester.pump();
      await expectEdges(tester, s.samples);
      await leave(tester);
    });

    testPowerSyncWidgets('fullscreen chart, and its zoom anchors on the cursor',
        (tester) async {
      final s = await seed(tester);
      await tester.pumpWidget(MaterialApp(
        home: FullscreenChartScreen(
          samples: s.samples,
          visibleTraces: const {},
          title: 'Profile',
          surfacePressureMbar: s.dive.atmosphericPressureMbar,
        ),
      ));
      await expectEdges(tester, s.samples);

      final box = tester.getRect(find.byType(CrosshairOverlay));
      ProfileChart chart() => tester.widget(find.byType(ProfileChart));
      Future<void> zoomIn(double x) async {
        await tester.sendEventToBinding(PointerScrollEvent(
          position: Offset(x, box.center.dy),
          scrollDelta: const Offset(0, -10),
        ));
        await tester.pump();
      }

      // On the left edge of the plot the start stays; on the right the end.
      await zoomIn(box.left + leftPad);
      expect(chart().viewStart, 0);
      expect(chart().viewEnd, closeTo(0.9, 1e-9));
      await zoomIn(box.right - rightPad);
      expect(chart().viewStart, closeTo(0.09, 1e-9));
      expect(chart().viewEnd, closeTo(0.9, 1e-9));
    });
  });
}
