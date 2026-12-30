/// One download shape for every dive computer engine.
///
/// The source opens a connection, downloads, parses, and emits a
/// [ConvertedDive] plus the raw blob per dive. The import notifier only
/// commits. Some engines (libdivecomputer) cannot list dives before
/// downloading and only learn the computer's identity during the download,
/// hence [DiveDownloadSource.canListDives] and [DiveSourceIdentified].
library;

import 'dart:typed_data';

import 'package:subsurface_core/shearwater/parser/dive_converter.dart';
import 'package:subsurface_core/shearwater/parser/hardware.dart';

/// Who the connected computer is.
class DcIdentity {
  final String vendor;

  /// Null when the model isn't known.
  final String? product;
  final int serial;

  /// Engine family and model code. Both null for a Shearwater.
  final int? family;
  final int? modelCode;

  /// Null when the computer doesn't tell it.
  final int? firmware;

  /// [ShearwaterModel.unknown] outside Shearwater.
  final ShearwaterModel dcModel;

  /// What `dive_computers.model` holds: the Shearwater hardware id.
  final int computerModel;

  /// Key for the per-computer import state (last fingerprint). Shearwater:
  /// the hex serial string, as before.
  final String importStateKey;

  /// Text for the import screen.
  final String modelLabel;
  final String serialLabel;
  final String firmwareLabel;

  const DcIdentity({
    required this.vendor,
    this.product,
    required this.serial,
    this.family,
    this.modelCode,
    this.firmware,
    required this.dcModel,
    required this.computerModel,
    required this.importStateKey,
    required this.modelLabel,
    required this.serialLabel,
    required this.firmwareLabel,
  });
}

/// A dive on the computer, as far as its listing tells.
class DiveListing {
  /// The computer's own dive number.
  final int diveNumber;

  /// Epoch seconds of the clock the diver saw, read as if it were UTC (see
  /// `data/dive_clock.dart`).
  final int startTimestamp;
  final int endTimestamp;

  /// Identifies the dive on its computer; a later download can stop at it.
  final Uint8List fingerprint;

  /// The computed dive id.
  final String diveId;

  /// Extra listing facts a source may know (FIT files do). Null when unknown.
  final double? maxDepthMeters;
  final int? durationSeconds;

  /// The computer's name, for lists that mix computers.
  final String? modelLabel;

  /// A short note the picker shows beside the dive.
  final String? flag;

  /// Whether the picker ticks this dive by default.
  final bool preselected;

  const DiveListing({
    required this.diveNumber,
    required this.startTimestamp,
    required this.endTimestamp,
    required this.fingerprint,
    required this.diveId,
    this.maxDepthMeters,
    this.durationSeconds,
    this.modelLabel,
    this.flag,
    this.preselected = true,
  });
}

sealed class DiveSourceEvent {
  const DiveSourceEvent();
}

class DiveSourceProgress extends DiveSourceEvent {
  /// 0-based.
  final int diveIndex;

  /// Null when the engine can't tell before the end (libdivecomputer).
  final int? totalDives;

  /// Progress within the dive. libdivecomputer counts the whole download
  /// here, in units of its own.
  final int diveBytes;

  /// Null when unknown.
  final int? diveTotalBytes;

  /// Null when the engine cannot list dives.
  final DiveListing? listing;

  const DiveSourceProgress({
    required this.diveIndex,
    this.totalDives,
    required this.diveBytes,
    this.diveTotalBytes,
    this.listing,
  });
}

/// The computer is known. Comes before its first dive.
class DiveSourceIdentified extends DiveSourceEvent {
  final DcIdentity identity;

  const DiveSourceIdentified(this.identity);
}

/// A dive that was downloaded and parsed.
class DiveSourceDive extends DiveSourceEvent {
  /// Null when the engine cannot list dives.
  final DiveListing? listing;
  final ConvertedDive converted;

  /// What is stored for a later re-parse, in the engine's own format.
  final Uint8List rawBlob;
  final Uint8List fingerprint;

  /// Version of the engine's reader that made [converted].
  final int parserVersion;

  const DiveSourceDive({
    required this.listing,
    required this.converted,
    required this.rawBlob,
    required this.fingerprint,
    required this.parserVersion,
  });
}

/// A dive that came down but can't be read. The download carries on.
class DiveSourceDiveFailed extends DiveSourceEvent {
  /// Null when the engine cannot list dives.
  final DiveListing? listing;
  final Object error;
  final StackTrace stack;

  const DiveSourceDiveFailed({
    required this.listing,
    required this.error,
    required this.stack,
  });
}

/// A dive the computer would not send. Nothing was downloaded for it, so
/// there is nothing to import; the download carries on with the next dive.
/// Only Shearwater emits it (#261).
class DiveSourceDiveRefused extends DiveSourceEvent {
  final DiveListing listing;

  /// The computer's reason code; for a Shearwater the NRC of the NAK it
  /// answered the dive's download init with.
  final int errorCode;

  const DiveSourceDiveRefused({required this.listing, required this.errorCode});
}

/// The end of a download, for engines that learn the result of the whole
/// download only at its end (libdivecomputer). Shearwater never emits it.
class DiveSourceFinished extends DiveSourceEvent {
  /// Where the fingerprint is saved. Null only when the download never
  /// started (the source was closed first).
  final String? importStateKey;

  /// The newest dive's fingerprint, to save once the import itself had no
  /// failed dive. Null after a cancel or a failed download.
  final Uint8List? fingerprintToKeep;

  /// The recording of the download as text: the log and every dive's
  /// envelope, plus every read and write when a recording was asked for.
  /// Null only when the download never started.
  final String? recordingText;

  const DiveSourceFinished({
    this.importStateKey,
    this.fingerprintToKeep,
    this.recordingText,
  });
}

abstract class DiveDownloadSource {
  /// Null until the computer is known (libdivecomputer learns it during the
  /// download and announces it with [DiveSourceIdentified]).
  DcIdentity? get identity;

  /// Whether [listDives] works, so the diver can pick dives first.
  bool get canListDives;

  /// Throws [UnsupportedError] when [canListDives] is false.
  Future<List<DiveListing>> listDives({Uint8List? sinceFingerprint});

  /// Downloads [selection] (every dive when null, or when the engine cannot
  /// list), newer than [sinceFingerprint] when given.
  ///
  /// A [selection] entry must have been returned by this source's latest
  /// [listDives]; any other entry makes the stream throw a [StateError].
  ///
  /// Cancelling the subscription stops delivery but does not disconnect;
  /// only [close] does.
  Stream<DiveSourceEvent> download({
    List<DiveListing>? selection,
    Uint8List? sinceFingerprint,
  });

  /// Disconnects. Idempotent and time-bounded: safe to call twice, and it
  /// returns even when the device never acknowledges the shutdown.
  Future<void> close();
}
