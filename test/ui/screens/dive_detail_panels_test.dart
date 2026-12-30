/// Pins what the summary header, the profile panel, the stats panel and the
/// bailout panel of the dive detail screen show, and which settings they
/// follow while the screen itself isn't rebuilt.
library;

import 'dart:io';

import 'package:ccrlogger/analysis/bailout/bailout_result.dart'
    show BailoutScenario;
import 'package:ccrlogger/analysis/bailout/overhead_turn.dart';
import 'package:ccrlogger/data/models/equipment.dart';
import 'package:ccrlogger/data/db/database.dart' hide DiveAnnotation;
import 'package:ccrlogger/data/db/dive_annotations_dao.dart';
import 'package:ccrlogger/data/db/dive_dao.dart';
import 'package:ccrlogger/data/db/equipment_dao.dart';
import 'package:ccrlogger/shearwater/parser/dive_parser.dart';
import 'package:ccrlogger/ui/components/hero_stat.dart';
import 'package:ccrlogger/ui/components/stat_tile.dart';
import 'package:ccrlogger/ui/notifiers/settings_notifier.dart';
import 'package:ccrlogger/ui/screens/dive_detail_screen.dart';
import 'package:ccrlogger/ui/screens/fullscreen_chart_screen.dart';
import 'package:ccrlogger/ui/theme/gf_color.dart';
import 'package:ccrlogger/ui/widgets/bailout_section.dart';
import 'package:ccrlogger/ui/widgets/crosshair_overlay.dart';
import 'package:ccrlogger/ui/widgets/crosshair_tooltip.dart';
import 'package:ccrlogger/ui/widgets/profile_chart.dart';
import 'package:ccrlogger/ui/widgets/star_rating.dart';
import 'package:ccrlogger/ui/widgets/trace_segmented_bar.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:subsurface_core/data/models/annotation.dart';
import 'package:subsurface_core/data/models/sample_set.dart';
import 'package:subsurface_core/shearwater/parser/dive_converter.dart';
import 'package:subsurface_core/shearwater/parser/hardware.dart';

import '../../_helpers/libdc_fixture_dives.dart';
import '../../_helpers/powersync_test_helper.dart';

typedef _Seed = ({
  DiveDao dao,
  DiveAnnotationsDao annotationsDao,
  EquipmentDao equipmentDao,
  Dive dive,
  SampleSet samples,
});

// DiveMode of an open-circuit technical dive.
const _openCircuitMode = 1;

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<_Seed> seed(
    WidgetTester tester, {
    ConvertedDive? converted,
    DiveAnnotation Function(String diveId)? annotation,
  }) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(() async => db.close());
    late final _Seed s;
    await tester.runAsync(() async {
      final ps = await openPowerSyncForTest();
      final session = FakeSessionSource()..setUserId('u');
      final dao = DiveDao(db, ps, session);
      final data = File('test/fixtures/dives/dive_718.bin').readAsBytesSync();
      await dao.importDive(
        converted: converted ??
            DiveConverter.convert(
              parsed: ShearwaterDiveParser(model: ShearwaterModel.petrel3)
                  .parse(data),
              dcSerial: 0xB89641E4,
              dcDiveNumber: 718,
              dcModel: ShearwaterModel.petrel3,
            ),
        rawBlob: data,
        parserVersion: 1,
      );
      final dive = (await dao.getAllDives()).single;
      final annotationsDao = DiveAnnotationsDao(ps, session);
      if (annotation != null) await annotationsDao.upsert(annotation(dive.id));
      s = (
        dao: dao,
        annotationsDao: annotationsDao,
        equipmentDao: EquipmentDao(db, ps, session),
        dive: dive,
        samples: (await dao.getSamples(dive.id))!,
      );
    });
    return s;
  }

  Future<SettingsNotifier> pump(WidgetTester tester, _Seed s,
      {Dive? dive, String? annotationsDiveId}) async {
    final settings = SettingsNotifier();
    await tester.runAsync(() async {
      await tester.pumpWidget(MaterialApp(
        home: DiveDetailScreen(
          dive: dive ?? s.dive,
          dao: s.dao,
          annotationsDao: s.annotationsDao,
          equipmentDao: s.equipmentDao,
          settingsNotifier: settings,
          preloadedSamples: s.samples,
          annotationsDiveId: annotationsDiveId,
        ),
      ));
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump();
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pump();
    return settings;
  }

  Future<void> leave(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  }

  ProfileChart chart(WidgetTester tester) =>
      tester.widget(find.byType(ProfileChart));

  List<StatTile> tiles(WidgetTester tester) => tester
      .widgetList<StatTile>(find.byType(StatTile, skipOffstage: false))
      .toList();

  group('stats panel', () {
    for (final openCircuit in [false, true]) {
      testPowerSyncWidgets('tiles of ${openCircuit ? 'an OC' : 'a CCR'} dive',
          (tester) async {
        final s = await seed(tester);
        await pump(tester, s,
            dive: s.dive.copyWith(
                diveMode: openCircuit ? _openCircuitMode : s.dive.diveMode));
        expect([
          for (final t in tiles(tester))
            [t.label, t.value, t.unit, t.hint].join('|'),
        ], [
          'PPO2|1.12|bar|0.59 / 1.55',
          'CNS|26%|null|null',
          'OTU|69|null|null',
          'Temp|9|°C|6 / 14',
          'V-speed|↓10 ↑16|m/min|null',
          'Gas|Tx18/23|null|null',
          'Stack|5:38|null|0:58 · 7:00',
          // Open circuit breathes the mix itself, not the loop.
          openCircuit ? 'Density|4.8|g/L|null' : 'Density|5.0|g/L|null',
          openCircuit ? 'END|28|m|null' : 'END|29|m|null',
          'SurfGF|24|%|null',
          'GF|27|%|null',
        ]);
        await leave(tester);
      });
    }

    testPowerSyncWidgets('the tiles wrap when one row is too narrow', (tester) async {
      final s = await seed(tester);
      addTearDown(tester.view.reset);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1500, 900);
      await pump(tester, s);
      final wrapped = find.ancestor(
          of: find.byType(StatTile, skipOffstage: false),
          matching: find.byType(Wrap, skipOffstage: false));
      expect(wrapped, findsNothing);
      tester.view.physicalSize = const Size(800, 900);
      await tester.pump();
      expect(wrapped, findsWidgets);
      await leave(tester);
    });

    testPowerSyncWidgets('the GF tiles are coloured against the GF high of the dive',
        (tester) async {
      final s = await seed(tester);
      const lowGfHigh = 10;
      await pump(tester, s,
          dive: s.dive.copyWith(gfHigh: const Value(lowGfHigh)));
      final replay = chart(tester).decoReplay!;
      final gf = tiles(tester).firstWhere((t) => t.label == 'GF');
      final expected =
          gfBandColor(replay.maxGf99, gfHigh: lowGfHigh.toDouble());
      // The planner's GF high must give another colour, or this proves
      // nothing.
      expect(
          expected,
          isNot(gfBandColor(replay.maxGf99,
              gfHigh: SettingsNotifier().plannerGfHigh.toDouble())));
      expect(gf.valueColor, expected);
      await leave(tester);
    });
  });

  group('profile panel', () {
    testPowerSyncWidgets('follows the settings while the screen stands still',
        (tester) async {
      final s = await seed(tester);
      final settings = await pump(tester, s,
          dive: s.dive.copyWith(gfHigh: const Value(null)));
      await tester.ensureVisible(find.byType(CrosshairOverlay));
      await tester.pump();
      // At the start of the dive the tooltip has few rows; mid-dive it is too
      // tall for the wide test font.
      final box = tester.getRect(find.byType(CrosshairOverlay));
      final press = await tester.startGesture(
          Offset(box.left + ProfileChartGeometry.leftPad, box.center.dy));
      await tester.pump(const Duration(seconds: 1));
      CrosshairTooltip tooltip() =>
          tester.widget(find.byType(CrosshairTooltip));

      final before = settings.visibleTraces;
      expect(chart(tester).visibleTraces, before);
      expect(tooltip().gfHigh, settings.plannerGfHigh);

      await tester.runAsync(() async {
        await settings.toggleTrace(TraceType.ppo2);
        await settings.setPlannerGfHigh(61);
        await settings.setEndCountsOxygen(!settings.endCountsOxygen);
        await settings.setUseSpeedColoredGraph(!settings.useSpeedColoredGraph);
      });
      await tester.pump();
      expect(settings.visibleTraces, isNot(before));
      expect(chart(tester).visibleTraces, settings.visibleTraces);
      expect(tooltip().visibleTraces, settings.visibleTraces);
      expect(tooltip().gfHigh, 61);
      expect(chart(tester).endCountsOxygen, settings.endCountsOxygen);
      expect(
          chart(tester).useSpeedColoredGraph, settings.useSpeedColoredGraph);
      await press.up();
      await leave(tester);
    });

    testPowerSyncWidgets('a trace switch changes the setting', (tester) async {
      final s = await seed(tester);
      final settings = await pump(tester, s);
      final before = settings.visibleTraces;
      await tester.runAsync(() async => tester
          .widget<TraceSegmentedBar>(find.byType(TraceSegmentedBar))
          .onToggle(TraceType.ppo2));
      expect(settings.visibleTraces, before.difference({TraceType.ppo2}));
      await leave(tester);
    });

    testPowerSyncWidgets('the chart fills a phone in landscape', (tester) async {
      final s = await seed(tester);
      addTearDown(tester.view.reset);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(900, 500);
      await pump(tester, s);
      // The window height less 160 for the bars around it.
      expect(tester.getSize(find.byType(CrosshairOverlay)).height, 340);
      tester.view.physicalSize = const Size(500, 900);
      await tester.pump();
      expect(tester.getSize(find.byType(CrosshairOverlay)).height, 250);
      await leave(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    testPowerSyncWidgets('the chart gets the cells, tanks and mapped cylinders',
        (tester) async {
      final s = await seed(tester);
      late final String cellId;
      late final String cylinderId;
      await tester.runAsync(() async {
        cellId = await s.equipmentDao
            .addCell(slot: 1, installedDate: DateTime(2000));
        final computerId = await s.equipmentDao.upsertDiveComputer(
            vendor: kShearwaterVendor, serial: s.dive.dcSerial, model: 0);
        cylinderId = await s.equipmentDao.addCylinder(
            label: 'Dil 3L',
            role: CylinderRole.diluent,
            volumeLiters: 3,
            workingPressureBar: 232);
        await s.equipmentDao.setPressureMapping(
            diveComputerId: computerId,
            channelIndex: 0,
            cylinderId: cylinderId);
      });
      await pump(tester, s,
          dive: s.dive.copyWith(
              tanksJson: const Value(
                  '[{"slot":0,"usage":3,"name":"DI","serial":0,'
                  '"beginBar":230.0,"endBar":185.0,"maxBar":300,'
                  '"reserveBar":50}]')));
      expect([for (final c in chart(tester).cellsBySlot!.values) c.id],
          [cellId]);
      expect(chart(tester).tanks!.single.name, 'DI');
      expect(chart(tester).mappedCylinders![0]!.id, cylinderId);
      await leave(tester);
    });

    testPowerSyncWidgets('another brand without cell mV gets no cells trace',
        (tester) async {
      final s = await seed(tester, converted: divesoftCcrDive());
      final settings = await pump(tester, s);
      if (!settings.visibleTraces.contains(TraceType.cells)) {
        await tester.runAsync(() => settings.toggleTrace(TraceType.cells));
        await tester.pump();
      }
      expect(chart(tester).visibleTraces,
          settings.visibleTraces.difference({TraceType.cells}));
      await leave(tester);
    });

    testPowerSyncWidgets('marks the turn only with the overhead switch on',
        (tester) async {
      final s = await seed(tester,
          annotation: (id) => DiveAnnotation(
              diveId: id,
              overhead: true,
              createdAt: DateTime(2026),
              updatedAt: DateTime(2026)));
      final turn = findOverheadTurn(
        depthMeters: s.samples.depthMeters,
        setpointBar: s.samples.setpointBar,
        sampleIntervalMs: s.samples.sampleIntervalMs,
      );
      expect(turn, isNotNull);
      await pump(tester, s);
      expect(chart(tester).turnIndex, turn!.sampleIndex);

      tester
          .widget<BailoutSection>(
              find.byType(BailoutSection, skipOffstage: false))
          .onOverheadChanged!(false);
      await tester.pump();
      expect(chart(tester).turnIndex, isNull);
      await leave(tester);
    });

    testPowerSyncWidgets('the fullscreen chart shows the same data', (tester) async {
      final s = await seed(tester);
      await pump(tester, s);
      final inline = chart(tester);
      await tester.ensureVisible(find.byTooltip('Fullscreen'));
      await tester.pump();
      await tester.tap(find.byTooltip('Fullscreen'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      final full = tester.widget<FullscreenChartScreen>(
          find.byType(FullscreenChartScreen));
      expect(full.title, 'Dive #718 profile');
      expect(identical(full.samples, inline.samples), isTrue);
      expect(identical(full.decoReplay, inline.decoReplay), isTrue);
      expect(full.visibleTraces, inline.visibleTraces);
      expect(full.gasMixes, hasLength(inline.gasMixes!.length));
      expect(full.useSpeedColoredGraph, inline.useSpeedColoredGraph);
      expect(full.isCcr, isTrue);
      expect(inline.isCcr, isTrue);
      await leave(tester);
    });
  });

  testPowerSyncWidgets('the summary header shows site, buddies, rating and depths',
      (tester) async {
    final s = await seed(tester,
        annotation: (id) => DiveAnnotation(
            diveId: id,
            siteName: 'Ressel',
            buddies: const ['Alex', 'Sam'],
            rating: 4,
            createdAt: DateTime(2026),
            updatedAt: DateTime(2026)));
    await pump(tester, s,
        dive: s.dive.copyWith(gfLow: const Value(35), gfHigh: const Value(75)));
    // The app bar shows the site and the date in one text.
    expect(find.text('Ressel'), findsOneWidget);
    expect(find.textContaining('Alex, Sam'), findsWidgets);
    expect(find.textContaining('35/75'), findsOneWidget);
    expect(find.text('Not rated'), findsNothing);
    expect(
        tester
            .widgetList<StarRating>(find.byType(StarRating))
            .where((r) => r.readOnly)
            .single
            .value,
        4);
    expect([
      for (final h in tester.widgetList<HeroStat>(find.byType(HeroStat)))
        [h.label, h.value, h.unit].join('|'),
    ], [
      'MAX DEPTH|39.2|m',
      'RUNTIME|57m|null',
      'AVG DEPTH|16.2|m',
    ]);
    await leave(tester);
  });

  testPowerSyncWidgets('the bailout check follows the settings and the buddies',
      (tester) async {
    final s = await seed(tester,
        annotation: (id) => DiveAnnotation(
            diveId: id,
            buddies: const ['Alex', 'Sam'],
            createdAt: DateTime(2026),
            updatedAt: DateTime(2026)));
    final settings = await pump(tester, s);
    BailoutSection section() => tester.widget(
        find.byType(BailoutSection, skipOffstage: false));
    // The diver and two buddies.
    expect(section().teamCarry, hasLength(3));
    final before = section().sacBottom;
    await tester.runAsync(() => settings.setBailoutSacBottom(before + 5));
    await tester.pump();
    expect(section().sacBottom, before + 5);
    await leave(tester);
  });

  testPowerSyncWidgets('the bailout check of a merged dive follows the carry rows of '
      'annotationsDiveId', (tester) async {
    final s = await seed(tester);
    // Like a merged dive: the id on screen has no `dives` row (principle 5).
    await pump(tester, s,
        dive: s.dive.copyWith(id: 'grp'), annotationsDiveId: s.dive.id);
    BailoutScenario scenario() => tester
        .widget<BailoutSection>(
            find.byType(BailoutSection, skipOffstage: false))
        .result!
        .scenario;
    expect(scenario(), BailoutScenario.standardGases);

    await tester.runAsync(() async {
      final cylinderId = await s.equipmentDao.addCylinder(
          label: 'AL80',
          role: CylinderRole.bailout,
          volumeLiters: 11.1,
          workingPressureBar: 207);
      await s.equipmentDao.addBailoutCarry(
          diveId: s.dive.id,
          cylinderId: cylinderId,
          gasMix: '18/45',
          fillPressureBar: 200,
          bailoutOrder: 1);
    });
    // The watch, the read and the rebuild each need a turn.
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        await tester.pump();
      });
    }
    expect(scenario(), BailoutScenario.tanksDefined);
    await leave(tester);
  });
}
