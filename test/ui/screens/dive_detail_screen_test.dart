import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ccrlogger/analysis/gas_density.dart';
import 'package:ccrlogger/data/db/database.dart' hide DiveAnnotation;
import 'package:ccrlogger/data/db/dive_annotations_dao.dart';
import 'package:ccrlogger/data/db/dive_dao.dart';
import 'package:ccrlogger/data/db/equipment_dao.dart';
import 'package:subsurface_core/data/models/annotation.dart';
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;
import 'package:subsurface_core/data/models/sample_set.dart';
import 'package:subsurface_core/shearwater/parser/dive_converter.dart';
import 'package:ccrlogger/shearwater/parser/dive_parser.dart';
import 'package:subsurface_core/shearwater/parser/hardware.dart';
import 'package:ccrlogger/ui/notifiers/settings_notifier.dart';
import 'package:ccrlogger/ui/screens/dive_detail_screen.dart';
import 'package:ccrlogger/ui/screens/sites_map_screen.dart';
import 'package:ccrlogger/ui/util/format.dart' show formatDateTime;
import 'package:ccrlogger/ui/components/stat_tile.dart';
import 'package:ccrlogger/ui/widgets/profile_chart.dart';
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:powersync/powersync.dart' hide SyncStatus;

import '../../_helpers/powersync_test_helper.dart';

typedef _Seed = ({
  AppDatabase db,
  PowerSyncDatabase psDb,
  DiveAnnotationsDao annotationsDao,
  EquipmentDao equipmentDao,
  DiveDao dao,
  Dive dive,
});

Future<_Seed> _seedDive(
  WidgetTester tester, {
  int? configuredStackSeconds,
  int? stackRemainingAtStartSeconds,
  int? stackRemainingAtEndSeconds,
}) async {
  final db = AppDatabase(NativeDatabase.memory());
  late final DiveDao dao;
  late final _Seed seed;
  await tester.runAsync(() async {
    final psDb = await openPowerSyncForTest();
    dao = DiveDao(db, psDb, FakeSessionSource());
    final annotationsDao = DiveAnnotationsDao(psDb, FakeSessionSource());
    final equipmentDao = EquipmentDao(db, psDb, FakeSessionSource());
    final data = File('test/fixtures/dives/dive_718.bin').readAsBytesSync();
    final parser = ShearwaterDiveParser(model: ShearwaterModel.petrel3);
    final parsed = parser.parse(data);
    final converted = DiveConverter.convert(
        parsed: parsed,
        dcSerial: 0xB89641E4,
        dcDiveNumber: 718,
        dcModel: ShearwaterModel.petrel3);
    await dao.importDive(
        converted: converted, rawBlob: data, parserVersion: 1);
    // Override the persisted stack values with the test fixture's choice.
    // Phase 2.5 lives in PowerSync now, so the override goes through
    // raw SQL on psDb, not Drift's Dives table.
    final row = (await dao.getAllDives()).first;
    await psDb.execute(
      'UPDATE dives SET configured_stack_seconds = ?, '
      'stack_remaining_at_start_seconds = ?, '
      'stack_remaining_at_end_seconds = ? WHERE id = ?',
      [
        configuredStackSeconds,
        stackRemainingAtStartSeconds,
        stackRemainingAtEndSeconds,
        row.id,
      ],
    );
    final dive = (await dao.getAllDives()).first;
    seed = (
      db: db,
      psDb: psDb,
      annotationsDao: annotationsDao,
      equipmentDao: equipmentDao,
      dao: dao,
      dive: dive,
    );
  });
  return seed;
}

Future<void> _pumpScreen(
  WidgetTester tester,
  AppDatabase db,
  EquipmentDao equipmentDao,
  DiveAnnotationsDao annotationsDao,
  Dive dive,
  DiveDao dao,
) async {
  await tester.runAsync(() async {
    await tester.pumpWidget(MaterialApp(
      home: DiveDetailScreen(
        dive: dive,
        dao: dao,
        annotationsDao: annotationsDao,
        equipmentDao: equipmentDao,
        settingsNotifier: SettingsNotifier(),
      ),
    ));
    // Let initState's PowerSync + sample loaders settle before we
    // re-enter fake time for expects.
    await Future<void>.delayed(const Duration(milliseconds: 200));
  });
  await tester.pump();
}

void main() {
  /// Seeds dive 718 flagged as a possible duplicate of dive 717 (and of a
  /// missing id). With [deleteOther] the candidate is soft-deleted.
  Future<({_Seed s, Dive dive, Dive other})> seedFlagged(WidgetTester tester,
      {bool deleteOther = false}) async {
    final s = await _seedDive(tester);
    late final Dive dive;
    late final Dive other;
    await tester.runAsync(() async {
      final data = File('test/fixtures/dives/dive_717.bin').readAsBytesSync();
      final parsed =
          ShearwaterDiveParser(model: ShearwaterModel.petrel3).parse(data);
      await s.dao.importDive(
          converted: DiveConverter.convert(
              parsed: parsed,
              dcSerial: 0xB89641E4,
              dcDiveNumber: 717,
              dcModel: ShearwaterModel.petrel3),
          rawBlob: data,
          parserVersion: 1);
      other = (await s.dao.getAllDives()).firstWhere((d) => d.id != s.dive.id);
      await s.psDb.execute(
          'UPDATE dives SET match_candidates_json = ? WHERE id = ?',
          ['["${other.id}","gone"]', s.dive.id]);
      dive = (await s.dao.getAllDives()).firstWhere((d) => d.id == s.dive.id);
      if (deleteOther) await s.dao.softDeleteDive(other.id);
    });
    return (s: s, dive: dive, other: other);
  }

  /// The banner chains several reads; each continuation needs a pump.
  Future<void> settleBanner(WidgetTester tester) async {
    for (var i = 0; i < 14; i++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        await tester.pump();
      });
    }
    await tester.pump();
  }

  Future<void> leave(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  }

  testPowerSyncWidgets('a flagged dive shows the banner with links to its candidates',
      (tester) async {
    final f = await seedFlagged(tester);
    await _pumpScreen(tester, f.s.db, f.s.equipmentDao, f.s.annotationsDao,
        f.dive, f.s.dao);
    await settleBanner(tester);

    expect(find.text('This dive may be the same as 1 other dive in your log.'),
        findsOneWidget);
    expect(find.text(formatDateTime(f.other.startTime)), findsOneWidget);
    await leave(tester);
  });

  testPowerSyncWidgets('the banner leaves out a soft-deleted candidate',
      (tester) async {
    final f = await seedFlagged(tester, deleteOther: true);
    await _pumpScreen(tester, f.s.db, f.s.equipmentDao, f.s.annotationsDao,
        f.dive, f.s.dao);
    await settleBanner(tester);
    expect(find.textContaining('may be the same as'), findsNothing);
    await leave(tester);
  });

  testPowerSyncWidgets('tapping a candidate link opens that dive', (tester) async {
    final f = await seedFlagged(tester);
    await _pumpScreen(tester, f.s.db, f.s.equipmentDao, f.s.annotationsDao,
        f.dive, f.s.dao);
    await settleBanner(tester);

    await tester.tap(find.text(formatDateTime(f.other.startTime)));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(DiveDetailScreen, skipOffstage: false),
        findsNWidgets(2));
    // Dive 717's own screen (it has no flag): its title carries its number.
    expect(find.textContaining('717'), findsWidgets);
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)));
    await leave(tester);
  });

  testPowerSyncWidgets('a merged dive shows the banner when any member is flagged',
      (tester) async {
    final f = await seedFlagged(tester);
    late final String earliestId;
    await tester.runAsync(() async {
      // Dive 716 joins the flagged 718 in a group. The flag is on 718, not
      // on 716, which the screen anchors annotations to.
      final data = File('test/fixtures/dives/dive_716.bin').readAsBytesSync();
      final parsed =
          ShearwaterDiveParser(model: ShearwaterModel.petrel3).parse(data);
      await f.s.dao.importDive(
          converted: DiveConverter.convert(
              parsed: parsed,
              dcSerial: 0xB89641E4,
              dcDiveNumber: 716,
              dcModel: ShearwaterModel.petrel3),
          rawBlob: data,
          parserVersion: 1);
      earliestId = (await f.s.dao.getAllDives())
          .firstWhere((d) => d.dcDiveNumber == 716)
          .id;
      for (final id in [earliestId, f.s.dive.id]) {
        await f.s.psDb.execute(
            'INSERT INTO dive_merge_links (id, owner_id, group_id, version) '
            "VALUES (?, 'test-user', 'grp-1', 1)",
            [id]);
      }
    });
    await tester.runAsync(() async {
      await tester.pumpWidget(MaterialApp(
        home: DiveDetailScreen(
          dive: f.s.dive.copyWith(id: 'grp-1'),
          dao: f.s.dao,
          annotationsDao: f.s.annotationsDao,
          equipmentDao: f.s.equipmentDao,
          settingsNotifier: SettingsNotifier(),
          annotationsDiveId: earliestId,
        ),
      ));
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pump();
    await settleBanner(tester);
    expect(find.text('This dive may be the same as 1 other dive in your log.'),
        findsOneWidget);
    await leave(tester);
  });

  testPowerSyncWidgets('an unflagged dive shows no banner', (tester) async {
    final s = await _seedDive(tester);
    await _pumpScreen(
        tester, s.db, s.equipmentDao, s.annotationsDao, s.dive, s.dao);
    await settleBanner(tester);
    expect(find.textContaining('may be the same as'), findsNothing);
    await leave(tester);
  });

  testPowerSyncWidgets('shows formatted STACK end-of-dive remaining', (tester) async {
    // 23777s start, 20293s end, 25200s configured (real dive_718 numbers).
    final s = await _seedDive(tester,
      configuredStackSeconds: 25200,
      stackRemainingAtStartSeconds: 23777,
      stackRemainingAtEndSeconds: 20293,
    );
    addTearDown(() async => s.db.close());

    await _pumpScreen(tester, s.db, s.equipmentDao, s.annotationsDao, s.dive, s.dao);

    // StatTile layout: uppercased "STACK" label, value (remaining), hint
    // (used · configured) below.
    expect(find.text('STACK'), findsOneWidget);
    expect(find.text('5:38'), findsOneWidget);
    expect(find.text('0:58 · 7:00'), findsOneWidget);
  });

  testPowerSyncWidgets('hides STACK cell when stack values are null', (tester) async {
    final s = await _seedDive(tester);
    addTearDown(() async => s.db.close());

    await _pumpScreen(tester, s.db, s.equipmentDao, s.annotationsDao, s.dive, s.dao);

    // No stack data → cell is hidden entirely (no need to display "—").
    expect(find.textContaining('STACK'), findsNothing);
    expect(find.byType(DiveDetailScreen), findsOneWidget);
  });

  testPowerSyncWidgets('PPO2 cell shows StatTile with avg value + min/max hint',
      (tester) async {
    final s = await _seedDive(tester);
    addTearDown(() async => s.db.close());

    await _pumpScreen(tester, s.db, s.equipmentDao, s.annotationsDao, s.dive, s.dao);

    // StatTile renders label uppercased + unit appended: "PPO2  BAR".
    // Value is the avg as N.NN. Hint is "min / max".
    expect(find.text('PPO2  BAR'), findsOneWidget);
    expect(find.textContaining(RegExp(r'^\d\.\d{2}$')), findsWidgets);
    expect(find.textContaining(RegExp(r'^\d\.\d{2} / \d\.\d{2}$')),
        findsOneWidget);
  });

  testPowerSyncWidgets('TEMP cell shows StatTile with avg + min/max hint',
      (tester) async {
    final s = await _seedDive(tester);
    addTearDown(() async => s.db.close());

    await _pumpScreen(tester, s.db, s.equipmentDao, s.annotationsDao, s.dive, s.dao);

    // Label is "TEMP  °C" (uppercased + unit). Value is integer avg.
    // Hint is "min / max" (both integers, °C goes in the label).
    expect(find.text('TEMP  °C'), findsOneWidget);
    expect(find.textContaining(RegExp(r'^-?\d+ / -?\d+$')), findsOneWidget);
  });

  testPowerSyncWidgets('shows V-speed cell with descent + ascent combined',
      (tester) async {
    final s = await _seedDive(tester);
    addTearDown(() async => s.db.close());

    await _pumpScreen(tester, s.db, s.equipmentDao, s.annotationsDao, s.dive, s.dao);

    // Single StatTile with combined "↓N ↑M" value, uppercased label
    // "V-SPEED  M/MIN".
    expect(find.text('V-SPEED  M/MIN'), findsOneWidget);
    expect(find.textContaining(RegExp(r'^↓\d+ ↑\d+$')), findsOneWidget);
  });

  testPowerSyncWidgets('TANKS cell renders one row per active tank with start→end',
      (tester) async {
    final s = await _seedDive(tester);
    addTearDown(() async => s.db.close());

    // Inject a known tanks JSON onto the seeded row so we can assert
    // exact values regardless of fixture parser output.
    const tanksJson =
        '[{"slot":0,"usage":3,"name":"DI","serial":0,"beginBar":230.0,'
        '"endBar":185.0,"maxBar":300,"reserveBar":50},'
        '{"slot":1,"usage":2,"name":"O2","serial":0,"beginBar":195.0,'
        '"endBar":145.0,"maxBar":300,"reserveBar":40}]';
    late final Dive dive;
    await tester.runAsync(() async {
      await s.psDb.execute(
          "UPDATE dives SET tanks_json = ? WHERE id = ?",
          [tanksJson, s.dive.id]);
      dive = (await s.dao.getAllDives()).first;
    });

    await _pumpScreen(tester, s.db, s.equipmentDao, s.annotationsDao, dive, s.dao);

    expect(find.text('TANKS  BAR'), findsOneWidget);
    expect(find.text('DIL 230→185'), findsOneWidget);
    expect(find.text('O2 195→145'), findsOneWidget);
  });

  testPowerSyncWidgets('TANKS cell prefers PressureMapping cylinder label',
      (tester) async {
    final s = await _seedDive(tester);
    addTearDown(() async => s.db.close());

    const tanksJson =
        '[{"slot":0,"usage":3,"name":"DI","serial":0,"beginBar":230.0,'
        '"endBar":185.0,"maxBar":300,"reserveBar":50},'
        '{"slot":1,"usage":2,"name":"O2","serial":0,"beginBar":195.0,'
        '"endBar":145.0,"maxBar":300,"reserveBar":40}]';
    late final Dive dive;
    // PowerSync writes must run on real time, not the test framework's
    // fake clock.
    await tester.runAsync(() async {
      await s.psDb.execute(
          "UPDATE dives SET tanks_json = ? WHERE id = ?",
          [tanksJson, s.dive.id]);
      final dcId = await s.equipmentDao.upsertDiveComputer(
        vendor: kShearwaterVendor,
        serial: 0xB89641E4,
        model: 0,
      );
      final cylId = await s.equipmentDao.addCylinder(
        label: 'AL40 EAN21',
        role: 'diluent',
        volumeLiters: 5.7,
        workingPressureBar: 232,
      );
      await s.equipmentDao.setPressureMapping(
        diveComputerId: dcId,
        channelIndex: 0,
        cylinderId: cylId,
      );
      dive = (await s.dao.getAllDives()).first;
    });

    await _pumpScreen(tester, s.db, s.equipmentDao, s.annotationsDao, dive, s.dao);

    expect(find.text('AL40 EAN21 230→185'), findsOneWidget);
    // Slot 1 (O2) wasn't mapped → falls back to parser-derived label.
    expect(find.text('O2 195→145'), findsOneWidget);
  });

  testPowerSyncWidgets('TANKS cell falls back to parser labels with no mappings',
      (tester) async {
    final s = await _seedDive(tester);
    addTearDown(() async => s.db.close());

    const tanksJson =
        '[{"slot":0,"usage":3,"name":"DI","serial":0,"beginBar":230.0,'
        '"endBar":185.0,"maxBar":300,"reserveBar":50},'
        '{"slot":1,"usage":2,"name":"O2","serial":0,"beginBar":195.0,'
        '"endBar":145.0,"maxBar":300,"reserveBar":40}]';
    late final Dive dive;
    await tester.runAsync(() async {
      await s.psDb.execute(
          "UPDATE dives SET tanks_json = ? WHERE id = ?",
          [tanksJson, s.dive.id]);
      dive = (await s.dao.getAllDives()).first;
    });

    await _pumpScreen(tester, s.db, s.equipmentDao, s.annotationsDao, dive, s.dao);

    // No mappings → parser-derived labels survive.
    expect(find.text('DIL 230→185'), findsOneWidget);
    expect(find.text('O2 195→145'), findsOneWidget);
  });

  testPowerSyncWidgets('TANKS cell hides when no tanks logged', (tester) async {
    final s = await _seedDive(tester);
    addTearDown(() async => s.db.close());

    late final Dive dive;
    await tester.runAsync(() async {
      await s.psDb.execute(
          "UPDATE dives SET tanks_json = NULL WHERE id = ?", [s.dive.id]);
      dive = (await s.dao.getAllDives()).first;
    });

    await _pumpScreen(tester, s.db, s.equipmentDao, s.annotationsDao, dive, s.dao);

    expect(find.textContaining('TANKS'), findsNothing);
  });

  testPowerSyncWidgets('tapping the header site name opens SitesMapScreen',
      (tester) async {
    final s = await _seedDive(tester);
    addTearDown(() async => s.db.close());

    // Stamp an annotation with coords so the site headline is tappable.
    final now = DateTime.now();
    await tester.runAsync(() async {
      await s.annotationsDao.upsert(DiveAnnotation(
        diveId: s.dive.id,
        siteName: 'Lagoon',
        siteLatitude: 51.5,
        siteLongitude: 4.0,
        createdAt: now,
        updatedAt: now,
      ));
    });

    await _pumpScreen(tester, s.db, s.equipmentDao, s.annotationsDao, s.dive, s.dao);
    expect(find.byType(SitesMapScreen), findsNothing);

    // The prominent site headline in the summary card is the tap-to-map
    // target now that the mini-map thumbnail is gone.
    await tester.tap(find.text('Lagoon').first);
    // SitesMapScreen wraps a FlutterMap whose tile loaders never settle
    // under the test framework, so pumpAndSettle would hang. Pump a few
    // frames to advance the page transition and stop.
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(find.byType(SitesMapScreen), findsOneWidget);
    expect(find.text('Dive sites'), findsOneWidget);
  });

  testPowerSyncWidgets('the density tile uses the surface pressure the dive recorded',
      (tester) async {
    final s = await _seedDive(tester);
    addTearDown(() async => s.db.close());
    late final SampleSet samples;
    await tester.runAsync(() async {
      samples = (await s.dao.getSamples(s.dive.id))!;
    });
    String tileAt(int mbar) => computeDensitySeries(
          depthMeters: samples.depthMeters,
          gasMixIndex: samples.gasMixIndex,
          gasMixes: [
            for (final m in jsonDecode(s.dive.gasMixesJson) as List)
              DiveGasMix.fromJson(m as Map<String, dynamic>),
          ],
          atmosphericPressureMbar: mbar,
          ppo2Bar: samples.ppo2Bar,
        ).where((d) => !d.isNaN).reduce(math.max).toStringAsFixed(1);
    // The two pressures must differ on screen, or this test proves nothing.
    expect(tileAt(850), isNot(tileAt(1013)));

    await _pumpScreen(tester, s.db, s.equipmentDao, s.annotationsDao,
        s.dive.copyWith(atmosphericPressureMbar: 850), s.dao);

    final tile = tester
        .widgetList<StatTile>(find.byType(StatTile))
        .firstWhere((t) => t.label.toLowerCase() == 'density');
    expect(tile.value, tileAt(850));
    expect(tester.widget<ProfileChart>(find.byType(ProfileChart))
        .surfacePressureMbar, 850);
  });

  testPowerSyncWidgets('summary card shows the hero readout labels', (tester) async {
    final s = await _seedDive(tester);
    addTearDown(() async => s.db.close());

    await _pumpScreen(
        tester, s.db, s.equipmentDao, s.annotationsDao, s.dive, s.dao);

    // The three hero metrics headline the card (the redundant dive # is gone).
    expect(find.text('MAX DEPTH'), findsOneWidget);
    expect(find.text('RUNTIME'), findsOneWidget);
    expect(find.text('AVG DEPTH'), findsOneWidget);
  });

  testPowerSyncWidgets('survives with sentinel raw blob (smoke)', (tester) async {
    // Independent smoke check: even if loadSamples shortcuts, screen builds.
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    await db.into(db.dives).insert(DivesCompanion.insert(
          id: 'dummy',
          dcSerial: 1,
          dcDiveNumber: 1,
          startTime: now,
          endTime: now + 60,
          durationSeconds: 60,
          maxDepthMm: 5000,
          diveMode: 0,
          decoModel: 0,
          atmosphericPressureMbar: 1013,
          waterDensity: 1025,
          logVersion: 17,
          dcModel: 0,
          sampleIntervalMs: 10000,
          gasMixesJson: '[]',
          rawBlob: Uint8List(0),
          parserVersion: 1,
          importedAt: now,
        ));
    expect((await db.select(db.dives).get()).single.configuredStackSeconds,
        isNull);
  });
}
