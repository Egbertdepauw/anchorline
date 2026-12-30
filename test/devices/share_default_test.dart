/// Pins what the real share sheet call receives, for both recordings that
/// are shared. The callers' own tests replace the call through a seam, so
/// only this file sees the subject.
library;

import 'dart:io';

import 'package:ccrlogger/devices/fit/fit_share.dart';
import 'package:ccrlogger/devices/libdc/download_share.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../_helpers/fit_test_support.dart';

/// share_plus' own channel; with no plugin registered a test reaches it.
const _channel = MethodChannel('dev.fluttercommunity.plus/share');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  late List<MethodCall> calls;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('share_default_test');
    calls = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, (call) async {
      calls.add(call);
      return '';
    });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
    dir.deleteSync(recursive: true);
  });

  /// The one share sheet call: its file, type, subject, text and anchor.
  void expectShared({
    required String extension,
    required String mimeType,
    required String subject,
    required String text,
  }) {
    expect(calls.single.method, 'shareFiles');
    final args = (calls.single.arguments as Map).cast<String, Object?>();
    expect((args['paths'] as List).single, endsWith(extension));
    expect(args['mimeTypes'], [mimeType]);
    expect(args['subject'], subject);
    expect(args['text'], text);
    expect(
      [
        args['originX'],
        args['originY'],
        args['originWidth'],
        args['originHeight'],
      ],
      [1.0, 2.0, 3.0, 4.0],
    );
  }

  test('a FIT recording', () async {
    await shareFitDive(
      diveId: 'd1',
      vendor: 'Garmin',
      loadRawBlob: (_) async => fitBlob(),
      origin: const Rect.fromLTWH(1, 2, 3, 4),
      tempDir: () async => dir,
      isLinux: false,
    );
    expectShared(
      extension: '.fit',
      mimeType: 'application/octet-stream',
      subject: 'Anchorline dive',
      text: kFitShareText,
    );
  });

  test('a download recording', () async {
    await shareDownload(
      recordingText: 'LOG line',
      extraHeader: const [],
      origin: const Rect.fromLTWH(1, 2, 3, 4),
      tempDir: () async => dir,
      isLinux: false,
    );
    expectShared(
      extension: '.txt',
      mimeType: 'text/plain',
      subject: 'Anchorline dive computer download',
      text: kDownloadShareText,
    );
  });
}
