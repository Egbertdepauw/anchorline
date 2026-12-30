import 'package:ccrlogger/data/db/dive_annotations_dao.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:powersync/powersync.dart' hide SyncStatus;

import 'powersync_test_helper.dart';

/// The strings of a name list that differ between buddies and sites, written
/// out by each test file so a changed text fails there.
typedef NamedStatsListStrings = ({
  String emptyMessage,
  String renameTitle,
  String removeTitle,
  String removeAlphaFromTwoDives,
  String removeBetaFromOneDive,
});

/// A bulk write is a chain of database calls. Each answer arrives in real time,
/// but the code waiting for it only runs on a pump, so settling alternates the
/// two often enough for the longest chain here.
const _dbSettleRounds = 30;
const _dbAnswerTime = Duration(milliseconds: 10);

/// 2026-06-01 and 2026-06-14, 10:00 on the diver's clock (stored as UTC).
final _firstDive = DateTime.utc(2026, 6, 1, 10).millisecondsSinceEpoch ~/ 1000;
final _lastDive = DateTime.utc(2026, 6, 14, 10).millisecondsSinceEpoch ~/ 1000;

/// The behaviour the buddies list and the sites list share: 'Alpha' is named
/// on dives d1 and d2, 'Beta' on d3.
void namedStatsListTests({
  required NamedStatsListStrings strings,
  required Widget Function(DiveAnnotationsDao dao) wrap,
  required Future<void> Function(
          PowerSyncDatabase db, String diveId, int startTimeSeconds)
      insertDive,
  required Future<void> Function(
          DiveAnnotationsDao dao, String diveId, String name)
      putName,
  required Future<List<String>> Function(DiveAnnotationsDao dao, String diveId)
      namesOn,
}) {
  late DiveAnnotationsDao dao;

  Future<void> settleDb(WidgetTester tester) async {
    for (var i = 0; i < _dbSettleRounds; i++) {
      await tester.runAsync(() => Future<void>.delayed(_dbAnswerTime));
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  Future<void> pumpList(WidgetTester tester, {bool empty = false}) async {
    await tester.runAsync(() async {
      final db = await openPowerSyncForTest();
      dao = DiveAnnotationsDao(db, FakeSessionSource());
      if (!empty) {
        await insertDive(db, 'd1', _firstDive);
        await insertDive(db, 'd2', _lastDive);
        await insertDive(db, 'd3', _firstDive);
        await putName(dao, 'd1', 'Alpha');
        await putName(dao, 'd2', 'Alpha');
        await putName(dao, 'd3', 'Beta');
      }
      await tester.pumpWidget(wrap(dao));
    });
    await settleDb(tester);
  }

  Future<void> openDialog(
      WidgetTester tester, String name, String menuItem) async {
    await tester.tap(find.descendant(
      of: find.widgetWithText(ListTile, name),
      matching: find.byType(PopupMenuButton<String>),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(PopupMenuItem<String>, menuItem));
    await tester.pumpAndSettle();
  }

  Future<void> tapInDialog(WidgetTester tester, String button) async {
    await tester.tap(find.widgetWithText(TextButton, button));
    await tester.pumpAndSettle();
    await settleDb(tester);
  }

  Future<void> renameAlphaTo(WidgetTester tester, String text) async {
    await openDialog(tester, 'Alpha', 'Rename');
    await tester.enterText(find.byType(TextField), text);
    await tapInDialog(tester, 'Rename');
  }

  Future<void> expectNames(
      WidgetTester tester, Map<String, List<String>> byDive) async {
    for (final MapEntry(key: diveId, value: names) in byDive.entries) {
      expect(await tester.runAsync(() => namesOn(dao, diveId)), names,
          reason: diveId);
    }
  }

  const untouched = {
    'd1': ['Alpha'],
    'd2': ['Alpha'],
    'd3': ['Beta'],
  };

  List<String?> dialogTexts(WidgetTester tester) => [
        for (final t in tester.widgetList<Text>(find.descendant(
            of: find.byType(AlertDialog), matching: find.byType(Text))))
          t.data,
      ];

  testWidgets('the empty state shows its full message', (tester) async {
    await pumpList(tester, empty: true);

    expect(find.text(strings.emptyMessage), findsOneWidget);
  });

  testWidgets('a row shows the dive count and the date range', (tester) async {
    await pumpList(tester);

    expect(find.text('2 dives · 2026-06-01 → 2026-06-14'), findsOneWidget);
    // One date when the first and last dive are on the same day.
    expect(find.text('1 dive · 2026-06-01'), findsOneWidget);
  });

  testWidgets('the row menu offers Rename and Delete', (tester) async {
    await pumpList(tester);
    await tester.tap(find.byType(PopupMenuButton<String>).first);
    await tester.pumpAndSettle();

    expect(find.byType(PopupMenuItem<String>), findsNWidgets(2));
    expect(find.widgetWithText(PopupMenuItem<String>, 'Rename'),
        findsOneWidget);
    expect(find.widgetWithText(PopupMenuItem<String>, 'Delete'),
        findsOneWidget);
  });

  testWidgets('the rename dialog texts', (tester) async {
    await pumpList(tester);
    await openDialog(tester, 'Alpha', 'Rename');

    expect(dialogTexts(tester),
        unorderedEquals([strings.renameTitle, 'Name', 'Cancel', 'Rename']));
    expect(find.widgetWithText(TextField, 'Alpha'), findsOneWidget);
  });

  testWidgets('renaming to a new name trims it and shows no snackbar',
      (tester) async {
    await pumpList(tester);
    await renameAlphaTo(tester, '  Gamma ');

    await expectNames(tester, {
      'd1': ['Gamma'],
      'd2': ['Gamma'],
      'd3': ['Beta'],
    });
    expect(find.widgetWithText(ListTile, 'Gamma'), findsOneWidget);
    expect(find.text('Alpha'), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('renaming to an existing name, spaces around it, merges',
      (tester) async {
    await pumpList(tester);
    await renameAlphaTo(tester, ' Beta ');

    await expectNames(tester, {
      'd1': ['Beta'],
      'd2': ['Beta'],
      'd3': ['Beta'],
    });
    expect(find.byType(ListTile), findsOneWidget);
    expect(find.text('3 dives · 2026-06-01 → 2026-06-14'), findsOneWidget);
    expect(find.widgetWithText(SnackBar, 'Merged into Beta'), findsOneWidget);
  });

  testWidgets('a name that differs only in case is not merged',
      (tester) async {
    await pumpList(tester);
    await renameAlphaTo(tester, 'beta');

    await expectNames(tester, {
      'd1': ['beta'],
      'd2': ['beta'],
      'd3': ['Beta'],
    });
    expect(find.byType(ListTile), findsNWidgets(2));
    expect(find.byType(SnackBar), findsNothing);
  });

  for (final (label, text) in [
    ('an empty name', '   '),
    ('the same name', ' Alpha '),
  ]) {
    testWidgets('renaming to $label changes nothing', (tester) async {
      await pumpList(tester);
      await renameAlphaTo(tester, text);

      await expectNames(tester, untouched);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
    });
  }

  testWidgets('cancelling the rename changes nothing', (tester) async {
    await pumpList(tester);
    await openDialog(tester, 'Alpha', 'Rename');
    await tester.enterText(find.byType(TextField), 'Beta');
    await tapInDialog(tester, 'Cancel');

    await expectNames(tester, untouched);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('the remove dialog texts', (tester) async {
    await pumpList(tester);
    await openDialog(tester, 'Alpha', 'Delete');
    expect(
        dialogTexts(tester),
        unorderedEquals([
          strings.removeTitle,
          strings.removeAlphaFromTwoDives,
          'Cancel',
          'Remove',
        ]));
    await tapInDialog(tester, 'Cancel');

    await openDialog(tester, 'Beta', 'Delete');
    expect(find.text(strings.removeBetaFromOneDive), findsOneWidget);
  });

  testWidgets('removing takes the name off every dive, without a snackbar',
      (tester) async {
    await pumpList(tester);
    await openDialog(tester, 'Alpha', 'Delete');
    await tapInDialog(tester, 'Remove');

    await expectNames(tester, {
      'd1': [],
      'd2': [],
      'd3': ['Beta'],
    });
    expect(find.byType(ListTile), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('cancelling the removal changes nothing', (tester) async {
    await pumpList(tester);
    await openDialog(tester, 'Alpha', 'Delete');
    await tapInDialog(tester, 'Cancel');

    await expectNames(tester, untouched);
    expect(find.byType(ListTile), findsNWidgets(2));
    expect(find.byType(SnackBar), findsNothing);
  });
}
