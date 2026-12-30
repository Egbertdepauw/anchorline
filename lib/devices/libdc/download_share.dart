/// Shares a libdivecomputer download recording as a file, so a tester can send
/// it to us.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Rect;

import '../share_file.dart';

/// Files above this size are gzipped before sharing.
const int kShareGzipAboveBytes = 10 * 1024 * 1024;

/// The text that goes with the file. It says plainly what the file holds.
const String kDownloadShareText =
    "This file is a recording of your dive computer's download. It contains "
    'the dives on the computer, its serial number and any GPS positions it '
    'logged. Send it to recordings@anchorline.eu or attach it to an issue at '
    'github.com/Egbertdepauw/anchorline/issues so we can check your '
    'computer.';

/// Shares `anchorline-download-<yyyymmdd-HHmmss>.txt`: the header
/// ([extraHeader], one entry per line) followed by [recordingText]. Above
/// [gzipAboveBytes] the file is gzipped to `.txt.gz` instead.
///
/// Delivery, [origin] and the return value are those of [shareFile].
///
/// [now], [tempDir], [downloadsDir], [isLinux], [share] and [gzipAboveBytes]
/// are test seams.
Future<String?> shareDownload({
  required String recordingText,
  required List<String> extraHeader,
  Rect? origin,
  DateTime Function()? now,
  Future<Directory> Function()? tempDir,
  Future<Directory?> Function()? downloadsDir,
  bool? isLinux,
  ShareFileFn? share,
  int gzipAboveBytes = kShareGzipAboveBytes,
}) {
  final name =
      'anchorline-download-${shareFileStamp((now ?? DateTime.now)())}.txt';
  final text = StringBuffer('Anchorline dive computer download\n');
  for (final line in extraHeader) {
    text.writeln(line);
  }
  text
    ..writeln()
    ..write(recordingText);

  // Decide from the encoded size before writing, so only one file is made.
  final bytes = utf8.encode(text.toString());
  final zip = bytes.length > gzipAboveBytes;
  return shareFile(
    bytes: zip ? gzip.encode(bytes) : bytes,
    fileName: zip ? '$name.gz' : name,
    mimeType: zip ? 'application/gzip' : 'text/plain',
    subject: 'Anchorline dive computer download',
    message: kDownloadShareText,
    origin: origin,
    tempDir: tempDir,
    downloadsDir: downloadsDir,
    isLinux: isLinux,
    share: share,
  );
}
