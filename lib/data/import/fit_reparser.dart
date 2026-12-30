import 'dart:isolate';
import 'dart:typed_data';

import 'package:fit_reader/fit_reader.dart';
import 'package:subsurface_core/subsurface_core.dart' show ConvertedDive;

import 'stored_dive_reparser.dart';

/// Parses the FIT file inside one stored raw blob. Gets only sendable data
/// (the FIT bytes) so it can run in another isolate.
typedef FitParseRunner = Future<List<ConvertedDive>> Function(Uint8List fit);

/// The production [FitParseRunner]: the parse runs in a background isolate.
/// The [ConvertedDive]s that come back are plain Dart data, so they cross
/// the isolate boundary by copy.
Future<List<ConvertedDive>> defaultFitParseRunner(Uint8List fit) =>
    Isolate.run(() => mapFitFile(fit));

/// What the re-parse needs to know about a stored FIT dive.
typedef _Candidate = ({String id, String? dcFingerprint});

/// The [StoredDiveReparser] for FIT dives (`dc_family = -1`).
class FitReparser extends StoredDiveReparser<_Candidate> {
  FitReparser({
    required super.diveDao,
    required super.drift,
    required super.report,
    required super.waitUntilSynced,
    FitParseRunner? parse,
  }) : super(
          parserVersion: kFitParserVersion,
          candidates: diveDao.fitReparseCandidates,
          idOf: (c) => c.id,
          convert: (c, blob) =>
              _convertStored(c, blob, parse ?? defaultFitParseRunner),
        );
}

/// A file can hold several dives, so the one to refresh is picked by the
/// stored `dc_fingerprint`. Throws when the row has none, the blob is no FIT
/// envelope, the parse throws, or the file does not hold the stored dive.
Future<ConvertedDive> _convertStored(
    _Candidate c, Uint8List blob, FitParseRunner parse) async {
  final fingerprint = c.dcFingerprint;
  if (fingerprint == null) {
    throw ArgumentError('dive row without a fingerprint');
  }
  ConvertedDive? converted;
  for (final d in await parse(FitEnvelope.decode(blob).fit)) {
    if (d.dive.dcFingerprint == fingerprint) converted = d;
  }
  if (converted == null) {
    throw StateError('the stored file has no dive with this fingerprint');
  }
  return converted;
}
