/// UUID generation and formatting (RFC 4122), shared by everything that
/// creates a row id. Hand-rolled so the app needs no `uuid` dependency, and
/// done in Dart because PowerSync's SQLite has no `uuid()` function.
///
/// Pure Dart: no Flutter, no I/O.
library;

import 'dart:math' as math;

/// Bytes in a UUID.
const int _uuidBytes = 16;

/// The byte whose high nibble carries the version, and the bits of it that
/// stay as given.
const int _versionByte = 6;
const int _versionKeepMask = 0x0f;

/// The byte whose top two bits carry the variant, the bits of it that stay as
/// given, and the `10` pattern that marks an RFC 4122 UUID.
const int _variantByte = 8;
const int _variantKeepMask = 0x3f;
const int _variantRfc4122 = 0x80;

/// Byte positions that start a new hyphenated group (8-4-4-4-12 digits).
const Set<int> _groupStarts = {4, 6, 8, 10};

/// A random (version 4) UUID, lowercase and hyphenated.
String uuidV4() {
  final random = math.Random.secure();
  return uuidFromBytes(
    List<int>.generate(_uuidBytes, (_) => random.nextInt(256)),
    version: 4,
  );
}

/// The first 16 of [bytes] as a lowercase, hyphenated UUID, with [version] and
/// the RFC 4122 variant written over the bits reserved for them. [bytes] may
/// be longer (a SHA-1 digest for version 5) and is not modified.
String uuidFromBytes(List<int> bytes, {required int version}) {
  final uuid = bytes.sublist(0, _uuidBytes);
  uuid[_versionByte] = (uuid[_versionByte] & _versionKeepMask) | (version << 4);
  uuid[_variantByte] =
      (uuid[_variantByte] & _variantKeepMask) | _variantRfc4122;

  final text = StringBuffer();
  for (var i = 0; i < _uuidBytes; i++) {
    if (_groupStarts.contains(i)) text.write('-');
    text.write(uuid[i].toRadixString(16).padLeft(2, '0'));
  }
  return text.toString();
}
