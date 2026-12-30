import 'dart:io';

import 'package:ccrlogger/data/db/database.dart';
import 'package:ccrlogger/data/db/dive_annotations_dao.dart';
import 'package:ccrlogger/data/db/dive_dao.dart';
import 'package:ccrlogger/data/db/dive_merge_dao.dart';
import 'package:ccrlogger/data/db/equipment_dao.dart';
import 'package:subsurface_core/data/models/annotation.dart' as dom;
import 'package:subsurface_core/shearwater/parser/dive_converter.dart';
import 'package:ccrlogger/shearwater/parser/dive_parser.dart';
import 'package:subsurface_core/shearwater/parser/hardware.dart';
import 'package:ccrlogger/ui/notifiers/dive_list_notifier.dart';
import 'package:ccrlogger/ui/notifiers/settings_notifier.dart';
import 'package:ccrlogger/ui/screens/dive_list_screen.dart';
import 'package:ccrlogger/ui/widgets/dive_tile.dart';
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:powersync/powersync.dart' hide SyncStatus;

import '../../_helpers/powersync_test_helper.dart';

typedef _Seed = ({
  AppDatabase db,
  PowerSyncDatabase psDb,
  DiveListNotifier notifier,
  DiveAnnotationsDao annotationsDao,
});

Future<_Seed> _seed(WidgetTester tester) async {
  final db = AppDatabase(NativeDatabase.memory());
  late final _Seed seed;
  await tester.runAsync(() async {
    final psDb = await openPowerSyncForTest();
    final dao = DiveDao(db, psDb, FakeSessionSource());
    final annotationsDao = DiveAnnotationsDao(psDb, FakeSessionSource());
    final mergeDao = DiveMergeDao(psDb, FakeSessionSource());
    for (final num in [711, 712, 718]) {
      final data = File('test/fixtures/dives/dive_$num.bin').readAsBytesSync();
      final parser = ShearwaterDiveParser(model: ShearwaterModel.petrel3);
      final parsed = parser.parse(data);
      final converted = DiveConverter.convert(
        parsed: parsed,
        dcSerial: 0xB89641E4,
        dcDiveNumber: num,
        dcModel: ShearwaterModel.petrel3,
      );
      await dao.importDive(
          converted: converted, rawBlob: data, parserVersion: 1);
    }
    final notifier = DiveListNotifier(dao, annotationsDao, mergeDao);
    await notifier.loadDives();
    seed = (
      db: db,
      psDb: psDb,
      notifier: notifier,
      annotationsDao: annotationsDao,
    );
  });
  return seed;
}

Future<void> _pump(
  WidgetTester tester,
  AppDatabase db,
  PowerSyncDatabase psDb,
  DiveAnnotationsDao annotationsDao,
  DiveListNotifier notifier,
) async {
  await tester.runAsync(() async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: DiveListScreen(
          notifier: notifier,
          diveDao: DiveDao(db, psDb, FakeSessionSource()),
          annotationsDao: annotationsDao,
          equipmentDao: EquipmentDao(db, psDb, FakeSessionSource()),
          settingsNotifier: SettingsNotifier(),
        ),
      ),
    ));
    // Let the section's initState PowerSync queries land before we
    // pop back to fake time.
    await Future<void>.delayed(const Duration(milliseconds: 100));
  });
  await tester.pump();
}

/// Types [query] and waits out the search field's debounce.
Future<void> _search(WidgetTester tester, String query) async {
  await tester.enterText(find.byType(TextField), query);
  await tester.pump(const Duration(milliseconds: 200));
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('renders search field', (tester) async {
    final s = await _seed(tester);
    addTearDown(() async {
      s.notifier.dispose();
      await s.db.close();
    });
    await _pump(tester, s.db, s.psDb, s.annotationsDao, s.notifier);
    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('Search dives'), findsOneWidget);
  });

  testWidgets('typing a dive number filters the list', (tester) async {
    final s = await _seed(tester);
    addTearDown(() async {
      s.notifier.dispose();
      await s.db.close();
    });
    await _pump(tester, s.db, s.psDb, s.annotationsDao, s.notifier);
    expect(find.byType(DiveTile), findsNWidgets(3));

    await tester.enterText(find.byType(TextField), '#718');
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();

    expect(find.byType(DiveTile), findsOneWidget);
    // The DC's own number (718) still matches the search query, but the
    // tile renders the CCRLog-internal chronological sequence number —
    // dive 718 is the newest of three seeded dives, so it's `#3`.
    expect(
        find.descendant(
            of: find.byType(DiveTile), matching: find.text('#3')),
        findsOneWidget);
  });

  testWidgets('non-matching query shows empty placeholder', (tester) async {
    final s = await _seed(tester);
    addTearDown(() async {
      s.notifier.dispose();
      await s.db.close();
    });
    await _pump(tester, s.db, s.psDb, s.annotationsDao, s.notifier);

    await tester.enterText(find.byType(TextField), 'nonexistent-zzz');
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();

    expect(find.byType(DiveTile), findsNothing);
    expect(find.text('No dives match.'), findsOneWidget);
  });

  testWidgets('clear button resets the query', (tester) async {
    final s = await _seed(tester);
    addTearDown(() async {
      s.notifier.dispose();
      await s.db.close();
    });
    await _pump(tester, s.db, s.psDb, s.annotationsDao, s.notifier);

    await tester.enterText(find.byType(TextField), '#718');
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    expect(find.byType(DiveTile), findsOneWidget);

    await tester.tap(find.byIcon(Icons.close));
    await tester.pump();
    expect(find.byType(DiveTile), findsNWidgets(3));
  });

  testWidgets('site filter narrows list and shows active chip',
      (tester) async {
    final s = await _seed(tester);
    addTearDown(() async {
      s.notifier.dispose();
      await s.db.close();
    });
    // Tag exactly one dive with a site name.
    final firstId = s.notifier.dives.first.id;
    final now = DateTime.now();
    await tester.runAsync(() async {
      await s.annotationsDao.upsert(dom.DiveAnnotation(
        diveId: firstId,
        siteName: 'Zelandia',
        createdAt: now,
        updatedAt: now,
      ));
      await s.notifier.loadDives();
    });
    await _pump(tester, s.db, s.psDb, s.annotationsDao, s.notifier);
    expect(find.byType(DiveTile), findsNWidgets(3));

    // Open the filter sheet.
    await tester.tap(find.byIcon(Icons.tune));
    await tester.pumpAndSettle();
    expect(find.text('Site'), findsOneWidget);

    // Select the site chip and apply.
    await tester.tap(find.widgetWithText(FilterChip, 'Zelandia'));
    await tester.pump();
    await tester.tap(find.widgetWithText(FilledButton, 'Apply'));
    await tester.pumpAndSettle();

    expect(find.byType(DiveTile), findsOneWidget);
    expect(find.widgetWithText(InputChip, 'Site: Zelandia'), findsOneWidget);

    // Tap the X on the active filter chip to clear it.
    await tester.tap(find.byTooltip('Delete'));
    await tester.pump();

    expect(find.byType(DiveTile), findsNWidgets(3));
    expect(find.widgetWithText(InputChip, 'Site: Zelandia'), findsNothing);
  });

  testWidgets('select all under a search selects only the visible dives',
      (tester) async {
    final s = await _seed(tester);
    addTearDown(() async {
      s.notifier.dispose();
      await s.db.close();
    });
    await _pump(tester, s.db, s.psDb, s.annotationsDao, s.notifier);
    await _search(tester, '#718');

    s.notifier.selectAll();

    expect(s.notifier.selectedDiveIds, {s.notifier.dives.first.id});
  });

  testWidgets('renumber under a search leaves hidden dives untouched',
      (tester) async {
    final s = await _seed(tester);
    addTearDown(() async {
      s.notifier.dispose();
      await s.db.close();
    });
    await _pump(tester, s.db, s.psDb, s.annotationsDao, s.notifier);
    await _search(tester, '#718');

    await tester.runAsync(() async {
      s.notifier.selectAll();
      await s.notifier.renumberSelected(500);
    });

    final numbers = {
      for (final d in s.notifier.dives)
        d.dcDiveNumber: s.notifier.annotationsByDiveId[d.id]?.userDiveNumber,
    };
    expect(numbers, {718: 500, 712: null, 711: null});
  });

  testWidgets('narrowing the search drops hidden dives from the selection',
      (tester) async {
    final s = await _seed(tester);
    addTearDown(() async {
      s.notifier.dispose();
      await s.db.close();
    });
    await _pump(tester, s.db, s.psDb, s.annotationsDao, s.notifier);
    s.notifier.selectAll();
    expect(s.notifier.selectedDiveIds, hasLength(3));

    await _search(tester, '#718');
    expect(s.notifier.selectedDiveIds, {s.notifier.dives.first.id});

    await _search(tester, 'nonexistent-zzz');
    expect(s.notifier.selectionMode, isFalse);
  });
}
