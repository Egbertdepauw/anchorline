import 'dart:async';
import 'dart:io';

import 'package:ccrlogger/data/db/database.dart' hide DiveAnnotation;
import 'package:ccrlogger/data/db/dive_annotations_dao.dart';
import 'package:ccrlogger/data/db/dive_dao.dart';
import 'package:ccrlogger/data/db/equipment_dao.dart';
import 'package:ccrlogger/shearwater/parser/dive_parser.dart';
import 'package:ccrlogger/ui/notifiers/dive_annotations_notifier.dart';
import 'package:ccrlogger/ui/notifiers/settings_notifier.dart';
import 'package:ccrlogger/ui/screens/dive_detail_pager.dart';
import 'package:ccrlogger/ui/screens/dive_detail_screen.dart';
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:subsurface_core/data/models/annotation.dart';
import 'package:subsurface_core/shearwater/parser/dive_converter.dart';
import 'package:subsurface_core/shearwater/parser/hardware.dart';

import '../../_helpers/powersync_test_helper.dart';

/// Holds every write until the test completes [gate], so the test can act
/// while a save runs.
class _GatedAnnotationsDao extends DiveAnnotationsDao {
  _GatedAnnotationsDao(super.ps, super.session);

  /// Set from the test body: a completer made inside runAsync would complete
  /// in the real zone, out of reach of pump.
  late Completer<void> gate;

  @override
  Future<void> upsert(DiveAnnotation a) => gate.future;
}

typedef _Opened = ({
  _GatedAnnotationsDao annotationsDao,
  DiveAnnotationsNotifier notifier,
});

/// Opens the pager on top of a home route, as the dive list does.
Future<_Opened> _openPager(WidgetTester tester) async {
  late final _GatedAnnotationsDao annotationsDao;
  late final Widget pager;
  await tester.runAsync(() async {
    final psDb = await openPowerSyncForTest();
    final dao =
        DiveDao(AppDatabase(NativeDatabase.memory()), psDb, FakeSessionSource());
    annotationsDao = _GatedAnnotationsDao(psDb, FakeSessionSource());
    final data = File('test/fixtures/dives/dive_718.bin').readAsBytesSync();
    final parsed =
        ShearwaterDiveParser(model: ShearwaterModel.petrel3).parse(data);
    await dao.importDive(
        converted: DiveConverter.convert(
            parsed: parsed,
            dcSerial: 0xB89641E4,
            dcDiveNumber: 718,
            dcModel: ShearwaterModel.petrel3),
        rawBlob: data,
        parserVersion: 1);
    pager = DiveDetailPager(
      dives: await dao.getAllDives(),
      initialIndex: 0,
      diveDao: dao,
      annotationsDao: annotationsDao,
      equipmentDao: EquipmentDao(
          AppDatabase(NativeDatabase.memory()), psDb, FakeSessionSource()),
      settingsNotifier: SettingsNotifier(),
    );
  });
  await tester.pumpWidget(const MaterialApp(home: Text('home')));
  await tester.runAsync(() async {
    tester.state<NavigatorState>(find.byType(Navigator)).push(
        MaterialPageRoute<void>(builder: (_) => pager));
    await tester.pump();
    await Future<void>.delayed(const Duration(milliseconds: 300));
  });
  await tester.pumpAndSettle();
  final notifier = tester
      .widget<DiveDetailScreen>(find.byType(DiveDetailScreen))
      .annotationsNotifier!;
  expect(notifier.loaded, isTrue);
  annotationsDao.gate = Completer<void>();
  return (annotationsDao: annotationsDao, notifier: notifier);
}

/// Edits, asks to leave and picks Save; the write is still running after.
Future<void> _leaveWithSave(WidgetTester tester, _Opened o) async {
  o.notifier.setNotes('before save');
  await tester.pump();
  await tester.state<NavigatorState>(find.byType(Navigator)).maybePop();
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(FilledButton, 'Save'));
  await tester.pumpAndSettle();
}

void main() {
  testPowerSyncWidgets('Save in the leave dialog saves and leaves', (tester) async {
    final o = await _openPager(tester);
    await _leaveWithSave(tester, o);

    o.annotationsDao.gate.complete();
    await tester.pumpAndSettle();

    expect(find.byType(DiveDetailPager), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testPowerSyncWidgets('an edit made while the leave save runs keeps the pager open',
      (tester) async {
    final o = await _openPager(tester);
    await _leaveWithSave(tester, o);

    o.notifier.setNotes('typed during save');
    o.annotationsDao.gate.complete();
    await tester.pumpAndSettle();

    expect(find.byType(DiveDetailPager), findsOneWidget);
    expect(o.notifier.dirty, isTrue);
    expect(o.notifier.notes, 'typed during save');
    expect(find.textContaining('Unsaved annotations on dive #'),
        findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testPowerSyncWidgets('a failing leave save keeps the pager open and says why',
      (tester) async {
    final o = await _openPager(tester);
    await _leaveWithSave(tester, o);

    o.annotationsDao.gate.completeError(StateError('disk full'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byType(DiveDetailPager), findsOneWidget);
    expect(o.notifier.dirty, isTrue);
    expect(find.textContaining('Could not save'), findsOneWidget);
    expect(find.textContaining('disk full'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testPowerSyncWidgets('removing the pager while the leave save runs does not throw',
      (tester) async {
    final o = await _openPager(tester);
    await _leaveWithSave(tester, o);

    await tester.pumpWidget(const SizedBox());
    o.annotationsDao.gate.complete();
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
  });
}
