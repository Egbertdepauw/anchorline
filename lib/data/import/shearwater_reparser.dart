import 'dart:isolate';
import 'dart:typed_data';

import 'package:subsurface_core/shearwater/parser/dive_converter.dart';
import 'package:subsurface_core/shearwater/parser/hardware.dart';

import '../../shearwater/parser/dive_parser.dart';
import '../../shearwater/parser/parser_version.dart';
import 'stored_dive_reparser.dart';

/// Parses and converts one raw blob. Gets only sendable data so it can run in
/// another isolate.
typedef ParseRunner = Future<ConvertedDive> Function(
    Uint8List bytes, int modelIndex, int serial, int diveNumber);

ConvertedDive _parseAndConvert(
    Uint8List bytes, int modelIndex, int serial, int diveNumber) {
  final model = ShearwaterModel.values[modelIndex];
  final parsed = ShearwaterDiveParser(model: model).parse(bytes);
  return DiveConverter.convert(
    parsed: parsed,
    dcSerial: serial,
    dcDiveNumber: diveNumber,
    dcModel: model,
  );
}

/// The production [ParseRunner]: parse and conversion run in a background
/// isolate. The arguments are bytes and ints; the [ConvertedDive] that comes
/// back is plain Dart data (no closures, no native handles), so it crosses the
/// isolate boundary by copy.
Future<ConvertedDive> defaultParseRunner(
        Uint8List bytes, int modelIndex, int serial, int diveNumber) =>
    Isolate.run(() => _parseAndConvert(bytes, modelIndex, serial, diveNumber));

/// What the re-parse needs to know about a stored Shearwater dive.
typedef _Candidate = ({
  String id,
  int? dcModel,
  int? dcSerial,
  int? dcDiveNumber
});

/// The [StoredDiveReparser] for Shearwater dives (`dc_family IS NULL`).
class ShearwaterReparser extends StoredDiveReparser<_Candidate> {
  ShearwaterReparser({
    required super.diveDao,
    required super.drift,
    required super.report,
    required super.waitUntilSynced,
    ParseRunner? parse,
  }) : super(
          parserVersion: kShearwaterParserVersion,
          candidates: diveDao.reparseCandidates,
          idOf: (c) => c.id,
          convert: (c, blob) =>
              _convertStored(c, blob, parse ?? defaultParseRunner),
        );
}

/// Throws when this build cannot use the stored model index or identity, or
/// when the parse throws.
Future<ConvertedDive> _convertStored(
    _Candidate c, Uint8List blob, ParseRunner parse) async {
  final model = c.dcModel, serial = c.dcSerial, number = c.dcDiveNumber;
  if (model == null || serial == null || number == null) {
    throw ArgumentError('dive row without model, serial or number');
  }
  if (model < 0 || model >= ShearwaterModel.values.length) {
    throw RangeError.index(model, ShearwaterModel.values, 'dc_model');
  }
  return parse(blob, model, serial, number);
}
