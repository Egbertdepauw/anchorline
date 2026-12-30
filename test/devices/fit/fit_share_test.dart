import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:ccrlogger/devices/dive_download_source.dart';
import 'package:ccrlogger/devices/fit/fit_file_source.dart';
import 'package:ccrlogger/devices/fit/fit_inputs.dart';
import 'package:ccrlogger/devices/fit/fit_share.dart';
import 'package:fit_reader/fit_reader.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:share_plus/share_plus.dart';

import '../../../packages/fit_reader/test/support/fit_writer.dart';
import '../../_helpers/fit_test_support.dart';

/// FIT base types of the fields written below.
const _enumT = 0x00, _u16 = 0x84, _u32 = 0x86, _u32z = 0x8C;

/// One watch file holding two CCR dives, an hour apart.
Uint8List twoSessionFile() {
  const first = 1061159483, second = first + 3600;
  return buildFit([
    const FitMessageSpec(0, {
      0: (_enumT, 4),
      1: (_u16, 1),
      2: (_u16, 2859),
      3: (_u32z, 1000000001),
      4: (_u32, first),
    }),
    const FitMessageSpec(12, {0: (_enumT, 53), 1: (_enumT, 63)}),
    for (final start in [first, second]) ...[
      for (var i = 0; i <= 6; i++)
        FitMessageSpec(20, {253: (_u32, start + i), 92: (_u32, i * 1000)}),
      FitMessageSpec(18, {
        253: (_u32, start + 6),
        2: (_u32, start),
        5: (_enumT, 53),
        6: (_enumT, 63),
        7: (_u32, 6000),
      }),
    ],
  ]);
}

void main() {
  late Directory dir;
  late List<({XFile file, String text, Rect? origin})> shared;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('fit_share_test');
    shared = [];
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Future<String?> run({bool linux = false, Directory? downloads}) {
    final fit = fitFixtureBytes();
    return shareFitDive(
      diveId: 'd1',
      vendor: 'Garmin',
      product: 'Descent Mk3i',
      loadRawBlob: (id) async => id == 'd1' ? fitBlob(fit) : null,
      origin: const Rect.fromLTWH(1, 2, 3, 4),
      now: () => DateTime(2026, 11, 17, 9, 5, 7),
      tempDir: () async => dir,
      downloadsDir: () async => downloads,
      isLinux: linux,
      share: (file, text, origin) async =>
          shared.add((file: file, text: text, origin: origin)),
    );
  }

  test('the shared file is the FIT bytes from the envelope, named by brand '
      'and date', () async {
    final saved = await run();

    expect(saved, isNull);
    expect(shared, hasLength(1));
    final s = shared.single;
    expect(s.file.name, 'garmin-descent-mk3i-20261117-090507.fit');
    expect(File(s.file.path).readAsBytesSync(), fitFixtureBytes());
    // iOS rejects a share without an origin (#232).
    expect(s.origin, const Rect.fromLTWH(1, 2, 3, 4));
  });

  test('the text says the whole original recording is shared', () async {
    await run();

    expect(
        shared.single.text,
        "This file is your watch's complete original recording, which can "
        "hold more than one dive. It contains the dives, the watch's serial "
        'number, and any GPS positions and heart rate it logged. Send it to '
        'recordings@anchorline.eu or attach it to an issue at '
        'github.com/Egbertdepauw/anchorline/issues so we can check your '
        'model.');
  });

  test('Linux saves to Downloads and returns the path, with no share sheet',
      () async {
    final downloads = Directory('${dir.path}/Downloads')..createSync();
    final saved = await run(linux: true, downloads: downloads);

    expect(saved, '${downloads.path}/garmin-descent-mk3i-20261117-090507.fit');
    expect(File(saved!).readAsBytesSync(), fitFixtureBytes());
    expect(shared, isEmpty);
  });

  test('Linux without a Downloads folder falls back to the temp dir',
      () async {
    final saved = await run(linux: true);
    expect(saved, startsWith(dir.path));
  });

  test('a product name that starts with the vendor is not doubled in the '
      'file name', () async {
    await shareFitDive(
      diveId: 'd1',
      vendor: 'Garmin',
      product: 'Garmin product 4999',
      loadRawBlob: (_) async => fitBlob(),
      now: () => DateTime(2026, 11, 17, 9, 5, 7),
      tempDir: () async => dir,
      isLinux: false,
      share: (f, t, o) async => shared.add((file: f, text: t, origin: o)),
    );
    expect(shared.single.file.name, 'garmin-product-4999-20261117-090507.fit');
  });

  test('a dive from a file with two sessions shares the whole file', () async {
    final fit = twoSessionFile();
    final input = File('${dir.path}/two.fit')..writeAsBytesSync(fit);
    final source = FitFileSource(
      inputs: [FitFileInput(input.path)],
      workDir: Directory('${dir.path}/work'),
    );
    final events = await source.download().toList();
    await source.close();
    final dives = events.whereType<DiveSourceDive>().toList();
    expect(dives, hasLength(2));

    await shareFitDive(
      diveId: dives.last.converted.dive.id,
      vendor: 'Garmin',
      loadRawBlob: (_) async => dives.last.rawBlob,
      tempDir: () async => dir,
      isLinux: false,
      share: (f, t, o) async => shared.add((file: f, text: t, origin: o)),
    );

    final bytes = File(shared.single.file.path).readAsBytesSync();
    expect(bytes, fit);
    expect(readFitDives(bytes).sessions, hasLength(2));
  });

  test('a dive with no raw blob on this device is an error', () async {
    await expectLater(
      shareFitDive(
        diveId: 'gone',
        vendor: 'Garmin',
        loadRawBlob: (_) async => null,
        tempDir: () async => dir,
        isLinux: false,
        share: (f, t, o) async {},
      ),
      throwsStateError,
    );
  });
}
