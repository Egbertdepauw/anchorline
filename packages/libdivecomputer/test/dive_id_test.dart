import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:libdivecomputer/libdivecomputer.dart';
import 'package:test/test.dart';

void main() {
  test('libdcDiveId hashes "libdc:<vendor>:<decimal serial>:<lower hex>" '
      'and keeps 32 hex', () {
    final id = libdcDiveId(
      vendor: 'Divesoft',
      serial: 1234567,
      fingerprint: Uint8List.fromList([0xde, 0xad, 0xbe, 0xef]),
    );
    final expected = sha256
        .convert(utf8.encode('libdc:Divesoft:1234567:deadbeef'))
        .toString()
        .substring(0, 32);
    expect(id, expected);
    expect(id, hasLength(32));
    expect(id, matches(RegExp(r'^[0-9a-f]{32}$')));
  });

  test('a dive without a fingerprint takes its id from its bytes', () {
    final a = Uint8List.fromList([1, 2, 3]);
    final b = Uint8List.fromList([1, 2, 4]);
    String id(Uint8List data) => libdcDiveId(
      vendor: 'Ratio',
      serial: 77,
      fingerprint: Uint8List(0),
      data: data,
    );
    final expected = sha256
        .convert(utf8.encode('libdc:Ratio:77:${sha256.convert(a)}'))
        .toString()
        .substring(0, 32);
    expect(id(a), expected);
    expect(id(a), isNot(id(b)), reason: 'two such dives, two ids');
    // With a fingerprint the bytes play no part.
    final fingerprint = Uint8List.fromList([9, 9]);
    expect(
      libdcDiveId(vendor: 'Ratio', serial: 77, fingerprint: fingerprint, data: a),
      libdcDiveId(vendor: 'Ratio', serial: 77, fingerprint: fingerprint),
    );
    expect(
      () => libdcDiveId(vendor: 'Ratio', serial: 77, fingerprint: Uint8List(0)),
      throwsArgumentError,
    );
  });

  test('libdcDiveId keeps its ids; these literals must never change', () {
    // Ids are frozen at first import: a changed one duplicates every dive a
    // user has. If this fails, the code is wrong, not the literal.
    expect(
      libdcDiveId(
        vendor: 'Divesoft',
        serial: 1234567,
        fingerprint: Uint8List.fromList([0xde, 0xad, 0xbe, 0xef]),
      ),
      '0869d5128a57929d93478b3a7f0c60cb',
    );
    expect(
      libdcDiveId(
        vendor: 'Ratio',
        serial: 77,
        fingerprint: Uint8List.fromList([0x00, 0x0a, 0xff]),
      ),
      '839422795e710b1d9ba025a6b29588b9',
      reason: 'the hex is zero padded',
    );
    expect(
      libdcDiveId(
        vendor: 'Ratio',
        serial: 77,
        fingerprint: Uint8List(0),
        data: Uint8List.fromList([1, 2, 3]),
      ),
      '22b1f3f4abac19f8ac21261b69be8c13',
      reason: 'without a fingerprint, from the bytes',
    );
  });

  test('fingerprintHex is lower case and zero padded', () {
    expect(
      fingerprintHex(Uint8List.fromList([0x00, 0x0a, 0xFF])),
      '000aff',
    );
    expect(fingerprintHex(Uint8List(0)), '');
  });
}
