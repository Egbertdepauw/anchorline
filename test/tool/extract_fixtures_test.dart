import 'dart:io';
import 'dart:typed_data';

import 'package:ccrlogger/shearwater/ble/packet.dart';
import 'package:ccrlogger/shearwater/ble/slip_codec.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:subsurface_core/shearwater/parser/constants.dart';

import '../../tool/extract_fixtures.dart';

/// Offset of the synthetic dive; any address other than the manifest's works.
const _diveAddress = 0x80001000;

/// One trace line in the `combined.txt` format of extract_libdc_log.py.
String _line(String direction, Uint8List bytes) {
  final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join(' ');
  return '$direction (${bytes.length} bytes): $hex';
}

String _request(List<int> payload) {
  final packet = Packet.buildRequest(Uint8List.fromList(payload));
  return BleSlipCodec.encode(packet).map((f) => _line('W', f)).join('\n');
}

String _response(List<int> payload) {
  final packet = Uint8List.fromList(
      [0x01, 0xFF, payload.length + 1, 0x00, ...payload]);
  return BleSlipCodec.encode(packet).map((f) => _line('R', f)).join('\n');
}

/// LRE-encodes [literals] as 9-bit values, adding the end marker if [end].
List<int> _lre(List<int> literals, {bool end = false}) {
  final bits = StringBuffer();
  for (final b in literals) {
    bits.write((0x100 | b).toRadixString(2).padLeft(9, '0'));
  }
  if (end) bits.write('0' * 9);
  final text = bits.toString();
  final padded = text.padRight((text.length + 7) ~/ 8 * 8, '0');
  return [
    for (var i = 0; i < padded.length; i += 8)
      int.parse(padded.substring(i, i + 8), radix: 2),
  ];
}

/// Eight literals fill nine whole bytes, so a block stays 9-bit aligned.
final _firstHalf = List<int>.generate(8, (i) => i + 1);
final _secondHalf = List<int>.generate(8, (i) => i + 9);

/// The exchange for one compressed download whose block responses are
/// [blocks], each given as the whole response line(s).
String _download(List<String> blocks) => [
      _request([
        0x35, 0x10, 0x34, //
        0x80, 0x00, 0x10, 0x00, // _diveAddress
        0xFF, 0xFF, 0xFF,
      ]),
      _response([0x75, 0x10, 0x92]),
      for (var i = 0; i < blocks.length; i++) ...[
        _request([0x36, i + 1]),
        blocks[i],
      ],
      _request([0x37]),
      _response([0x77, 0x00]),
    ].join('\n');

String _block(int number, List<int> data) => _response([0x76, number, ...data]);

void main() {
  group('replaying the recorded Petrel 3 trace', () {
    late ReplayResult result;

    setUpAll(() {
      result = replayTrace(
          File('test/fixtures/raw/subsurface2.combined.txt')
              .readAsStringSync(),
          log: (_) {});
    });

    test('reads the manifest start and end times', () {
      final dive = result.entries.firstWhere((e) => e.diveNumber == 718);
      expect(dive.startTimestamp, 0x69E4A356);
      expect(dive.endTimestamp, 0x69E4B0B5);
    });

    test('reproduces the checked-in fixtures byte for byte', () {
      // The capture stops in the middle of a ninth download (dive #710).
      expect(result.failures.single.address, 0x807C9CE0);
      expect(result.manifest,
          File('test/fixtures/manifest.bin').readAsBytesSync());
      final numbers = {for (final e in result.entries) e.address: e.diveNumber};
      final blobs = {
        for (final d in result.diveBlobs.entries) numbers[d.key]: d.value,
      };
      expect(blobs.keys, unorderedEquals([for (var n = 711; n <= 718; n++) n]));
      for (final blob in blobs.entries) {
        expect(
            blob.value,
            File('test/fixtures/dives/dive_${blob.key}.bin').readAsBytesSync(),
            reason: 'dive ${blob.key}');
      }
    });
  });

  group('a compressed download', () {
    ReplayResult replay(List<String> blocks) =>
        replayTrace(_download(blocks), log: (_) {});

    void expectFailedAt(ReplayResult result, int block) {
      expect(result.diveBlobs, isEmpty);
      expect(result.failures, hasLength(1));
      expect(result.failures.single.address, _diveAddress);
      expect(result.failures.single.block, block);
    }

    test('that is clean yields the dive', () {
      final result = replay([
        _block(1, _lre(_firstHalf)),
        _block(2, _lre(_secondHalf, end: true)),
      ]);
      expect(result.failures, isEmpty);
      // Shorter than one XOR window, so the bytes come through unchanged.
      expect(result.diveBlobs.values.single, [..._firstHalf, ..._secondHalf]);
    });

    test('with a block that lost bytes yields no dive', () {
      final whole = _block(1, _lre(_firstHalf));
      final cut = whole.replaceFirst(RegExp(r' [0-9a-f]{2} c0$'), ' c0');
      expect(cut, isNot(whole));
      expectFailedAt(
          replay([cut, _block(2, _lre(_secondHalf, end: true))]), 1);
    });

    test('with a skipped block number yields no dive', () {
      expectFailedAt(
          replay([
            _block(1, _lre(_firstHalf)),
            _block(3, _lre(_secondHalf, end: true)),
          ]),
          2);
    });

    test('with a block the device refused yields no dive', () {
      expectFailedAt(
          replay([
            _block(1, _lre(_firstHalf)),
            _response([0x7F, 0x36, 0x31]),
          ]),
          2);
    });

    test('that never reaches the end marker yields no dive', () {
      expectFailedAt(replay([_block(1, _lre(_firstHalf))]), 1);
    });

    test('from a trace that stops mid-stream yields no dive', () {
      final trace = _download([_block(1, _lre(_firstHalf))]);
      final cut = trace.substring(0, trace.indexOf(_request([0x37])));
      expectFailedAt(replayTrace(cut, log: (_) {}), 1);
    });

    test('of the manifest that fails leaves no manifest', () {
      final trace = _download([_response([0x7F, 0x36, 0x31])]).replaceFirst(
          _request([
            0x35, 0x10, 0x34, 0x80, 0x00, 0x10, 0x00, 0xFF, 0xFF, 0xFF, //
          ]),
          _request([
            0x35, 0x00, 0x34, //
            (manifestAddr >> 24) & 0xFF, 0x00, 0x00, 0x00, 0x00, 0x06, 0x00,
          ]));
      final result = replayTrace(trace, log: (_) {});
      expect(result.failures.single.address, manifestAddr);
      expect(result.manifest, isNull);
    });
  });
}
