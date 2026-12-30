/// CLI tool to extract test fixtures from a Shearwater protocol trace.
///
/// Parses a combined.txt transcript (produced by extract_libdc_log.py),
/// replays the Shearwater protocol, and extracts:
///   - Device info (serial, firmware, hardware, base address)
///   - Raw manifest data
///   - Individual decompressed dive blobs
///
/// Usage:
///   dart run tool/extract_fixtures.dart [path/to/combined.txt]
///
/// Default input: ../subsurface2.combined.txt (relative to project root)
/// Output goes to test/fixtures/
///
/// Exits non-zero when a download in the trace could not be replayed
/// completely; that download gets no fixture.
library;

import 'dart:io';
import 'dart:typed_data';

// The app's own codecs, so fixtures are decoded the way the app decodes a
// download. None of these may import Flutter: this runs under `dart run`,
// which is also why ShearwaterProtocol (ble/protocol.dart) isn't used.
import 'package:ccrlogger/shearwater/ble/packet.dart';
import 'package:ccrlogger/shearwater/ble/slip_codec.dart';
import 'package:ccrlogger/shearwater/parser/byte_reader.dart';
import 'package:ccrlogger/shearwater/parser/decompressor.dart';
import 'package:ccrlogger/shearwater/parser/manifest_parser.dart';
import 'package:subsurface_core/shearwater/parser/constants.dart';

// ── Trace parsing ──────────────────────────────────────────────

class TraceEntry {
  final String direction; // 'W' or 'R'
  final Uint8List bytes;

  TraceEntry(this.direction, this.bytes);
}

List<TraceEntry> parseTrace(String text) {
  final entries = <TraceEntry>[];
  for (final line in text.split('\n')) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) continue;

    final match = RegExp(r'^([WR]) \(\d+ bytes\): (.+)$').firstMatch(trimmed);
    if (match == null) {
      stderr.writeln('Warning: skipping unparseable line: $trimmed');
      continue;
    }

    final direction = match.group(1)!;
    final hexStr = match.group(2)!;
    final bytes = Uint8List.fromList(
      hexStr.split(' ').map((h) => int.parse(h, radix: 16)).toList(),
    );
    entries.add(TraceEntry(direction, bytes));
  }
  return entries;
}

// ── Protocol replay ────────────────────────────────────────────

/// Bytes of the transfer envelope in front of every payload.
const _transferHeaderSize = 4;

/// The payload of a recorded request, empty when the write is too short.
/// Responses go through [Packet.parseResponse], which only reads responses.
Uint8List _requestPayload(Uint8List frame) {
  final packet = BleSlipCodec.decode([frame]);
  if (packet.length < _transferHeaderSize) return Uint8List(0);
  return packet.sublist(_transferHeaderSize);
}

class DeviceInfo {
  String serial = '';
  String firmware = '';
  int hardware = 0;
  int baseAddress = 0;
}

/// A download the trace does not hold completely and correctly.
class DownloadFailure {
  /// Flash address the download was requested from.
  final int address;

  /// Number of the block at fault; 0 when the init itself failed.
  final int block;
  final String reason;

  DownloadFailure(this.address, this.block, this.reason);

  @override
  String toString() =>
      'download at 0x${_hex32(address)} failed at block $block: $reason';
}

/// Everything a trace holds.
class ReplayResult {
  final DeviceInfo deviceInfo;

  /// The manifest pages joined, or null when one of them failed: a manifest
  /// with a page missing would pass for a shorter logbook.
  final Uint8List? manifest;

  /// The records of [manifest], deleted ones included.
  final List<ManifestEntry> entries;

  /// Complete dive blobs by address relative to the base address, which is
  /// how the manifest refers to them.
  final Map<int, Uint8List> diveBlobs;

  final List<DownloadFailure> failures;

  ReplayResult({
    required this.deviceInfo,
    required this.manifest,
    required this.entries,
    required this.diveBlobs,
    required this.failures,
  });
}

/// The download currently being replayed.
class _Download {
  final int address;
  final bool compressed;
  final data = BytesBuilder(copy: false);
  int blocks = 0;
  bool endMarkerSeen = false;
  bool quit = false;
  DownloadFailure? failure;

  _Download(this.address, {required this.compressed});

  /// Records the first thing that went wrong; later ones follow from it.
  void fail(int block, String reason) =>
      failure ??= DownloadFailure(address, block, reason);

  void addBlock(ResponsePacket response) {
    // Blocks requested past the end of a dive carry nothing of it.
    if (failure != null || endMarkerSeen) return;
    final expected = blocks + 1;
    final payload = response.payload;
    if (!response.isValid) {
      fail(expected, 'missing or damaged response');
    } else if (response.isNak) {
      fail(expected,
          'device answered NAK 0x${response.nakErrorCode.toRadixString(16)}');
    } else if (payload.length < 2 || payload[0] != 0x76) {
      fail(expected, 'not a block response');
    } else if (payload[1] != (expected & 0xFF)) {
      fail(expected, 'got block number ${payload[1]}');
    } else {
      blocks = expected;
      data.add(payload.sublist(2));
      // The whole stream is decoded again, as ShearwaterProtocol does,
      // because the LRE values don't have to end on a block boundary.
      if (compressed) endMarkerSeen = lreDecode(data.toBytes()).isFinal;
    }
  }

  /// The downloaded bytes, or null (with [failure] set) when incomplete.
  Uint8List? finish() {
    // A compressed stream says itself where it ends. An uncompressed one
    // only has the Quit to show that it wasn't cut off.
    if (compressed && !endMarkerSeen) {
      fail(blocks, 'stream has no end marker');
    } else if (!compressed && !quit) {
      fail(blocks, 'no Quit after the last block');
    }
    if (failure != null) return null;
    if (!compressed) return data.toBytes();
    final decoded = lreDecode(data.toBytes()).data;
    xorDecode(decoded);
    return decoded;
  }
}

/// Replays the protocol exchange recorded in [trace]. Does no file I/O.
ReplayResult replayTrace(String trace, {void Function(String)? log}) {
  final emit = log ?? stdout.writeln;
  final entries = parseTrace(trace);
  emit('Found ${entries.length} trace entries');

  final deviceInfo = DeviceInfo();
  final manifestData = BytesBuilder(copy: false);
  var manifestFailed = false;
  final diveBlobs = <int, Uint8List>{};
  final failures = <DownloadFailure>[];
  _Download? download;

  void endDownload() {
    final current = download;
    if (current == null) return;
    download = null;

    final data = current.finish();
    final isManifest = current.address == manifestAddr;
    if (data == null) {
      failures.add(current.failure!);
      if (isManifest) manifestFailed = true;
    } else if (isManifest) {
      manifestData.add(data);
      emit('  Manifest page: ${data.length} bytes');
    } else {
      final relativeAddress = current.address - deviceInfo.baseAddress;
      diveBlobs[relativeAddress] = data;
      emit('  Dive blob at offset 0x${relativeAddress.toRadixString(16)}: '
          '${data.length} bytes');
    }
  }

  // ── Walk through entries, pair W/R transactions ──
  var i = 0;
  while (i < entries.length) {
    if (entries[i].direction != 'W') {
      i++; // Stray R without a preceding W.
      continue;
    }

    final request = _requestPayload(entries[i].bytes);
    i++;
    final responseFrames = <Uint8List>[];
    while (i < entries.length && entries[i].direction == 'R') {
      responseFrames.add(entries[i].bytes);
      i++;
    }
    if (request.isEmpty) continue;

    // A missing response stays an invalid packet, so it fails its download.
    final response =
        Packet.parseResponse(BleSlipCodec.decode(responseFrames));
    final payload = response.payload;
    final cmd = request[0];
    final rspCmd = response.command;

    // ── RDBI response ──
    if (cmd == 0x22 && rspCmd == 0x62 && payload.length >= 3) {
      final id = uint16BE(request, 1);
      final data = payload.sublist(3);

      switch (id) {
        case idSerial:
          deviceInfo.serial = String.fromCharCodes(data);
          emit('  Serial: ${deviceInfo.serial}');
        case idFirmware:
          deviceInfo.firmware = String.fromCharCodes(data);
          emit('  Firmware: ${deviceInfo.firmware}');
        case idHardware:
          if (data.length >= 2) {
            deviceInfo.hardware = uint16BE(data, 0);
            emit('  Hardware: 0x${deviceInfo.hardware.toRadixString(16).toUpperCase().padLeft(4, '0')}');
          }
        case idLogUpload:
          if (data.length >= 5) {
            deviceInfo.baseAddress = uint32BE(data, 1);
            emit('  Base address: 0x${_hex32(deviceInfo.baseAddress).toUpperCase()}');
          }
      }
    }

    // ── Download init (0x35) ──
    else if (cmd == 0x35 && request.length >= 7) {
      endDownload();
      final current = _Download(uint32BE(request, 3),
          compressed: request[1] == 0x10);
      download = current;
      if (rspCmd != 0x75) current.fail(0, 'init was not accepted');
      emit('  Download init: 0x${_hex32(current.address).toUpperCase()} '
          '(${current.compressed ? 'compressed' : 'uncompressed'})');
    }

    // ── Download block (0x36) ──
    else if (cmd == 0x36) {
      download?.addBlock(response);
    }

    // ── Download quit (0x37) ──
    else if (cmd == 0x37 && rspCmd == 0x77) {
      download?.quit = true;
      endDownload();
    }

    // ── WDBI (0x2E) — shutdown etc, ignore ──
  }
  endDownload();

  final manifest = manifestFailed ? null : manifestData.toBytes();
  return ReplayResult(
    deviceInfo: deviceInfo,
    manifest: manifest,
    entries: manifest == null ? const [] : ManifestParser.parse(manifest),
    diveBlobs: diveBlobs,
    failures: failures,
  );
}

String _hex32(int value) => value.toRadixString(16).padLeft(8, '0');

void main(List<String> args) {
  final projectDir = Directory.current.path;
  final defaultTrace = '$projectDir/../subsurface2.combined.txt';
  final tracePath = args.isNotEmpty ? args[0] : defaultTrace;

  final traceFile = File(tracePath);
  if (!traceFile.existsSync()) {
    stderr.writeln('Error: trace file not found: $tracePath');
    exit(1);
  }

  stdout.writeln('Parsing trace: $tracePath');
  final result = replayTrace(traceFile.readAsStringSync());
  final deviceInfo = result.deviceInfo;
  final manifest = result.manifest;
  final diveBlobs = result.diveBlobs;

  stdout.writeln('\nManifest: ${manifest?.length ?? 0} bytes');
  final validRecords = result.entries.where((r) => r.isValid).toList();
  final deletedRecords = result.entries.where((r) => r.isDeleted).toList();
  stdout.writeln(
      'Manifest records: ${validRecords.length} valid, ${deletedRecords.length} deleted');

  // Build address → dive number lookup from manifest
  final addressToDiveNumber = <int, int>{};
  for (final r in validRecords) {
    addressToDiveNumber[r.address] = r.diveNumber;
  }

  for (final r in validRecords) {
    final ts = DateTime.fromMillisecondsSinceEpoch(r.startTimestamp * 1000,
        isUtc: true);
    final hasDive = diveBlobs.containsKey(r.address);
    stdout.writeln(
        '  Dive #${r.diveNumber}: $ts addr=0x${_hex32(r.address)} ${hasDive ? '✓' : '✗'}');
  }

  // ── Save fixtures ──
  final fixtureDir = '$projectDir/test/fixtures';

  // Save device info
  final infoFile = File('$fixtureDir/device_info.txt');
  infoFile.writeAsStringSync(
    'serial=${deviceInfo.serial}\n'
    'firmware=${deviceInfo.firmware}\n'
    'hardware=0x${deviceInfo.hardware.toRadixString(16).padLeft(4, '0')}\n'
    'base_address=0x${_hex32(deviceInfo.baseAddress)}\n',
  );
  stdout.writeln('\nSaved: ${infoFile.path}');

  // Save raw manifest
  if (manifest != null) {
    final manifestFile = File('$fixtureDir/manifest.bin');
    manifestFile.writeAsBytesSync(manifest);
    stdout.writeln('Saved: ${manifestFile.path} (${manifest.length} bytes)');
  }

  // Save individual dive blobs, named by dive number
  var savedCount = 0;
  for (final entry in diveBlobs.entries) {
    final diveNumber = addressToDiveNumber[entry.key];
    final name = diveNumber != null ? 'dive_$diveNumber' : 'dive_addr_${entry.key.toRadixString(16)}';
    final diveFile = File('$fixtureDir/dives/$name.bin');
    diveFile.writeAsBytesSync(entry.value);
    stdout.writeln(
        'Saved: ${diveFile.path} (${entry.value.length} bytes)');
    savedCount++;
  }

  stdout.writeln(
      '\nDone: $savedCount dive fixtures extracted from ${validRecords.length} manifest entries.');

  if (result.failures.isNotEmpty) {
    for (final failure in result.failures) {
      stderr.writeln('Error: $failure');
    }
    exitCode = 1;
  }
}
