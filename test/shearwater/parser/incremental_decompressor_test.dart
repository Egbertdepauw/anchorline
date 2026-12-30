import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:ccrlogger/shearwater/ble/packet.dart';
import 'package:ccrlogger/shearwater/ble/slip_codec.dart';
import 'package:ccrlogger/shearwater/parser/byte_reader.dart';
import 'package:ccrlogger/shearwater/parser/decompressor.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:subsurface_core/shearwater/parser/constants.dart';

import '../../../tool/extract_fixtures.dart';

/// Block data sizes the recorded Petrel 3 uses: its init responses announce
/// 130-byte packets for the manifest and 146-byte ones for dives, less the
/// 2-byte block header. 252 is the most a 254-byte packet can carry.
const _protocolBlockSizes = [128, 144, 252];

/// The compressed downloads of the recorded trace, each as the blocks the
/// device sent. The last one is cut off: the capture stops in the middle.
List<List<Uint8List>> _recordedDownloads() {
  final entries = parseTrace(
      File('test/fixtures/raw/subsurface2.combined.txt').readAsStringSync());
  final downloads = <List<Uint8List>>[];
  var compressed = false;
  var i = 0;
  while (i < entries.length) {
    if (entries[i].direction != 'W') {
      i++;
      continue;
    }
    final request =
        BleSlipCodec.decode([entries[i++].bytes]).sublist(4); // past the header
    final frames = <Uint8List>[];
    while (i < entries.length && entries[i].direction == 'R') {
      frames.add(entries[i++].bytes);
    }
    if (request[0] == uploadInitRequest) {
      compressed = request[1] == 0x10 && uint32BE(request, 3) != manifestAddr;
      if (compressed) downloads.add([]);
    } else if (request[0] == uploadDataRequest && compressed) {
      final response = Packet.parseResponse(BleSlipCodec.decode(frames));
      if (response.isValid && response.payload[0] == uploadDataResponse) {
        downloads.last.add(response.payload.sublist(szBlockHeader));
      }
    }
  }
  return downloads;
}

Uint8List _join(List<Uint8List> blocks) {
  final all = BytesBuilder();
  blocks.forEach(all.add);
  return all.toBytes();
}

List<Uint8List> _split(Uint8List stream, int Function() nextSize) {
  final blocks = <Uint8List>[];
  for (var at = 0; at < stream.length;) {
    final end = min(at + nextSize(), stream.length);
    blocks.add(stream.sublist(at, end));
    at = end;
  }
  return blocks;
}

/// Packs 9-bit [values] into bytes, big-endian, zero-padded at the end.
Uint8List _pack(List<int> values) {
  final bits =
      values.map((v) => v.toRadixString(2).padLeft(lreValueBits, '0')).join();
  final padded = bits.padRight((bits.length + 7) ~/ 8 * 8, '0');
  return Uint8List.fromList([
    for (var i = 0; i < padded.length; i += 8)
      int.parse(padded.substring(i, i + 8), radix: 2),
  ]);
}

/// Feeds [blocks] and compares the end state with the one-shot decode.
/// With [everyPrefix], compares after each block too.
void _expectSame(List<Uint8List> blocks,
    {bool everyPrefix = false, String? reason}) {
  final decoder = IncrementalDecompressor();
  final fed = BytesBuilder();
  for (final block in blocks) {
    decoder.add(block);
    fed.add(block);
    if (everyPrefix) {
      final prefix = fed.toBytes();
      expect(decoder.isFinal, lreDecode(prefix).isFinal, reason: reason);
      expect(decoder.toBytes(), decompress(prefix), reason: reason);
    }
  }
  final whole = fed.toBytes();
  expect(decoder.isFinal, lreDecode(whole).isFinal, reason: reason);
  expect(decoder.toBytes(), decompress(whole), reason: reason);
}

void main() {
  group('on the recorded Petrel 3 downloads', () {
    late List<List<Uint8List>> downloads;

    setUpAll(() => downloads = _recordedDownloads());

    test('the blocks as sent give the checked-in dives', () {
      // Newest dive first; the ninth is the one the capture cuts off.
      expect(downloads, hasLength(9));
      for (var i = 0; i < 8; i++) {
        final number = 718 - i;
        final decoder = IncrementalDecompressor();
        for (final block in downloads[i]) {
          expect(decoder.isFinal, isFalse,
              reason: 'dive $number: only its last block holds the marker');
          decoder.add(block);
        }
        expect(decoder.isFinal, isTrue);
        expect(decoder.toBytes(),
            File('test/fixtures/dives/dive_$number.bin').readAsBytesSync(),
            reason: 'dive $number');
      }
    });

    test('a download that was cut off has no end marker', () {
      expect(downloads.last, isNotEmpty);
      expect(lreDecode(_join(downloads.last)).isFinal, isFalse);
      _expectSame(downloads.last, everyPrefix: true);
    });

    test('every block boundary matches the one-shot decode of the prefix', () {
      for (final blocks in downloads) {
        _expectSame(blocks, everyPrefix: true);
      }
    });

    test('other protocol block sizes match', () {
      for (final blocks in downloads) {
        final stream = _join(blocks);
        for (final size in _protocolBlockSizes) {
          _expectSame(_split(stream, () => size), reason: 'size $size');
        }
      }
    });

    test('byte by byte and seeded random splits match', () {
      for (final (i, blocks) in downloads.indexed) {
        final stream = _join(blocks);
        _expectSame(_split(stream, () => 1), reason: 'download $i, bytes');
        for (var seed = 0; seed < 20; seed++) {
          final random = Random(seed);
          _expectSame(_split(stream, () => 1 + random.nextInt(300)),
              reason: 'download $i, seed $seed');
        }
      }
    });
  });

  test('random streams match in random splits, empty blocks included', () {
    for (var seed = 0; seed < 200; seed++) {
      final random = Random(seed);
      final stream = _pack([
        for (var i = random.nextInt(200); i > 0; i--)
          1 + random.nextInt(lreValueMask),
        if (random.nextBool()) 0,
        // What follows an end marker must be ignored.
        for (var i = random.nextInt(20); i > 0; i--)
          random.nextInt(lreValueMask + 1),
      ]);
      _expectSame(
          [Uint8List(0), ..._split(stream, () => 1 + random.nextInt(12))],
          everyPrefix: true, reason: 'seed $seed');
    }
  });

  test('a split at every byte of a stream of runs matches', () {
    // More than two XOR blocks, so runs repeat bytes from the block before.
    final stream = _pack([
      for (var i = 0; i < xorBlockSize; i++) lreLiteralFlag | (i * 7 + 1),
      200, 0x1AA, 255, 3, 0x155, 0,
    ]);
    for (var at = 0; at <= stream.length; at++) {
      _expectSame([stream.sublist(0, at), stream.sublist(at)],
          everyPrefix: true, reason: 'split at $at');
    }
  });

  test('a run code split over two blocks counts once, when complete', () {
    // One literal (9 bits), then a run of 5: its code ends in the third byte.
    final stream = _pack([0x1AB, 5, 0]);
    final decoder = IncrementalDecompressor()..add(stream.sublist(0, 2));
    expect(decoder.toBytes(), [0xAB]);
    decoder.add(stream.sublist(2, 3));
    expect(decoder.toBytes(), [0xAB, 0, 0, 0, 0, 0]);
    expect(decoder.isFinal, isFalse);
    decoder.add(stream.sublist(3));
    expect(decoder.isFinal, isTrue);
  });

  test('nothing fed decodes to nothing', () {
    final decoder = IncrementalDecompressor();
    expect(decoder.isFinal, isFalse);
    expect(decoder.toBytes(), isEmpty);
  });

  test('blocks after the end marker are ignored', () {
    final decoder = IncrementalDecompressor()
      ..add(_pack([0x1AB, 0]))
      ..add(_pack([0x1CD, 0x1EF]));
    expect(decoder.isFinal, isTrue);
    expect(decoder.toBytes(), [0xAB]);
  });
}
