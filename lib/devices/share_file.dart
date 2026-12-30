/// Hands a prepared recording to the user: the share sheet, or a saved file on
/// Linux.
library;

import 'dart:io';
import 'dart:ui' show Rect;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

/// Opens the share sheet for [file] with [text]. [origin] anchors the iPad
/// and macOS popover.
typedef ShareFileFn = Future<void> Function(
    XFile file, String text, Rect? origin);

/// [t] as `yyyymmdd-HHmmss`, for file names. The seconds keep two shares made
/// in one minute from overwriting each other.
String shareFileStamp(DateTime t) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${t.year.toString().padLeft(4, '0')}${two(t.month)}${two(t.day)}'
      '-${two(t.hour)}${two(t.minute)}${two(t.second)}';
}

/// Writes [bytes] as [fileName] to the temporary directory and shares that
/// file as [mimeType], with [subject] and [message].
///
/// Linux has no share sheet (share_plus throws there), so the file is saved to
/// the user's Downloads folder instead (the temporary directory when there is
/// none) and its path is returned for the screen to show. Elsewhere the return
/// value is null and the share sheet opens, anchored at [origin]. Windows has
/// a share sheet from Windows 10 1809 on.
///
/// [tempDir], [downloadsDir], [isLinux] and [share] are test seams; [share]
/// replaces the whole share_plus call, [subject] included.
Future<String?> shareFile({
  required List<int> bytes,
  required String fileName,
  required String mimeType,
  required String subject,
  required String message,
  Rect? origin,
  Future<Directory> Function()? tempDir,
  Future<Directory?> Function()? downloadsDir,
  bool? isLinux,
  ShareFileFn? share,
}) async {
  final linux = isLinux ?? (!kIsWeb && Platform.isLinux);
  Directory? dir;
  if (linux) {
    try {
      dir = await (downloadsDir ?? getDownloadsDirectory)();
    } catch (_) {
      dir = null;
    }
  }
  dir ??= await (tempDir ?? getTemporaryDirectory)();
  final path = p.join(dir.path, fileName);
  await File(path).writeAsBytes(bytes);
  if (linux) return path;
  final file = XFile(path, name: fileName, mimeType: mimeType);
  if (share != null) {
    await share(file, message, origin);
  } else {
    await SharePlus.instance.share(ShareParams(
      files: [file],
      subject: subject,
      text: message,
      // share_plus on iOS rejects a null origin (#232).
      sharePositionOrigin: origin,
    ));
  }
  return null;
}
