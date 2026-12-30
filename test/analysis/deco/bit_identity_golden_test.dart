import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ccrlogger/analysis/bailout/ascent_simulator.dart'
    show AscentStop;
import 'package:ccrlogger/analysis/bailout/bailout_result.dart';
import 'package:ccrlogger/analysis/bailout/tank_recommender.dart'
    show kAl40, kAl80;
import 'package:ccrlogger/analysis/deco/deco_planner.dart' show ceilingMeters;
import 'package:ccrlogger/analysis/deco/replay_result.dart';
import 'package:ccrlogger/analysis/deco/vpmb.dart';
import 'package:ccrlogger/analysis/deco/zhl16c.dart';
import 'package:ccrlogger/analysis/planner/plan_result.dart';
import 'package:ccrlogger/analysis/planner/plan_runner.dart';
import 'package:ccrlogger/analysis/planner/plan_simulator.dart';
import 'package:ccrlogger/data/models/dive_plan.dart';
import 'package:ccrlogger/shearwater/parser/dive_parser.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;
import 'package:subsurface_core/shearwater/parser/dive_converter.dart';
import 'package:subsurface_core/shearwater/parser/hardware.dart';

// Pins the deco maths to the last bit, so a refactor can prove it changed
// no result (#478). The values are the app's own output, not a reference
// from another planner; the tolerance-based tests judge correctness.
//
// After an intended change of the maths, rewrite the files with
//   UPDATE_DECO_GOLDENS=1 flutter test <this file>
// and explain the difference in the PR.

const _goldenDir = 'test/analysis/deco/goldens';
final _update = Platform.environment['UPDATE_DECO_GOLDENS'] == '1';

String _hash(TypedData data) =>
    sha256.convert(Uint8List.sublistView(data)).toString();

/// Hash of the platform's exp() and pow() over the range the deco code uses.
/// Dart takes both from the system's maths library, which may round the last
/// bit differently on another OS or CPU; the goldens hold only where this
/// matches the machine that wrote them.
String _mathLibraryHash() => _hash(Float64List.fromList([
      for (var i = 0; i < 20000; i++) math.exp(-i / 4000.0),
      for (var i = 1; i < 5000; i++) math.pow(i / 1500.0, 0.83).toDouble(),
    ]));
const _goldenMathLibraryHash =
    '4207505b576aaf9bd518d4efa56f4bceca42c3a7453943e84ba0f82b7fb24990';

/// Compares [lines] with the golden file [name].
void _expectGolden(String name, List<String> lines) {
  final file = File('$_goldenDir/$name.txt');
  if (_update) {
    file.writeAsStringSync('${lines.join('\n')}\n');
    return;
  }
  expect(lines, file.readAsLinesSync());
}

ConvertedDive _fixture(int n) {
  final raw = File('test/fixtures/dives/dive_$n.bin').readAsBytesSync();
  return DiveConverter.convert(
    parsed: ShearwaterDiveParser(model: ShearwaterModel.petrel3).parse(raw),
    dcSerial: 0xB89641E4,
    dcDiveNumber: n,
    dcModel: ShearwaterModel.petrel3,
  );
}

/// Every output of a replay: a hash per series with a few values to read,
/// and the 16-compartment states in full. Dart prints a double so that it
/// reads back to the same bits.
List<String> _describeReplay(DecoReplayResult r) {
  String series(Float32List s) {
    if (s.isEmpty) return 'empty';
    final spots = [s.length ~/ 4, s.length ~/ 2, s.length * 3 ~/ 4];
    return '${_hash(s)} ${[for (final i in spots) s[i]]}';
  }

  final signed = r.gf99SignedSeries;
  final onGassing = r.gf99OnGassing;
  return [
    'algorithm: ${r.algorithm.name} gf ${r.gfLow}/${r.gfHigh} '
        'conservatism ${r.vpmbConservatism}',
    'samples: ${r.gf99Series.length}',
    'gf99: ${series(r.gf99Series)}',
    'gf99Signed: ${signed == null ? null : series(signed)}',
    'gf99OnGassing: ${onGassing == null ? null : _hash(onGassing)}',
    'surfGf: ${series(r.surfGfSeries)}',
    'ceiling: ${series(r.ceilingMeters)}',
    for (final (c, s) in r.tissueLoadsPct.indexed) 'load $c: ${series(s)}',
    'surfaceGfFinal: ${r.surfaceGfFinal}',
    'maxGf99: ${r.maxGf99}',
    'maxSurfGf: ${r.maxSurfGf}',
    'finalN2: ${r.finalN2Bar}',
    'finalHe: ${r.finalHeBar}',
    'peakN2: ${r.peakDepthN2Bar}',
    'peakHe: ${r.peakDepthHeBar}',
    'triggerN2: ${r.triggerN2Bar}',
    'triggerHe: ${r.triggerHeBar}',
    // The planner's own ceiling, whose rounding a whole-minute stop hides.
    if (r.triggerN2Bar.isNotEmpty)
      for (final gf in [0.3, 0.85])
        'planner ceiling at GF $gf: '
            '${ceilingMeters(pN2: r.triggerN2Bar, pHe: r.triggerHeBar, gfFraction: gf)}',
  ];
}

String _gas(DiveGasMix g) =>
    '${g.oxygenPercent}/${g.heliumPercent}${g.isDiluent ? ' dil' : ''}';

String _leg(AscentStop s) =>
    '  ${s.depthStartMeters}>${s.depthEndMeters} m '
    '${s.duration.inMicroseconds} us ${_gas(s.gas)} '
    '${s.volumeLitresConsumed} L sp ${s.setpointBar}'
    '${s.inOverhead ? ' overhead' : ''}${s.isSurfaceGap ? ' gap' : ''}';

String _warning(Ppo2Warning w) =>
    '  ${_gas(w.gas)} ${w.depthMeters} m ${w.ppo2} bar limit ${w.limit}';

List<String> _describeSimulation(PlanSimulatorOutput o) => [
      'simulation:',
      'triggerN2: ${o.triggerN2Bar}',
      'triggerHe: ${o.triggerHeBar}',
      'trigger: ${o.triggerDepthMeters} m gas ${o.triggerGasIndex} '
          'sp ${o.triggerSetpointBar} ${o.triggerRuntime.inMicroseconds} us '
          'after ${o.triggerProfileLegCount} legs',
      'endN2: ${o.endN2Bar}',
      'endHe: ${o.endHeBar}',
      'end: ${o.endDepthMeters} m ${o.totalRuntime.inMicroseconds} us',
      'transit: deco ${o.transitDecoRequired} '
          'unsolved ${o.transitUnsolvedStopDepthMeters}',
      'cns ${o.cnsPercent} otu ${o.otuTotal} '
          'density ${o.maxDensityGramsPerLitre}',
      ...o.profile.map(_leg),
    ];

List<String> _describePlan(PlanResult r) => [
      'plan:',
      'runtime: ${r.totalRuntime.inMicroseconds} us',
      'deco ${r.decoRequired} unsolved ${r.unsolvedStopDepthMeters}',
      'cns ${r.cnsPercent} otu ${r.otuTotal} '
          'density ${r.maxDensityGramsPerLitre}',
      'o2 ${r.oxygenConsumedLitres} L gas ${r.gasConsumedLitres} L',
      for (final g in r.gasConsumedByMix) '  ${_gas(g.gas)} ${g.litres} L',
      'warnings:',
      ...r.ppo2Warnings.map(_warning),
      'profile:',
      ...r.profile.map(_leg),
      'ascent:',
      ...r.diveAscent.map(_leg),
      'bailout from ${r.bailoutTriggerDepthMeters} m '
          'after ${r.bailoutProfile.length} legs: '
          '${r.bailout.scenario.name} ${r.bailout.verdict.name}',
      'time ${r.bailout.totalTime.inMicroseconds} us '
          'route ${r.bailout.routeDuration?.inMicroseconds} us '
          'unsolved ${r.bailout.unsolvedStopDepthMeters}',
      ...r.bailout.stops.map(_leg),
      for (final MapEntry(key: g, value: u) in r.bailout.perGas.entries)
        '  ${_gas(g)} needs ${u.requiredL} L has ${u.availableL} L',
      for (final p in r.bailout.stagePickups)
        '  pickup ${_gas(p.gas)} ${p.depthMeters} m ${p.minutesIntoExit} min',
      ...r.bailout.verdictDetails.map((d) => '  $d'),
      ...r.bailout.ppo2Warnings.map(_warning),
    ];

/// Both stages of a plan; the first also holds the tissue states, which
/// [PlanResult] leaves out. Settings as in plan_reference_test.dart.
List<String> _plan({
  required DivePlanMode mode,
  required List<DivePlanGas> gases,
  required List<DivePlanSegment> segments,
  List<DivePlanBailoutBottle> bailout = const [],
  double decoSwitchDepthMeters = 0,
  bool overhead = false,
}) =>
    [
      ..._describeSimulation(simulatePlan(
        gases: gases,
        segments: segments,
        mode: mode,
        descentRateMpm: 18,
        ascentRateMpm: 9,
        bottomSetpoint: 1.3,
        transitSetpoint: 0.7,
        gfLow: 30,
        gfHigh: 85,
        lastStopDepthMeters: 6,
      )),
      ..._describePlan(runPlan(
        gases: gases,
        segments: segments,
        bailout: bailout,
        mode: mode,
        gfLow: 30,
        gfHigh: 85,
        useVpmb: false,
        vpmbConservatism: 2,
        ascentRateMpm: 9,
        descentRateMpm: 18,
        bottomSetpoint: 1.3,
        transitSetpoint: 0.7,
        decoSetpoint: 1.4,
        decoSwitchDepthMeters: decoSwitchDepthMeters,
        lastStopDepthMeters: 6,
        availableTanks: const [kAl40, kAl80],
        overhead: overhead,
      )!),
    ];

const _diluent = [
  DivePlanGas(oxygenPercent: 18, heliumPercent: 45, isDiluent: true),
];
const _ccrSegments = [
  DivePlanSegment(
      depthMeters: 60, durationMinutes: 40, gasMixIndex: 0, setpoint: 1.3),
];

void main() {
  final mathLibraryHash = _mathLibraryHash();
  final skip = mathLibraryHash == _goldenMathLibraryHash || _update
      ? null
      : 'exp()/pow() round differently here ($mathLibraryHash) than where '
          'the goldens were written';

  group('bit-identical deco maths', skip: skip, () {
    for (final n in [711, 712, 713, 717]) {
      test('replay of dive_$n, both engines', () {
        final c = _fixture(n);
        final samples = SampleStub(
          depthMeters: c.samples.depthMeters,
          gasMixIndex: c.samples.gasMixIndex,
          setpointBar: c.samples.setpointBar,
          sampleIntervalMs: c.samples.sampleIntervalMs,
        );
        final trigger = samples.depthMeters.length ~/ 3;
        final surface = c.dive.atmosphericPressureMbar / 1000.0;
        _expectGolden('replay_$n', [
          ..._describeReplay(Zhl16cReplay().run(
            samples: samples,
            gasMixes: c.dive.gasMixes,
            gfLow: c.dive.gfLow,
            gfHigh: c.dive.gfHigh,
            triggerSampleIdx: trigger,
            surfacePressureBar: surface,
          )),
          ..._describeReplay(VpmbReplay().run(
            samples: samples,
            gasMixes: c.dive.gasMixes,
            conservatism: 2,
            triggerSampleIdx: trigger,
            surfacePressureBar: surface,
          )),
        ]);
      });
    }

    test('replay of a dive without samples', () {
      final samples = SampleStub(
        depthMeters: Float32List(0),
        gasMixIndex: Uint8List(0),
        sampleIntervalMs: 10000,
      );
      const air = [
        DiveGasMix(oxygenPercent: 21, heliumPercent: 0, isDiluent: false),
      ];
      _expectGolden('replay_empty', [
        ..._describeReplay(Zhl16cReplay()
            .run(samples: samples, gasMixes: air, gfLow: 30, gfHigh: 85)),
        ..._describeReplay(VpmbReplay()
            .run(samples: samples, gasMixes: air, conservatism: 2)),
      ]);
    });

    test('CCR plan', () {
      _expectGolden(
        'plan_ccr',
        _plan(
          mode: DivePlanMode.cc,
          gases: _diluent,
          segments: _ccrSegments,
          decoSwitchDepthMeters: 21,
        ),
      );
    });

    test('OC plan', () {
      _expectGolden(
        'plan_oc',
        _plan(
          mode: DivePlanMode.oc,
          gases: const [
            DivePlanGas(oxygenPercent: 21, heliumPercent: 35, isDiluent: false),
            DivePlanGas(oxygenPercent: 50, heliumPercent: 0, isDiluent: false),
          ],
          segments: const [
            DivePlanSegment(
                depthMeters: 45, durationMinutes: 25, gasMixIndex: 0),
          ],
        ),
      );
    });

    for (final overhead in [false, true]) {
      final route = overhead ? 'overhead' : 'open_water';
      test('bailout plan, $route', () {
        _expectGolden(
          'plan_bailout_$route',
          _plan(
            mode: DivePlanMode.cc,
            gases: const [
              ..._diluent,
              DivePlanGas(
                  oxygenPercent: 50, heliumPercent: 0, isDiluent: false),
            ],
            segments: _ccrSegments,
            bailout: const [
              DivePlanBailoutBottle(
                  gasMixIndex: 0, waterCapacityL: 24, fillPressureBar: 230),
              DivePlanBailoutBottle(
                  gasMixIndex: 1, waterCapacityL: 11.1, fillPressureBar: 200),
            ],
            overhead: overhead,
          ),
        );
      });
    }
  });
}
