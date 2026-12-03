// Renders the App Store screenshots (#260) from a widget test, the way
// cylinders_screenshot_test.dart renders the user-manual images. Skipped
// unless opted in, so a plain `flutter test` writes nothing:
//
//   flutter test test/manual_screenshots/app_store_screenshot_test.dart \
//     --dart-define=APP_STORE_SCREENSHOTS=true
//
// Writes build/app_store_screenshots/iphone-6.9/01-profile.png ... 06-blend.png
// (1320 x 2868 px: 440 x 956 logical at 3x) and the same six under ipad-13/
// (2064 x 2752 px: 1032 x 1376 logical at 2x), as RGB PNGs without an alpha
// channel, in the default dark theme with iOS navigation and no status bar.
//
// The dives are the Petrel 3 CCR fixtures in test/fixtures/dives (711-718),
// imported under a made-up serial. Sites and buddies are invented. The app
// shell (Supabase, sync, BLE) can't run in a test, so _Shell redraws its
// top bar, watermark and bottom navigation around the real screens; keep it
// in step with lib/ui/app_shell.dart.
//
// Known gap: text a chart paints straight onto its canvas without a font
// family (the profile and cell-data chart axes) always comes out as the
// test font's boxes, because flutter_tester resolves the default family to
// its own test font, ahead of any font a test loads.
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:ccrlogger/data/db/database.dart' hide DiveAnnotation;
import 'package:ccrlogger/data/db/dive_annotations_dao.dart';
import 'package:ccrlogger/data/db/dive_dao.dart';
import 'package:ccrlogger/data/db/dive_merge_dao.dart';
import 'package:ccrlogger/data/db/dive_plans_dao.dart'
    show DivePlanDraft, SavedDivePlan;
import 'package:ccrlogger/data/db/dive_plans_dao_api.dart';
import 'package:ccrlogger/data/db/equipment_dao.dart';
import 'package:ccrlogger/data/models/dive_plan.dart';
import 'package:ccrlogger/shearwater/parser/dive_parser.dart';
import 'package:ccrlogger/ui/notifiers/analyzer_session.dart';
import 'package:ccrlogger/ui/notifiers/blend_notifier.dart';
import 'package:ccrlogger/ui/notifiers/dive_list_notifier.dart';
import 'package:ccrlogger/ui/notifiers/dive_plan_notifier.dart';
import 'package:ccrlogger/ui/notifiers/settings_notifier.dart';
import 'package:ccrlogger/ui/screens/dive_detail_pager.dart';
import 'package:ccrlogger/ui/screens/dive_list_screen.dart';
import 'package:ccrlogger/ui/screens/dive_plan_screen.dart';
import 'package:ccrlogger/ui/screens/equipment/cell_detail_screen.dart';
import 'package:ccrlogger/ui/screens/gas_screen.dart';
import 'package:ccrlogger/ui/theme/app_themes.dart';
import 'package:ccrlogger/ui/widgets/anchorline_logo.dart';
import 'package:ccrlogger/ui/widgets/background_watermark.dart';
import 'package:ccrlogger/ui/widgets/cell_mv_chart.dart';
import 'package:ccrlogger/ui/widgets/dive_profile_chart.dart';
import 'package:ccrlogger/ui/widgets/dive_tile.dart';
import 'package:ccrlogger/ui/widgets/profile_chart.dart';
import 'package:ccrlogger/ui/widgets/trace_segmented_bar.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:subsurface_core/data/models/annotation.dart';
import 'package:subsurface_core/shearwater/parser/dive_converter.dart';
import 'package:subsurface_core/shearwater/parser/hardware.dart';

import '../_helpers/fake_gas_analyses_dao.dart';
import '../_helpers/fake_user_acknowledgements_dao.dart';
import '../_helpers/powersync_test_helper.dart';

const _enabled = bool.fromEnvironment('APP_STORE_SCREENSHOTS');
const _outRoot = 'build/app_store_screenshots';

/// Not a real Petrel's serial; it only feeds the dive ids.
const _serial = 0x0A0C0001;

typedef _Device = ({
  String dir,
  Size size,
  double pixelRatio,
  EdgeInsets insets,
});

const _Device _iphone = (
  dir: 'iphone-6.9',
  size: Size(440, 956),
  pixelRatio: 3.0,
  insets: EdgeInsets.only(top: 62, bottom: 34),
);

const _Device _ipad = (
  dir: 'ipad-13',
  size: Size(1032, 1376),
  pixelRatio: 2.0,
  insets: EdgeInsets.only(top: 24, bottom: 20),
);

/// Invented sites and buddies per fixture dive number.
const _annotations = <int, (String, List<String>, int)>{
  711: ('Gull Point Wall', ['Sam'], 4),
  712: ('Gull Point Wall', ['Sam', 'Robin'], 5),
  713: ('Lantern Wreck', ['Robin'], 5),
  714: ('North Quarry Shelf', [], 3),
  715: ('Kelp Gate', ['Alex'], 4),
  716: ('Cormorant Drop-off', ['Alex'], 4),
  717: ('North Quarry Shelf', [], 3),
  718: ('Lantern Wreck', ['Sam'], 5),
};

/// The hero dive: 55 m on Gull Point Wall, with deco.
const _heroDiveNumber = 712;

Future<void> _loadFonts() async {
  for (final (family, asset) in [
    ('Inter', 'fonts/Inter-VariableFont.ttf'),
    // Text without a font family falls back to Roboto, which flutter_test
    // maps to boxes; Inter is the nearest font the app ships.
    ('Roboto', 'fonts/Inter-VariableFont.ttf'),
    // Material's iOS typography (the styles the app theme leaves unset).
    ('CupertinoSystemText', 'fonts/Inter-VariableFont.ttf'),
    ('CupertinoSystemDisplay', 'fonts/Inter-VariableFont.ttf'),
    ('JetBrainsMono', 'fonts/JetBrainsMono-VariableFont.ttf'),
  ]) {
    await (FontLoader(family)..addFont(rootBundle.load(asset))).load();
  }
  await (FontLoader('MaterialIcons')
        ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
      .load();
  // The cell health pill starts with an emoji. Test text has no font
  // fallback, so give it an emoji font when this machine has one.
  final emoji = File(_emojiFont);
  if (emoji.existsSync()) {
    await (FontLoader('NotoColorEmoji')
          ..addFont(Future.value(ByteData.sublistView(emoji.readAsBytesSync()))))
        .load();
  }
}

const _emojiFont = '/usr/share/fonts/noto/NotoColorEmoji.ttf';

class _Data {
  final AppDatabase db;
  final DiveDao diveDao;
  final DiveAnnotationsDao annotationsDao;
  final EquipmentDao equipmentDao;
  final DiveListNotifier listNotifier;
  final String cellId;
  _Data(this.db, this.diveDao, this.annotationsDao, this.equipmentDao,
      this.listNotifier, this.cellId);
}

Future<_Data> _seed() async {
  final db = AppDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  final ps = await openPowerSyncForTest();
  final session = FakeSessionSource()..setUserId('store-user');
  final diveDao = DiveDao(db, ps, session);
  final annotationsDao = DiveAnnotationsDao(ps, session);
  final equipmentDao = EquipmentDao(db, ps, session);
  final mergeDao = DiveMergeDao(db, ps, session);
  for (final n in _annotations.keys) {
    final data = File('test/fixtures/dives/dive_$n.bin').readAsBytesSync();
    final parsed =
        ShearwaterDiveParser(model: ShearwaterModel.petrel3).parse(data);
    await diveDao.importDive(
        converted: DiveConverter.convert(
            parsed: parsed,
            dcSerial: _serial,
            dcDiveNumber: n,
            dcModel: ShearwaterModel.petrel3),
        rawBlob: data,
        parserVersion: 1);
  }
  final dives = await diveDao.getAllDives();
  final now = DateTime.now();
  for (final d in dives) {
    final (site, buddies, rating) = _annotations[d.dcDiveNumber]!;
    await annotationsDao.upsert(DiveAnnotation(
      diveId: d.id,
      siteName: site,
      buddies: buddies,
      rating: rating,
      createdAt: now,
      updatedAt: now,
    ));
  }
  final first = dives
      .map((d) => d.startTime)
      .reduce((a, b) => a < b ? a : b);
  final installed = DateTime.fromMillisecondsSinceEpoch(first * 1000)
      .subtract(const Duration(days: 30));
  late String cellId;
  for (final slot in [1, 2, 3]) {
    final id = await equipmentDao.addCell(
        slot: slot, label: 'Cell $slot', installedDate: installed);
    if (slot == 1) cellId = id;
  }
  final listNotifier = DiveListNotifier(diveDao, annotationsDao, mergeDao);
  addTearDown(listNotifier.dispose);
  await listNotifier.loadDives();
  return _Data(
      db, diveDao, annotationsDao, equipmentDao, listNotifier, cellId);
}

/// In-memory plan store holding one CCR plan.
class _PlanDao implements DivePlansDaoLike {
  DivePlanDraft? draft = const DivePlanDraft(
    mode: DivePlanMode.cc,
    planName: 'Lantern Wreck 60 m',
    gases: [
      DivePlanGas(oxygenPercent: 18, heliumPercent: 45, isDiluent: true),
      DivePlanGas(oxygenPercent: 21, heliumPercent: 35, isDiluent: false),
      DivePlanGas(oxygenPercent: 50, heliumPercent: 0, isDiluent: false),
    ],
    segments: [
      DivePlanSegment(depthMeters: 60, durationMinutes: 25, gasMixIndex: 0),
    ],
    bailout: [
      DivePlanBailoutBottle(
          gasMixIndex: 1, waterCapacityL: 11.1, fillPressureBar: 207),
      DivePlanBailoutBottle(
          gasMixIndex: 2, waterCapacityL: 5.7, fillPressureBar: 207),
    ],
    settings: DivePlanSettings(gfLow: 50, gfHigh: 80),
  );
  @override
  Future<DivePlanDraft?> loadDraft() async => draft;
  @override
  Future<void> upsertDraft(DivePlanDraft d) async => draft = d;
  @override
  Stream<void> watchChanges() => const Stream.empty();
  @override
  Future<List<SavedDivePlan>> listSaved() async => const [];
  @override
  Future<DivePlanDraft?> loadSaved(String id) async => null;
  @override
  Future<SavedDivePlan> saveAs({required String name}) async =>
      SavedDivePlan(
          id: 'p', name: name, updatedAt: DateTime.now(), mode: DivePlanMode.cc);
  @override
  Future<void> updateSaved(
      {required String id,
      required DivePlanDraft draft,
      required String name}) async {}
  @override
  Future<void> softDelete(String id) async {}
  @override
  Future<void> renameSaved(String id, String name) async {}
  @override
  Future<void> clearDraft() async => draft = null;
}

/// The app shell's chrome around a tab: its top bar (on the tabs that show
/// it), the brand watermark and the bottom navigation.
class _Shell extends StatelessWidget {
  final int index;
  final double watermarkOpacity;
  final Widget child;
  const _Shell(
      {required this.index,
      required this.watermarkOpacity,
      required this.child});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: index == 2 || index == 5
          ? null
          : AppBar(
              title: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                child: AnchorlineLogo(
                    mark: AnchorlineMark.wordmarkDark, size: 32),
              ),
              actions: index != 0
                  ? null
                  : [
                      IconButton(
                          icon: const Icon(Icons.cloud_upload_outlined),
                          onPressed: () {}),
                      IconButton(
                          icon: const Icon(Icons.people_outline),
                          onPressed: () {}),
                      IconButton(
                          icon: const Icon(Icons.bar_chart),
                          onPressed: () {}),
                      IconButton(
                          icon: const Icon(Icons.map_outlined),
                          onPressed: () {}),
                    ],
            ),
      body: BackgroundWatermark(
        opacity: index == 5 ? 0.0 : watermarkOpacity,
        child: child,
      ),
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: index,
        onTap: (_) {},
        type: BottomNavigationBarType.fixed,
        items: [
          const BottomNavigationBarItem(
              icon: Icon(Icons.scuba_diving), label: 'Dives'),
          const BottomNavigationBarItem(
              icon: Icon(Icons.event_note_outlined), label: 'Plan'),
          gasNavItem(connected: false, okRunning: false, selected: index == 2),
          const BottomNavigationBarItem(
              icon: Icon(Icons.bluetooth), label: 'Import'),
          const BottomNavigationBarItem(
              icon: Icon(Icons.build_outlined), label: 'Equipment'),
          const BottomNavigationBarItem(
              icon: Icon(Icons.settings_outlined), label: 'Settings'),
        ],
      ),
    );
  }
}

/// Encodes straight RGBA pixels as an RGB PNG (colour type 2): App Store
/// Connect rejects screenshots with an alpha channel. Every pixel is
/// composited onto [background] first, so a stray translucent edge keeps
/// its look.
Uint8List _encodeRgbPng(Uint8List rgba, int width, int height, Color background) {
  final bgR = (background.r * 255).round();
  final bgG = (background.g * 255).round();
  final bgB = (background.b * 255).round();
  final raw = Uint8List(height * (1 + width * 3));
  var o = 0;
  for (var y = 0; y < height; y++) {
    raw[o++] = 0; // filter: none
    for (var x = 0; x < width; x++) {
      final i = (y * width + x) * 4;
      final a = rgba[i + 3];
      raw[o++] = (rgba[i] * a + bgR * (255 - a)) ~/ 255;
      raw[o++] = (rgba[i + 1] * a + bgG * (255 - a)) ~/ 255;
      raw[o++] = (rgba[i + 2] * a + bgB * (255 - a)) ~/ 255;
    }
  }
  final crcTable = List<int>.generate(256, (n) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
    }
    return c;
  });
  final out = BytesBuilder();
  void chunk(String type, List<int> data) {
    final typed = [...type.codeUnits, ...data];
    var crc = 0xFFFFFFFF;
    for (final b in typed) {
      crc = crcTable[(crc ^ b) & 0xFF] ^ (crc >> 8);
    }
    crc ^= 0xFFFFFFFF;
    out
      ..add((ByteData(4)..setUint32(0, data.length)).buffer.asUint8List())
      ..add(typed)
      ..add((ByteData(4)..setUint32(0, crc)).buffer.asUint8List());
  }

  out.add(const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  chunk(
      'IHDR',
      (ByteData(13)
            ..setUint32(0, width)
            ..setUint32(4, height)
            ..setUint8(8, 8) // bit depth
            ..setUint8(9, 2)) // colour type: RGB
          .buffer
          .asUint8List());
  chunk('IDAT', ZLibCodec(level: 9).encode(raw));
  chunk('IEND', const []);
  return out.toBytes();
}

Future<void> _shootDevice(WidgetTester tester, _Device device) async {
  await _loadFonts();
  // Back chevrons, page transitions and phone/tablet layouts as on iOS.
  debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
  SharedPreferences.setMockInitialValues({});
  final outDir = Directory('$_outRoot/${device.dir}')
    ..createSync(recursive: true);

  late final _Data data;
  late final SettingsNotifier settings;
  await tester.runAsync(() async {
    settings = SettingsNotifier();
    await settings.load();
    // PPO2, setpoint and deco are on by default; the hero shot adds the
    // cell traces.
    await settings.toggleTrace(TraceType.cells);
    data = await _seed();
  });

  tester.view
    ..physicalSize = device.size * device.pixelRatio
    ..devicePixelRatio = device.pixelRatio;
  addTearDown(tester.view.reset);

  final baseTheme = AppThemes.byId(null).themeData;
  final theme = baseTheme.copyWith(
    textTheme: baseTheme.textTheme
        .apply(fontFamilyFallback: const ['NotoColorEmoji']),
    // The test engine draws the FAB's shadow as a hard black ring.
    floatingActionButtonTheme: baseTheme.floatingActionButtonTheme
        .copyWith(elevation: 0, highlightElevation: 0),
  );
  final boundary = GlobalKey();

  /// Pumps [screen] as the app's home. With [pushed], [screen] is pushed
  /// over a blank home instead, so it has its back button.
  Future<void> show(Widget screen, {bool pushed = false}) async {
    // A fresh tree per shot, so no state leaks between screens.
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: theme,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                padding: device.insets,
                viewPadding: device.insets,
              ),
              child: child!,
            ),
            home: !pushed
                ? screen
                : Builder(builder: (context) {
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      Navigator.of(context)
                          .push(MaterialPageRoute(builder: (_) => screen));
                    });
                    return const Scaffold();
                  }),
          ),
        ),
      );
    });
  }

  // The screens load through PowerSync and decode images off the test
  // clock, so pump with real delays until [ready] holds (pumpAndSettle
  // can't: some screens keep a spinner going).
  Future<void> waitFor(bool Function() ready, String what) async {
    for (var i = 0; i < 100 && !ready(); i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(ready(), isTrue, reason: 'waiting for $what');
    // Let the sparklines, logo and watermark finish loading.
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pump(const Duration(seconds: 1));
  }

  Future<void> shoot(String name) async {
    expect(tester.takeException(), isNull, reason: name);
    await tester.runAsync(() async {
      final obj = boundary.currentContext!.findRenderObject()!
          as RenderRepaintBoundary;
      final image = await obj.toImage(pixelRatio: device.pixelRatio);
      final bytes =
          await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
      final png = _encodeRgbPng(bytes!.buffer.asUint8List(), image.width,
          image.height, theme.scaffoldBackgroundColor);
      File('${outDir.path}/$name').writeAsBytesSync(png);
    });
  }

  /// Scrolls so [finder] sits at the top of its scroll view.
  Future<void> scrollToTop(Finder finder) async {
    await Scrollable.ensureVisible(tester.element(finder.first));
    await tester.pump(const Duration(milliseconds: 500));
  }

  final dives = data.listNotifier.dives;
  final hero = dives.indexWhere((d) => d.dcDiveNumber == _heroDiveNumber);

  Widget pager() => _Shell(
        index: 0,
        watermarkOpacity: settings.watermarkOpacity,
        child: DiveDetailPager(
          dives: dives,
          initialIndex: hero,
          diveDao: data.diveDao,
          annotationsDao: data.annotationsDao,
          equipmentDao: data.equipmentDao,
          settingsNotifier: settings,
          sequenceByDiveId: data.listNotifier.sequenceByDiveId,
        ),
      );

  // 1. The hero: the CCR profile with PPO2, setpoint and cell traces.
  await show(pager());
  await waitFor(() => find.byType(ProfileChart).evaluate().isNotEmpty,
      'the profile');
  await shoot('01-profile.png');

  // 2. The dive list.
  await show(_Shell(
    index: 0,
    watermarkOpacity: settings.watermarkOpacity,
    child: DiveListScreen(
      notifier: data.listNotifier,
      diveDao: data.diveDao,
      annotationsDao: data.annotationsDao,
      equipmentDao: data.equipmentDao,
      settingsNotifier: settings,
    ),
  ));
  await waitFor(
      () => find.byType(DiveTile).evaluate().length >= 6, 'the dive list');
  await shoot('02-dives.png');

  // 3. One O2 cell's mV across every dive since it was installed.
  await show(
    CellDetailScreen(
      dao: data.equipmentDao,
      diveDao: data.diveDao,
      annotationsDao: data.annotationsDao,
      settingsNotifier: settings,
      id: data.cellId,
    ),
    pushed: true,
  );
  await waitFor(() => find.byType(CellMvChart).evaluate().isNotEmpty,
      'the cell chart');
  await shoot('03-cell-mv.png');

  // 4. The same dive scrolled to its CNS / OTU / SurfGF / density tiles.
  await show(pager());
  await waitFor(() => find.text('SURFGF  %').evaluate().isNotEmpty,
      'the stat tiles');
  // Open the per-dive cell graph below the tiles.
  await tester.ensureVisible(find.text('Cell data'));
  await tester.tap(find.text('Cell data'));
  await tester.pump(const Duration(seconds: 1));
  await scrollToTop(find.text('PPO2  BAR'));
  await shoot('04-gas-deco.png');

  // 5. The planner with a computed CCR plan.
  final planNotifier =
      DivePlanNotifier(dao: _PlanDao(), settings: settings);
  addTearDown(planNotifier.dispose);
  await tester.runAsync(planNotifier.load);
  await show(_Shell(
    index: 1,
    watermarkOpacity: settings.watermarkOpacity,
    child: DivePlanScreen(
      notifier: planNotifier,
      settings: settings,
      acknowledgements:
          FakeUserAcknowledgementsDao(plannerWarningAccepted: true),
    ),
  ));
  await waitFor(
      () => find.text('OUTPUT — DIVE PLAN').evaluate().isNotEmpty, 'the plan');
  await scrollToTop(find.byType(DiveProfileChart));
  await shoot('05-planner.png');

  // 6. A trimix fill on the Gas tab.
  final blend = BlendNotifier(settings: settings)
    ..setTargetMix(18, 45)
    ..setCurrentMix(21, 35)
    ..setCurrentPressure(60);
  final session = AnalyzerSession(
    settings: settings,
    analysesDao: FakeGasAnalysesDao(),
    transportOptions: const [],
    keepAwake: (_) async {},
  );
  addTearDown(session.dispose);
  await show(_Shell(
    index: 2,
    watermarkOpacity: settings.watermarkOpacity,
    child: GasScreen(
      blend: blend,
      settings: settings,
      session: session,
      onHome: () {},
      analysesDao: FakeGasAnalysesDao(),
    ),
  ));
  await waitFor(
      () => find.byKey(const ValueKey('blend-plan-band')).evaluate().isNotEmpty,
      'the blend');
  await shoot('06-blend.png');

  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 1));
  debugDefaultTargetPlatformOverride = null;
}

void main() {
  // Opt-in tool, not a check: skipped unless APP_STORE_SCREENSHOTS is set.
  testWidgets('App Store screenshots, iPhone 6.9"',
      (tester) => _shootDevice(tester, _iphone),
      skip: !_enabled);
  testWidgets('App Store screenshots, iPad 13"',
      (tester) => _shootDevice(tester, _ipad),
      skip: !_enabled);
}
