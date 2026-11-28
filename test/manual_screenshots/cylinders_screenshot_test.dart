// Renders the user-manual screenshots of Equipment -> Cylinders from a widget
// test, like settings_gas_screenshot_test.dart. Skipped unless opted in:
//
//   flutter test test/manual_screenshots/cylinders_screenshot_test.dart \
//     --dart-define=MANUAL_SCREENSHOTS=true
//
// Writes docs/user/images/cylinders-1.png (the list, one cylinder in most
// role groups) and cylinders-2.png (a Stage cylinder opened), at 390 x 844
// logical px, 2x, in the default dark theme with iOS navigation, without a
// status bar.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:ccrlogger/data/db/database.dart';
import 'package:ccrlogger/data/models/equipment.dart';
import 'package:ccrlogger/ui/screens/equipment/cylinders_list_screen.dart';
import 'package:ccrlogger/ui/theme/app_themes.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../_helpers/fake_gas_analyses_dao.dart';
import '../_helpers/powersync_test_helper.dart';

const _enabled = bool.fromEnvironment('MANUAL_SCREENSHOTS');
const _outDir = 'docs/user/images';

/// iPhone 14 / 15 logical size and top safe area.
const _size = Size(390, 844);
const _topInset = 47.0;
const _pixelRatio = 2.0;

Future<void> _loadFonts() async {
  for (final (family, asset) in [
    ('Inter', 'fonts/Inter-VariableFont.ttf'),
    // Text without a font family falls back to Roboto, which flutter_test
    // maps to boxes; Inter is the nearest font the app ships.
    ('Roboto', 'fonts/Inter-VariableFont.ttf'),
    ('JetBrainsMono', 'fonts/JetBrainsMono-VariableFont.ttf'),
  ]) {
    await (FontLoader(family)..addFont(rootBundle.load(asset))).load();
  }
  await (FontLoader('MaterialIcons')
        ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
      .load();
}

void main() {
  // Opt-in tool, not a check: skipped unless MANUAL_SCREENSHOTS is defined.
  testWidgets('Cylinders manual screenshots', (tester) async {
    await _loadFonts();
    // Back chevrons and page transitions as on the iPhone.
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    late final EquipmentDaoTestRig rig;
    await tester.runAsync(() async {
      rig = await openEquipmentDaoForTest(db);
      final dao = rig.dao;
      Future<void> add(String label, String role, double l, int bar,
              {int? n, String? notes}) async {
        // Ids are cyl_<millis>_<role>: two of one role in the same
        // millisecond would collide.
        await Future<void>.delayed(const Duration(milliseconds: 2));
        await dao.addCylinder(
              label: label,
              role: role,
              bailoutOrder: n,
              volumeLiters: l,
              workingPressureBar: bar,
              notes: notes);
      }
      await add('O2', CylinderRole.oxygen, 3, 200);
      await add('Diluent', CylinderRole.diluent, 3, 232);
      await add('BO 7L', CylinderRole.bailout, 7, 232, n: 1);
      await add('Twin 12s', CylinderRole.backgas, 24, 232);
      await add('S80 travel', CylinderRole.travel, 11.1, 207);
      await add('S80 EAN50', CylinderRole.stage, 11.1, 207,
          n: 1, notes: 'Left side');
    });

    tester.view
      ..physicalSize = _size * _pixelRatio
      ..devicePixelRatio = _pixelRatio;
    addTearDown(tester.view.reset);

    final boundary = GlobalKey();
    await tester.runAsync(() async {
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            // The test engine draws the FAB's shadow as a hard black ring.
            theme: AppThemes.byId(null).themeData.copyWith(
              floatingActionButtonTheme: AppThemes.byId(null)
                  .themeData
                  .floatingActionButtonTheme
                  .copyWith(elevation: 0, highlightElevation: 0),
            ),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(padding: const EdgeInsets.only(top: _topInset)),
              child: child!,
            ),
            // Pushed over a blank home so the list has its back button.
            home: Builder(builder: (context) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => CylindersListScreen(
                    dao: rig.dao,
                    analysesDao: FakeGasAnalysesDao(),
                  ),
                ));
              });
              return const Scaffold();
            }),
          ),
        ),
      );
    });

    // The screens load through PowerSync, which needs real time, so pump
    // with real delays until [ready] holds (pumpAndSettle can't: the detail
    // screen's spinner never settles).
    Future<void> waitFor(bool Function() ready) async {
      for (var i = 0; i < 40 && !ready(); i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pump(const Duration(seconds: 1));
    }

    await waitFor(() => find.text('#1 · S80 EAN50').evaluate().isNotEmpty);

    Future<void> shoot(String name) => tester.runAsync(() async {
      final obj =
          boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await obj.toImage(pixelRatio: _pixelRatio);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      File('$_outDir/$name').writeAsBytesSync(bytes!.buffer.asUint8List());
    });

    expect(find.text('#1 · S80 EAN50'), findsOneWidget);
    await shoot('cylinders-1.png');

    await tester.tap(find.text('#1 · S80 EAN50'));
    await waitFor(() => find.text('Stage number (#)').evaluate().isNotEmpty);
    expect(find.text('Stage number (#)'), findsOneWidget);
    await shoot('cylinders-2.png');
    expect(tester.takeException(), isNull);
    debugDefaultTargetPlatformOverride = null;
  }, skip: !_enabled);
}
