// Subsurface Divecomputer files written from a Petrel through libdivecomputer
// often carry no `dc_supplied_ppo2=`, only the cells as sparse `sensorN=`
// lines. The imported ppo2Bar must then be the voted cell ppO2, as
// Subsurface computes it, so the deco replay does not fall back to a 0.7
// setpoint the diver flew far above.
import 'dart:io';

import 'package:subsurface_core/shearwater/parser/constants.dart';
import 'package:subsurface_core/sync/subsurface_git/format/subsurface_format.dart';
import 'package:subsurface_core/sync/subsurface_git/format/subsurface_parser.dart';
import 'package:subsurface_core/sync/subsurface_git/subsurface_to_ccrlog_mapper.dart';
import 'package:test/test.dart';

const _header = '''
model "Shearwater Petrel 3"
deviceid 18545bf0
diveid f397335d
dctype CCR
numberofoxygensensors 3
surfacepressure 1.004bar
salinity 1020g/l
keyvalue "Serial" "b89641e4"
keyvalue "Sensor 1 calibration [bar / V]" "21.00"
keyvalue "Sensor 2 calibration [bar / V]" "21.00"
keyvalue "Sensor 3 calibration [bar / V]" "21.00"
''';

// Setpoint 0.7 the whole dive, the loop flown by hand at about 1.5 on the
// 6 m stop. Sensor values are written only when they change.
const _samples = '''
  0:00 0.0m po2=0.7bar sensor1=1.1bar sensor2=1.1bar sensor3=1.1bar
  0:10 1.0m
 70:00 6.0m sensor1=0.693bar sensor2=0.714bar sensor3=0.714bar
 70:10 6.8m sensor1=1.51bar
 70:20 6.0m sensor2=1.49bar sensor3=1.5bar
 70:30 6.0m sensor2=1.53bar
 70:40 6.0m sensor1=0.9bar
''';

List<SsLine> _dcLines(String text) =>
    parseSubsurfaceFile(text, kind: SubsurfaceFileKind.divecomputer).lines;

List<SsLine> _diveLines() {
  final dir = Directory(
      'test/fixtures/subsurface/dives/2025/05/04-Sun-09=48=36');
  final f = dir.listSync().firstWhere(
      (e) => e.path.split(Platform.pathSeparator).last.startsWith('Dive-'));
  return parseSubsurfaceFile(File(f.path).readAsStringSync(),
          kind: SubsurfaceFileKind.dive)
      .lines;
}

List<double> _ppo2(String dcText) => [
      for (final v in _map(dcText).converted.samples.ppo2Bar) v.toDouble()
    ];

ImportedSubsurfaceDive _map(String dcText) {
  return SubsurfaceToCcrlogMapper().mapDive(
    diveLines: _diveLines(),
    divecomputerLines: _dcLines(dcText),
    siteLines: null,
    startTime: DateTime.utc(2025, 5, 4, 9, 48, 36),
    subsurfaceDiveNumber: 656,
  )!;
}

void main() {
  test('without dc_supplied_ppo2 the cells are voted as Subsurface does', () {
    final p = _ppo2(_header + _samples);
    // 1.1 bar at the surface is capped at the 1004 mbar ambient.
    expect(p[0], closeTo(1.004, 1e-6));
    // Carried forward from the line before.
    expect(p[1], closeTo(1.1, 1e-6));
    // 693 714 714 → 2121 ~/ 3.
    expect(p[2], closeTo(0.707, 1e-6));
    // 1510 714 714: 1510 is voted out against 714 → 714.
    expect(p[3], closeTo(0.714, 1e-6));
    // 1510 1490 1500 → 1500.
    expect(p[4], closeTo(1.5, 1e-6));
    // 1510 1530 1500 → 4540 ~/ 3 = 1513.
    expect(p[5], closeTo(1.513, 1e-6));
    // 900 1530 1500: 900 voted out → 3030 ~/ 2.
    expect(p[6], closeTo(1.515, 1e-6));
  });

  test('dc_supplied_ppo2 stays preferred over the cells', () {
    final text = _header +
        _samples.replaceFirst(
            '70:20 6.0m', '70:20 6.0m dc_supplied_ppo2=1.45bar');
    final p = _ppo2(text);
    expect(p[4], closeTo(1.45, 1e-6));
    expect(p[6], closeTo(1.45, 1e-6));
    // Before the DC's first value there is no measurement.
    expect(p[3], 0);
  });

  test('an OC dive keeps no measured ppO2, as Subsurface ignores its cells',
      () {
    final p = _ppo2(
        _header.replaceFirst('dctype CCR', 'dctype OC') + _samples);
    expect(p, everyElement(0));
  });

  test('without numberofoxygensensors the count is inferred from the cells',
      () {
    // Subsurface's fixup_no_o2sensors() finds 3 cells, so the result is
    // the same as with the header.
    expect(
      _ppo2(_header.replaceFirst('numberofoxygensensors 3\n', '') + _samples),
      _ppo2(_header + _samples),
    );
    expect(
      _ppo2(_header.replaceFirst('numberofoxygensensors 3', 'numberofoxygensensors 0') +
          _samples),
      _ppo2(_header + _samples),
    );
  });

  test('dctype PSCR, as Subsurface writes it, is semi-closed and voted', () {
    // Subsurface's divemode_text is {"OC", "CCR", "PSCR", "Freedive"}
    // (core/dive.cpp:42); it votes PSCR cells when it has any
    // (core/po2.cpp:11-14).
    final text = _header.replaceFirst('dctype CCR', 'dctype PSCR') + _samples;
    expect(_map(text).converted.dive.diveMode, DiveMode.sc);
    expect(_ppo2(text), _ppo2(_header + _samples));
  });

  test('an OC dive without the header still gets no measured ppO2', () {
    final p = _ppo2(_header
            .replaceFirst('dctype CCR', 'dctype OC')
            .replaceFirst('numberofoxygensensors 3\n', '') +
        _samples);
    expect(p, everyElement(0));
  });
}
