import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ccrlogger/shearwater/parser/dive_parser.dart';
import 'package:ccrlogger/shearwater/parser/manifest_parser.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:subsurface_core/shearwater/parser/constants.dart';
import 'package:subsurface_core/shearwater/parser/hardware.dart';

import '../../_helpers/patched_dive_718.dart';

/// Pins the parser's raw output, field for field, before any conversion.
/// `reader_output_guard_test.dart` pins what the converter makes of it, which
/// leaves out what the converter ignores (final record, sensor mask, remaining
/// bottom time, battery levels, AI mode, units).
///
/// The fixtures are all Petrel 3 PNF dives with a recent log version, so they
/// never reach the legacy layout or the older-log-version branches. The
/// generated blobs do: they hold every record type with arbitrary contents.
/// They say nothing about what a real computer sends, only that a refactor
/// reads the same bytes as before.
const Map<int, String> _fixtureDigests = {
  711: '5d32a9f97edfbb5e9046ba35a814beaa20b4cebf53bf5f914fcf1329c77f0f0b',
  712: '831e81da4cc70cfe8d4d433d11a30ec147820bb6a06b9e048ae5fc64b7b0d771',
  713: 'ed06959eb3ed79c34a8b22366d37e70e4b771150ffdc56238e011d3e945526d3',
  714: 'd04e995df2c760178497c3a16ed7c695fbe5a097b291bfd1d88549c62308e106',
  715: '18b94aecc2ebeb64a558010ee8cb203823d63ecd080a8fe03624269f7ac9b240',
  716: '9289bf82fa3c7e407090439c418460d4e36f7afe1518a61cfc88246e9ac460b8',
  717: 'a7013c80141e71c7d08de3ccd4dc6b364a090e8ee92bf1d351b602f697577edc',
  718: '7a193bff8b723392450f9ce1f636974d61946f710332625180bebdb69803385f',
};
const _patchedDigest = '1ad986123def8ab70df090afeaa5e782221a6b74178f82a8d5ab526751e89aae';
const _manifestDigest = '486e17de82424927067a83594f628175a95079e1993f2c6800fef61f3ebff297';
const Map<String, String> _generatedDigests = {
  'pnf petrel3': 'a317e0b35f9bd42cbcbccc38c0ff5d693946a8e4f3c2181c57d79b1c546cb05f',
  'pnf teric': '51e85e1ae02f52d876fd40fa466145e1ed9115225cab7befd286b3c00df0f777',
  'legacy predator': 'cb26986c06e6482d641ca0d1de9147c0535272900e5f45c5d2bd85b89b714772',
};

const _blobsPerKind = 400;

String _describe(ParsedDive d) {
  final h = d.header;
  final f = d.finalRecord;
  return jsonEncode({
    'header': [
      h.startTimestamp, h.diveNumber, h.diveMode.name, h.decoModel.name, //
      h.gfLow, h.gfHigh, h.vpmbConservatism, h.sampleIntervalMs,
      h.logVersion, h.units, h.sensorCalibration, h.calibratedSensorMask,
      h.aiMode, h.atmosphericPressureMbar, h.waterDensity, h.isPnf,
      h.configuredStackSeconds, h.stackRemainingAtStartSeconds,
      h.stackRemainingAtEndSeconds,
    ],
    'footer': [d.footer.maxDepthRaw, d.footer.diveTimeSeconds],
    'gases': [
      for (final g in d.gasMixes)
        [g.oxygenPercent, g.heliumPercent, g.isDiluent],
    ],
    'tanks': [
      for (final t in d.tanks)
        [
          t.beginPressureRaw, t.endPressureRaw, t.serial, t.pressureMax, //
          t.pressureReserve, t.name.codeUnits, t.usage.name,
        ],
    ],
    'samples': [
      for (final s in d.samples)
        [
          s.timeMs, s.depthRaw, s.temperatureRaw, s.statusFlags, s.ppo2Raw, //
          s.cellMv0, s.cellMv1, s.cellMv2, s.setpointRaw, s.cnsRaw,
          s.o2Percent, s.hePercent, s.decoStopDepthRaw,
          s.ndlOrDecoTimeMinutes, s.ttsMinutes, s.rbt,
          for (final p in s.tankPressures)
            [p.tankIndex, p.pressureRaw, p.batteryLevel],
        ],
    ],
    'events': [
      for (final e in d.events)
        [e.timeMs, e.type.wire, e.rawType, e.value, e.bearing],
    ],
    'final': f == null ? null : [f.model, f.serial, f.firmware, f.raw],
  });
}

String _sha(String s) => sha256.convert(utf8.encode(s)).toString();

/// `dart:math`'s Random doesn't promise the same sequence in every SDK.
class _Lcg {
  int _state;
  _Lcg(this._state);
  int next(int max) {
    _state = (_state * 1103515245 + 12345) & 0x7FFFFFFF;
    return (_state >> 8) % max;
  }

  T pick<T>(List<T> from) => from[next(from.length)];
}

void _fill(Uint8List d, int start, int end, _Lcg r) {
  for (var i = start; i < end; i++) {
    d[i] = r.next(256);
  }
}

/// Few different gases, so a blob stays under the parser's limit of 20, and
/// special pressure codes often enough to matter. [at] is where the sample's
/// own bytes start, after the PNF record type.
void _shapeSample(Uint8List d, int at, int size, _Lcg r) {
  final (o2, he) = r.pick(const [(21, 0), (18, 45), (50, 0), (0, 0)]);
  d[at + 7] = o2;
  d[at + 8] = he;
  if (size == 32) {
    if (r.next(4) == 0) d.setAll(at + 27, [0xFF, 0xF0 + r.next(16)]);
    if (r.next(4) == 0) d.setAll(at + 19, [0xFF, 0xF0 + r.next(16)]);
  }
}

/// Every sensor bit combination, and often enough all factory defaults.
void _shapeCalibration(Uint8List d, int at, _Lcg r) {
  d[at] = r.next(8);
  if (r.next(2) == 0) {
    for (var i = 0; i < 3; i++) {
      d.setAll(at + 1 + i * 2, [2100 >> 8, 2100 & 0xFF]);
    }
  }
}

Uint8List _pnfBlob(_Lcg r) {
  final types = <int>[
    for (var i = 0; i < 10; i++)
      if (i < 5 || r.next(4) != 0) logRecordOpening0 + i,
    for (var i = 0; i < 24; i++)
      r.pick(const [
        logRecordDiveSample, logRecordDiveSample, logRecordDiveSampleExt, //
        logRecordAveloSample, logRecordInfoEvent, 0,
      ]),
    if (r.next(4) == 0) logRecordFreediveSample,
    for (var i = 0; i < 10; i++)
      if (i < 5 || r.next(4) != 0) logRecordClosing0 + i,
    if (r.next(4) != 0) logRecordFinal,
  ];
  final d = Uint8List(types.length * 32);
  for (var i = 0; i < types.length; i++) {
    final o = i * 32;
    if (types[i] == 0) continue; // an empty record
    _fill(d, o, o + 32, r);
    d[o] = types[i];
    switch (types[i]) {
      case logRecordDiveSample || logRecordAveloSample:
        _shapeSample(d, o + 1, 32, r);
      case logRecordDiveSampleExt:
        if (r.next(3) == 0) d.setAll(o + 1, [0xFF, 0xF0 + r.next(16)]);
        if (r.next(3) == 0) d.setAll(o + 5, [0, 0]);
      case logRecordInfoEvent:
        if (r.next(3) != 0) d[o + 1] = infoEventTagLog;
        if (r.next(2) == 0) d[o + 8] = 0;
        if (r.next(2) == 0) d[o + 12] = 0;
      case logRecordFreediveSample:
        if (r.next(2) == 0) d.fillRange(o + 16, o + 24, 0);
      case logRecordOpening2:
        d[o + 18] = r.next(5);
      case logRecordOpening3:
        _shapeCalibration(d, o + 6, r);
      case logRecordOpening4:
        d[o + 1] = r.next(13);
        d[o + 16] = 5 + r.next(13);
        d[o + 28] = r.next(7);
      case logRecordOpening6:
        if (r.next(3) == 0) d.setAll(o + 1, [0, 0]);
    }
  }
  return d;
}

/// Predator only. A Petrel's legacy blob can't be pinned: it starts with 0xFF,
/// which the end-of-dive scan takes for a final record, so the parser rejects
/// it as too short.
Uint8List _legacyBlob(_Lcg r) {
  const size = 16;
  final hasFinal = r.next(2) == 0;
  const samples = 24;
  final d = Uint8List(128 + samples * size + (hasFinal ? 256 : 128));
  _fill(d, 0, d.length, r);
  d.setAll(0, [0xFF, 0xFF]);
  d[67] = r.next(5);
  _shapeCalibration(d, 86, r);
  d[112] = r.next(13);
  // The 16-byte Predator sample has no tank bytes: with a version from 7 up
  // the reader would look for them in the next sample.
  d[127] = 5 + r.next(2);
  for (var i = 0; i < samples; i++) {
    final o = 128 + i * size;
    _shapeSample(d, o, size, r);
    if (r.next(6) == 0) d.fillRange(o, o + size, 0);
  }
  d.setAll(d.length - 128, hasFinal ? [0xFF, 0xFD] : [0xFF, 0xFE]);
  return d;
}

String _generatedDigest(ShearwaterModel model, Uint8List Function(_Lcg) blob) {
  final r = _Lcg(509);
  final parser = ShearwaterDiveParser(model: model);
  final out = StringBuffer();
  var failures = 0;
  for (var i = 0; i < _blobsPerKind; i++) {
    try {
      out.writeln(_describe(parser.parse(blob(r))));
    } on FormatException catch (e) {
      failures++;
      out.writeln('FormatException: ${e.message}');
    }
  }
  // Blobs that fail to parse pin next to nothing.
  expect(failures, lessThan(_blobsPerKind ~/ 10));
  return _sha(out.toString());
}

void main() {
  final parser = ShearwaterDiveParser(model: ShearwaterModel.petrel3);

  test('covers every dive fixture', () {
    final onDisk = Directory('test/fixtures/dives')
        .listSync()
        .map((f) => f.uri.pathSegments.last)
        .where((n) => n.endsWith('.bin'))
        .toSet();
    expect(onDisk, {for (final n in _fixtureDigests.keys) 'dive_$n.bin'});
  });

  for (final MapEntry(key: number, value: digest) in _fixtureDigests.entries) {
    test('dive_$number parses to the pinned output', () {
      final data =
          File('test/fixtures/dives/dive_$number.bin').readAsBytesSync();
      expect(_sha(_describe(parser.parse(data))), digest);
    });
  }

  test('dive_718 with bookmarks parses to the pinned output', () {
    expect(_sha(_describe(parser.parse(patchedDive718()))), _patchedDigest);
  });

  test('manifest.bin parses to the pinned output', () {
    final entries = ManifestParser.parse(
        File('test/fixtures/manifest.bin').readAsBytesSync());
    expect(
        _sha(jsonEncode([
          for (final e in entries)
            [
              e.header, e.diveNumber, e.fingerprint, e.startTimestamp, //
              e.endTimestamp, e.address, e.endAddress,
            ],
        ])),
        _manifestDigest);
  });

  group('generated blobs parse to the pinned output:', () {
    test('pnf petrel3', () {
      expect(_generatedDigest(ShearwaterModel.petrel3, _pnfBlob),
          _generatedDigests['pnf petrel3']);
    });
    test('pnf teric', () {
      expect(_generatedDigest(ShearwaterModel.teric, _pnfBlob),
          _generatedDigests['pnf teric']);
    });
    test('legacy predator', () {
      expect(_generatedDigest(ShearwaterModel.predator, _legacyBlob),
          _generatedDigests['legacy predator']);
    });
  });
}
