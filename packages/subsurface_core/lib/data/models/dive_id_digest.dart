/// The parts every dive id scheme shares: Shearwater (`generateDiveId`), FIT
/// (`fitDiveId`) and libdivecomputer (`libdcDiveId`).
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Hex characters of the sha256 that a dive id keeps.
const int _diveIdLength = 32;

/// The dive id for [key], the text a scheme builds from a dive's identity.
///
/// Ids are frozen at first import: a change here would duplicate every dive
/// a user has.
String diveIdDigest(String key) =>
    sha256.convert(utf8.encode(key)).toString().substring(0, _diveIdLength);

/// Lower-case hex of [bytes], two characters each. Part of the
/// libdivecomputer dive ids and of the stored fingerprints, so as frozen as
/// [diveIdDigest].
String bytesToHex(List<int> bytes) =>
    [for (final b in bytes) b.toRadixString(16).padLeft(2, '0')].join();
