import 'dart:io';

import 'package:ccrlogger/analysis/deco/vpmb.dart';
import 'package:ccrlogger/analysis/deco/zhl16c.dart';
import 'package:ccrlogger/shearwater/parser/dive_parser.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:subsurface_core/shearwater/parser/dive_converter.dart';
import 'package:subsurface_core/shearwater/parser/hardware.dart';

ConvertedDive _fixture(int n) {
  final raw = File('test/fixtures/dives/dive_$n.bin').readAsBytesSync();
  final parsed = ShearwaterDiveParser(model: ShearwaterModel.petrel3).parse(raw);
  return DiveConverter.convert(
    parsed: parsed,
    dcSerial: 0xB89641E4,
    dcDiveNumber: n,
    dcModel: ShearwaterModel.petrel3,
  );
}

SampleStub _stream(ConvertedDive c) => SampleStub(
      depthMeters: c.samples.depthMeters,
      gasMixIndex: c.samples.gasMixIndex,
      setpointBar: c.samples.setpointBar,
      sampleIntervalMs: c.samples.sampleIntervalMs,
    );

// #371: on a deco dive run to plan, the gradient against the M-value at
// the current depth (GF99) stays below 100 %, while the gradient against
// the surface M-value (SurfGF) is far above 100 % at the bottom. The app
// used to show the second as GF99.
void main() {
  for (final n in [712, 713]) {
    test('dive_$n (deco): ZHL-16C peak GF99 < 100 %, peak SurfGF > 100 %', () {
      final c = _fixture(n);
      final result = Zhl16cReplay().run(
        samples: _stream(c),
        gasMixes: c.dive.gasMixes,
        gfLow: c.dive.gfLow,
        gfHigh: c.dive.gfHigh,
        surfacePressureBar: c.dive.atmosphericPressureMbar / 1000.0,
      );
      expect(result.maxSurfGf, greaterThan(100.0));
      expect(result.maxGf99, greaterThan(0.0));
      expect(result.maxGf99, lessThan(100.0));
      final seriesPeak =
          result.gf99Series.reduce((x, y) => x > y ? x : y).toDouble();
      expect(seriesPeak, closeTo(result.maxGf99, 1e-3));
    });

    test('dive_$n (deco): VPM-B peak GF99 < 100 %, peak SurfGF > 100 %', () {
      final c = _fixture(n);
      final result = VpmbReplay().run(
        samples: _stream(c),
        gasMixes: c.dive.gasMixes,
        conservatism: 2,
        surfacePressureBar: c.dive.atmosphericPressureMbar / 1000.0,
      );
      expect(result.maxSurfGf, greaterThan(100.0));
      expect(result.maxGf99, lessThan(100.0));
    });
  }
}
