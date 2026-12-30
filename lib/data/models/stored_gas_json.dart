/// Decodes the `gas_mixes_json` and `tanks_json` columns of a stored dive.
library;

import 'dart:convert';

import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix, DiveTank;

/// What a decoder does with JSON it can't read.
enum OnMalformedJson {
  /// Let the error through. For screens and merges, where an empty gas list
  /// would show wrong numbers as if they were right.
  fail,

  /// Return an empty list. For work over all dives, such as the Subsurface
  /// sync, where one bad row must not stop the rest.
  returnEmpty,
}

/// The gas list of a `gas_mixes_json` column. An empty string counts as
/// malformed: every dive is stored with at least `[]`.
List<DiveGasMix> decodeGasMixesJson(
  String json, {
  required OnMalformedJson onMalformed,
}) =>
    _decodeList(json, DiveGasMix.fromJson, onMalformed);

/// The tank list of a `tanks_json` column. Null and the empty string mean no
/// tanks were logged, and give an empty list either way.
List<DiveTank> decodeTanksJson(
  String? json, {
  required OnMalformedJson onMalformed,
}) {
  if (json == null || json.isEmpty) return const [];
  return _decodeList(json, DiveTank.fromJson, onMalformed);
}

List<T> _decodeList<T>(
  String json,
  T Function(Map<String, dynamic>) fromJson,
  OnMalformedJson onMalformed,
) {
  try {
    return [
      for (final e in jsonDecode(json) as List)
        fromJson(e as Map<String, dynamic>),
    ];
  } catch (_) {
    if (onMalformed == OnMalformedJson.fail) rethrow;
    return const [];
  }
}
