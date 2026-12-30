/// Shares the original FIT file behind one imported dive, so a tester can send
/// it to us. A file can hold several dive sessions and each keeps all of it,
/// so what is shared is the complete recording, not one dive cut out of it.
library;

import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:fit_reader/fit_reader.dart';

import '../share_file.dart';
import 'fit_inputs.dart' show fitModelLabel;

/// The text that goes with the file. It says plainly what the file holds.
const String kFitShareText =
    "This file is your watch's complete original recording, which can hold "
    "more than one dive. It contains the dives, the watch's serial number, "
    'and any GPS positions and heart rate it logged. Send it to '
    'recordings@anchorline.eu or attach it to an issue at '
    'github.com/Egbertdepauw/anchorline/issues so we can check your model.';

String _slug(String s) {
  final t = s
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  return t.isEmpty ? 'dive' : t;
}

/// Shares the original FIT file that dive [diveId] came from, named
/// `<vendor>-<product>-<yyyymmdd-HHmmss>.fit`. [loadRawBlob] returns the stored
/// raw blob (the `ALFT` envelope) of a dive; the file holds all the FIT bytes
/// out of it, exactly as the watch wrote them.
///
/// Delivery, [origin] and the return value are those of [shareFile].
///
/// Throws [StateError] when the dive has no raw blob on this device.
///
/// [now], [tempDir], [downloadsDir], [isLinux] and [share] are test seams.
Future<String?> shareFitDive({
  required String diveId,
  required String vendor,
  String? product,
  required Future<Uint8List?> Function(String diveId) loadRawBlob,
  Rect? origin,
  DateTime Function()? now,
  Future<Directory> Function()? tempDir,
  Future<Directory?> Function()? downloadsDir,
  bool? isLinux,
  ShareFileFn? share,
}) async {
  final blob = await loadRawBlob(diveId);
  if (blob == null) {
    throw StateError('no raw blob for this dive on this device');
  }
  final name = [
    _slug(fitModelLabel(vendor, product)),
    shareFileStamp((now ?? DateTime.now)()),
  ].join('-');
  return shareFile(
    bytes: FitEnvelope.decode(blob).fit,
    fileName: '$name.fit',
    mimeType: 'application/octet-stream',
    subject: 'Anchorline dive',
    message: kFitShareText,
    origin: origin,
    tempDir: tempDir,
    downloadsDir: downloadsDir,
    isLinux: isLinux,
    share: share,
  );
}
