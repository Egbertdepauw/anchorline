// SPDX-License-Identifier: LGPL-2.1-or-later
//
// Copyright (C) 2013 Jef Driesen (libdivecomputer)
// Copyright (C) 2026 Egbert de Pauw
//
// Translated to Dart from libdivecomputer's src/shearwater_common.c (the LRE
// and XOR decompression) and changed for Anchorline in 2026. Like the
// original, this file is free software under the GNU Lesser General Public
// License, version 2.1 or (at your option) any later version. See
// LICENSES/LGPL-2.1.txt and NOTICE.md.

import 'dart:typed_data';

import 'package:subsurface_core/shearwater/parser/constants.dart';

/// Result of LRE decompression.
class LreResult {
  /// The decompressed bytes.
  final Uint8List data;

  /// Whether the end-of-stream marker (zero-length run) was encountered.
  final bool isFinal;

  LreResult(this.data, {required this.isFinal});
}

/// Decompress an LRE (Length-Run Encoding) compressed byte stream.
///
/// The algorithm interprets [compressed] as a stream of 9-bit values:
/// - Bit 8 set (0x100): literal byte (lower 8 bits appended to output)
/// - Bit 8 clear, value > 0: run of N zero bytes
/// - Bit 8 clear, value == 0: end of compressed stream
///
/// Decoding stops at the end marker; anything after it is ignored. Any
/// leftover bits at the end (fewer than 9) are ignored too; libdivecomputer
/// instead rejects a block whose length isn't a whole number of 9-bit
/// values (a multiple of 9 bytes). No real log needs that tolerance: in
/// the recorded Petrel 3 trace (`test/fixtures/raw/`) every
/// compressed block is 144 bytes (128 values), the last block of each
/// dive included, so the buffer the download path decodes after every
/// block is always 9-bit aligned, and each dive's end marker sits in its
/// last block.
///
/// Ported from `shearwater_common_decompress_lre` in libdivecomputer.
LreResult lreDecode(Uint8List compressed) {
  final nbits = compressed.length * 8;

  final buffer = BytesBuilder(copy: false);
  var isFinal = false;
  var offset = 0;

  while (offset + lreValueBits <= nbits) {
    // Extract 9-bit value big-endian from the bit stream.
    final byteIndex = offset ~/ 8;
    final bitIndex = offset % 8;
    final shift = 16 - (bitIndex + lreValueBits);
    final value = ((compressed[byteIndex] << 8 |
                (byteIndex + 1 < compressed.length
                    ? compressed[byteIndex + 1]
                    : 0)) >>
            shift) &
        lreValueMask;

    if (value & lreLiteralFlag != 0) {
      // Literal byte.
      buffer.addByte(value & 0xFF);
    } else if (value == 0) {
      // End of compressed stream.
      isFinal = true;
      break;
    } else {
      // Run of N zero bytes.
      buffer.add(Uint8List(value));
    }

    offset += lreValueBits;
  }

  return LreResult(buffer.toBytes(), isFinal: isFinal);
}

/// XOR-decode data in place.
///
/// Each byte at index >= 32 is XOR'd with the byte 32 positions before it.
/// The first 32 bytes pass through unchanged. This is cumulative: block N
/// depends on the already-decoded block N-1.
///
/// Ported from `shearwater_common_decompress_xor` in libdivecomputer.
void xorDecode(Uint8List data) {
  for (var i = xorBlockSize; i < data.length; i++) {
    data[i] ^= data[i - xorBlockSize];
  }
}

/// Full Shearwater decompression: LRE decode then XOR decode.
///
/// Returns the decompressed dive data.
Uint8List decompress(Uint8List compressed) {
  final lreResult = lreDecode(compressed);
  final data = lreResult.data;
  xorDecode(data);
  return data;
}
