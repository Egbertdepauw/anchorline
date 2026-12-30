import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ccrlogger/analysis/merge/merged_sample_builder.dart';
import 'package:ccrlogger/data/db/database.dart' hide DiveAnnotation;
import 'package:ccrlogger/data/db/dive_annotations_dao.dart';
import 'package:ccrlogger/data/db/dive_dao.dart';
import 'package:ccrlogger/data/db/equipment_dao.dart';
import 'package:ccrlogger/shearwater/parser/dive_parser.dart';
import 'package:ccrlogger/ui/notifiers/dive_annotations_notifier.dart';
import 'package:ccrlogger/ui/notifiers/settings_notifier.dart';
import 'package:ccrlogger/ui/screens/dive_detail_screen.dart';
import 'package:ccrlogger/ui/widgets/bailout_section.dart';
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:subsurface_core/data/models/annotation.dart';
import 'package:subsurface_core/data/models/sample_set.dart';
import 'package:subsurface_core/shearwater/parser/dive_converter.dart';
import 'package:subsurface_core/shearwater/parser/hardware.dart';

import '../../_helpers/powersync_test_helper.dart';

/// A CCR dive of 40 min at 10 s samples with [base]'s id: down to 30 m, a
/// plateau, a turn at 20 min and the same way back. With [outAndBack] false
/// it is a plain bounce instead, with nothing that mirrors.
/// With [flat] it is 40 min in a passage at 18 m, which shows no turn.
SampleSet _syntheticDive(SampleSet base,
    {bool outAndBack = true, bool flat = false}) {
  // The bounce is 5 min long: under the 6 min a turn needs.
  final n = outAndBack ? 240 : 30;
  Float32List f(double Function(int) g) =>
      Float32List.fromList([for (var i = 0; i < n; i++) g(i)]);
  double half(double min) {
    if (min < 8) return 30 * min / 8;
    if (min < 15) return 30;
    return 30 - 10 * (min - 15) / 5;
  }

  double depth(int i) {
    final min = i * 10 / 60;
    if (flat) return math.min(18, 9 * math.min(min, 40 - min));
    if (!outAndBack) {
      return min < 5 ? 6.0 * min : (min < 15 ? 30.0 : 30.0 - 2.0 * (min - 15));
    }
    return min <= 20 ? half(min) : half(40 - min);
  }

  return SampleSet(
    diveId: base.diveId,
    sampleCount: n,
    sampleIntervalMs: 10000,
    depthMeters: f((i) => depth(i).clamp(0.0, 60.0)),
    temperatureCelsius: f((_) => 15),
    ppo2Bar: f((_) => 1.3),
    cellMv0: f((_) => 50),
    cellMv1: f((_) => 50),
    cellMv2: f((_) => 50),
    setpointBar: f((_) => 1.3),
    cns: f((_) => 0),
    decoStopDepthMeters: f((_) => 0),
    decoTimeSeconds: Int32List(n),
    ttsSeconds: Int32List(n),
    gasMixIndex: Uint8List(n),
    statusFlags: Uint8List(n),
  );
}

void main() {
  late DiveAnnotationsDao annDao;
  late String firstId;
  DiveAnnotationsNotifier? notifier;

  setUp(() => notifier = null);

  Future<void> pump(
    WidgetTester tester, {
    bool outAndBack = true,
    bool flat = false,
    bool storedOverhead = false,
    bool merged = false,
    bool siteOnEarlierDive = false,
  }) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await tester.runAsync(() async {
      final ps = await openPowerSyncForTest();
      final session = FakeSessionSource()..setUserId('u');
      final dao = DiveDao(db, ps, session);
      for (final num in [716, 717]) {
        final data =
            File('test/fixtures/dives/dive_$num.bin').readAsBytesSync();
        final parsed =
            ShearwaterDiveParser(model: ShearwaterModel.petrel3).parse(data);
        await dao.importDive(
            converted: DiveConverter.convert(
              parsed: parsed,
              dcSerial: 0xB89641E4,
              dcDiveNumber: num,
              dcModel: ShearwaterModel.petrel3,
            ),
            rawBlob: data,
            parserVersion: 1);
      }
      final all = await dao.getAllDives()
        ..sort((a, b) => a.startTime.compareTo(b.startTime));
      final first = all.first;
      firstId = first.id;
      annDao = DiveAnnotationsDao(ps, session);
      if (storedOverhead) {
        final now = DateTime.now();
        await annDao.upsert(DiveAnnotation(
            diveId: first.id,
            overhead: true,
            createdAt: now,
            updatedAt: now));
      }
      if (siteOnEarlierDive) {
        // The first dive has the switch on at a site; the second is opened.
        final now = DateTime.now();
        await annDao.upsert(DiveAnnotation(
            diveId: first.id,
            siteName: 'Ressel',
            overhead: true,
            createdAt: now,
            updatedAt: now));
        notifier = DiveAnnotationsNotifier(
            annDao, EquipmentDao(db, ps, session));
        await notifier!.load(all.last.id);
      }
      var dive = siteOnEarlierDive ? all.last : first;
      SampleSet samples =
          _syntheticDive((await dao.getSamples(first.id))!,
              outAndBack: outAndBack, flat: flat);
      String? annotationsId;
      if (merged) {
        final members = <MergeMember>[
          for (final d in all) (dive: d, samples: (await dao.getSamples(d.id))!)
        ];
        final m = buildMergedDive(mergedId: 'grp', members: members);
        dive = m.dive;
        samples = m.samples;
        annotationsId = first.id;
      }
      await tester.pumpWidget(MaterialApp(
        home: DiveDetailScreen(
          dive: dive,
          preloadedSamples: samples,
          dao: dao,
          annotationsDao: annDao,
          equipmentDao: EquipmentDao(db, ps, session),
          settingsNotifier: SettingsNotifier(),
          annotationsDiveId: annotationsId,
          annotationsNotifier: notifier,
        ),
      ));
      await Future<void>.delayed(const Duration(milliseconds: 500));
    });
    await tester.pump();
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pump();
  }

  BailoutSection section(WidgetTester tester) => tester
      .widgetList<BailoutSection>(
          find.byType(BailoutSection, skipOffstage: false))
      .first;

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.pump();
  }

  testPowerSyncWidgets('overhead off: the switch shows and there are no overhead lines',
      (tester) async {
    await pump(tester);
    final s = section(tester);
    expect(s.overhead, isFalse);
    expect(s.overheadNoTurn, isFalse);
    expect(s.result!.routeDuration, isNull);
    expect(find.byKey(const Key('overhead-switch'), skipOffstage: false),
        findsOneWidget);
    expect(find.textContaining('Overhead exit from the turn',
            skipOffstage: false),
        findsNothing);
    await unmount(tester);
  });

  testPowerSyncWidgets('overhead on: the exit starts at the turn and follows a route',
      (tester) async {
    await pump(tester, storedOverhead: true);
    final s = section(tester);
    expect(s.overhead, isTrue);
    expect(s.overheadTurnIsEstimate, isFalse);
    expect(s.result!.routeDuration, isNotNull);
    expect(s.bottomTimeBeforeTrigger.inMinutes, inInclusiveRange(17, 23));
    expect(
        find.textContaining('Overhead exit from the turn at',
            skipOffstage: false),
        findsOneWidget);
    expect(find.textContaining('route ', skipOffstage: false), findsWidgets);
    await unmount(tester);
  });

  testPowerSyncWidgets('overhead on, too short for a turn: open-water check with a note',
      (tester) async {
    await pump(tester, outAndBack: false, storedOverhead: true);
    final s = section(tester);
    expect(s.overheadNoTurn, isTrue);
    expect(s.result!.routeDuration, isNull);
    expect(find.textContaining('No turn found', skipOffstage: false),
        findsOneWidget);
    await unmount(tester);
  });

  testPowerSyncWidgets('overhead on, no clear turn: exit from an estimate with a note',
      (tester) async {
    await pump(tester, flat: true, storedOverhead: true);
    final s = section(tester);
    expect(s.overheadNoTurn, isFalse);
    expect(s.overheadTurnIsEstimate, isTrue);
    expect(s.result!.routeDuration, isNotNull);
    expect(
        find.textContaining('Overhead exit from an estimated turn', skipOffstage: false),
        findsOneWidget);
    expect(
        find.textContaining('does not show where you turned',
            skipOffstage: false),
        findsOneWidget);
    await unmount(tester);
  });

  testPowerSyncWidgets('saving a cave site switches overhead on without reopening '
      '(#435)', (tester) async {
    await pump(tester, siteOnEarlierDive: true);
    expect(section(tester).overhead, isFalse);
    notifier!.setSiteName('Ressel');
    await tester.pump();
    expect(section(tester).overhead, isFalse, reason: 'not saved yet');
    await tester.runAsync(() async {
      await notifier!.save();
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump();
    expect(section(tester).overhead, isTrue);
    await unmount(tester);
    notifier!.dispose();
  });

  testPowerSyncWidgets('toggling the switch on a merged dive writes against annotationsDiveId',
      (tester) async {
    await pump(tester, merged: true);
    final toggle =
        find.byKey(const Key('overhead-switch'), skipOffstage: false);
    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    await tester.pump();
    expect(section(tester).overhead, isTrue, reason: 'the switch turned on');
    await tester.runAsync(() async {
      await tester.tap(find.byTooltip('Save (unsaved changes)'));
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    // The save is real I/O: poll for the row instead of guessing a delay.
    final stored = await tester.runAsync(() async {
      for (var i = 0; i < 40; i++) {
        final a = await annDao.get(firstId);
        if (a?.overhead != null) return a;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      return annDao.get(firstId);
    });
    expect(stored?.overhead, isTrue);
    final group = await tester.runAsync(() => annDao.get('grp'));
    expect(group, isNull, reason: 'the synthetic group id owns no row');
    await unmount(tester);
  });
}
