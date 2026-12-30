import 'package:ccrlogger/data/db/database.dart';
import 'package:ccrlogger/data/db/equipment_dao.dart';
import 'package:ccrlogger/ui/screens/equipment/scrubber_session_detail_screen.dart';
import 'package:ccrlogger/ui/screens/equipment/scrubber_sessions_list_screen.dart';
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:powersync/powersync.dart' hide SyncStatus;

import '../../../_helpers/powersync_test_helper.dart';

/// 1 h 2 min, so the h:mm form differs from the old "1h 2m" one and needs
/// its zero padding.
const _runtimeMinutes = 62;

void main() {
  /// A pack started before one dive of [_runtimeMinutes].
  Future<({EquipmentDao dao, PowerSyncDatabase ps, String id})> seed(
      WidgetTester tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    late final EquipmentDao dao;
    late final PowerSyncDatabase ps;
    late final String id;
    await tester.runAsync(() async {
      final rig = await openEquipmentDaoForTest(db);
      dao = rig.dao;
      ps = rig.ps;
      id = await dao.addScrubberSession(startedDate: DateTime.utc(2025, 1, 1));
      await ps.execute(
        'INSERT INTO dives (id, start_time, duration_seconds) VALUES (?, ?, ?)',
        [
          'dive-1',
          DateTime.utc(2025, 2, 1).millisecondsSinceEpoch ~/ 1000,
          _runtimeMinutes * 60,
        ],
      );
    });
    return (dao: dao, ps: ps, id: id);
  }

  Future<void> pump(WidgetTester tester, Widget screen) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(MaterialApp(home: screen));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pump();
  }

  testWidgets('pack detail shows the accumulated time as h:mm',
      (tester) async {
    final s = await seed(tester);
    await pump(tester, ScrubberSessionDetailScreen(dao: s.dao, id: s.id));

    expect(find.text('Accumulated: 1:02'), findsOneWidget);
  });

  testWidgets('pack list shows the used time as h:mm', (tester) async {
    final s = await seed(tester);
    await tester.runAsync(() => s.dao
        .closeScrubberSession(s.id, endedAt: DateTime.utc(2025, 3, 1)));
    await pump(tester, ScrubberSessionsListScreen(dao: s.dao));

    expect(find.text('1:02 used'), findsOneWidget);
  });
}
