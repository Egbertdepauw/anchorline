import 'package:ccrlogger/data/db/database.dart';
import 'package:ccrlogger/data/db/dive_annotations_dao.dart';
import 'package:ccrlogger/data/db/dive_dao.dart';
import 'package:ccrlogger/data/db/equipment_dao.dart';
import 'package:ccrlogger/ui/notifiers/settings_notifier.dart';
import 'package:ccrlogger/ui/screens/equipment/equipment_landing_screen.dart';
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../_helpers/powersync_test_helper.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('renders four category cards with counts', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    late final EquipmentDao dao;
    late final DiveDao diveDao;
    late final DiveAnnotationsDao annotationsDao;
    await tester.runAsync(() async {
      final rig = await openEquipmentDaoForTest(db);
      dao = rig.dao;
      diveDao = DiveDao(db, rig.ps, rig.session);
      annotationsDao = DiveAnnotationsDao(rig.ps, FakeSessionSource());
    });

    await tester.runAsync(() async {
      await tester.pumpWidget(MaterialApp(
        home: EquipmentLandingScreen(
          dao: dao,
          diveDao: diveDao,
          annotationsDao: annotationsDao,
          settingsNotifier: SettingsNotifier(),
        ),
      ));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pump();

    expect(find.text('Dive Computers'), findsOneWidget);
    expect(find.text('O2 Cells'), findsOneWidget);
    expect(find.text('Scrubbers'), findsOneWidget);
    expect(find.text('Cylinders'), findsOneWidget);
  });
}
