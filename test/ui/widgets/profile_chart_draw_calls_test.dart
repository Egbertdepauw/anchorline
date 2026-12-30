import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:ccrlogger/analysis/deco/replay_result.dart';
import 'package:ccrlogger/ui/theme/tokens.dart';
import 'package:ccrlogger/ui/widgets/profile_chart.dart';
import 'package:ccrlogger/ui/widgets/trace_segmented_bar.dart' show TraceType;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;
import 'package:subsurface_core/data/models/sample_set.dart';

/// Pins what [ProfileChartPainter] draws, call by call and in order.
///
/// PNG goldens are only compared on macOS (see
/// `cylinder_label_renderer_test.dart`), so CI would not notice a trace that
/// moved. The call lists in `draw_calls/` compare on every platform. After an
/// intended change, rewrite them with `flutter test --update-goldens` on this
/// file and read the diff.
///
/// A paragraph doesn't give its text back, so a label is pinned by position
/// and size only.
class _RecordingCanvas implements Canvas {
  final calls = <String>[];

  @override
  dynamic noSuchMethod(Invocation invocation) {
    final name = invocation.memberName.toString().split('"')[1];
    // Formatted now, not later: the painter reuses one Paint for many calls.
    calls.add([name, ...invocation.positionalArguments.map(_format)].join(' '));
    return null;
  }

  static String _format(Object? arg) => switch (arg) {
        double v => _num(v),
        Offset o => '(${_num(o.dx)},${_num(o.dy)})',
        Rect r => '[${_num(r.left)},${_num(r.top)},'
            '${_num(r.right)},${_num(r.bottom)}]',
        RRect r => '${_format(r.outerRect)}r${_num(r.tlRadiusX)}',
        Paint p => '#${p.color.toARGB32().toRadixString(16).padLeft(8, '0')}'
            '/${p.style.name}/${_num(p.strokeWidth)}'
            '/${p.strokeCap.name}/${p.strokeJoin.name}',
        Path p => _path(p),
        ui.Paragraph p => 'text ${_num(p.longestLine)}x${_num(p.height)}',
        _ => '$arg',
      };

  /// A Path is opaque, so it is written as points along each contour, close
  /// enough together that a moved vertex shows.
  static String _path(Path path) {
    const stepPx = 12.0;
    final contours = <String>[];
    for (final m in path.computeMetrics()) {
      final points = <String>[];
      for (var d = 0.0; d < m.length; d += stepPx) {
        points.add(_format(m.getTangentForOffset(d)!.position));
      }
      points.add(_format(m.getTangentForOffset(m.length)!.position));
      contours.add('${m.isClosed ? 'closed' : 'open'} ${_num(m.length)} '
          '${points.join(' ')}');
    }
    return 'path{${contours.join(' | ')}}';
  }

  /// Two decimals: far below a pixel, and above any float noise between
  /// platforms. Adding 0.0 turns -0.0 into 0.0.
  static String _num(double v) =>
      (double.parse(v.toStringAsFixed(2)) + 0.0).toString();
}

/// A square dive with a stop: one sample per 30 s, down to 42 m, a hold at
/// 6 m, then the surface.
const _depths = <double>[
  0, 9, 20, 31, 40, 42, 42, 41, 42, 38, //
  30, 22, 15, 9, 6, 6, 6, 6, 3, 0.4, 0,
];
final _n = _depths.length;

Float32List _series(double Function(int i) f, [int? n]) =>
    Float32List.fromList(List.generate(n ?? _n, f));

SampleSet _samples({
  int? count,
  double Function(int i)? depth,
  double Function(int i)? ppo2,
  double Function(int i)? setpoint,
  double Function(int i)? temperature,
  double Function(int i)? stop,
  int Function(int i)? gas,
  List<Float32List> tanks = const [],
}) {
  final n = count ?? _n;
  Float32List s(double Function(int i)? f) => _series(f ?? (_) => 0, n);
  return SampleSet(
    diveId: 'draw-calls',
    sampleCount: n,
    sampleIntervalMs: 30000,
    depthMeters: s(depth ?? (i) => _depths[i]),
    temperatureCelsius: s(temperature),
    ppo2Bar: s(ppo2),
    cellMv0: s((i) => 45.0 + i % 4),
    cellMv1: s((i) => 48.0 + i % 3),
    cellMv2: s((i) => 51.0 - i % 5),
    setpointBar: s(setpoint),
    cns: Float32List(n),
    decoStopDepthMeters: s(stop),
    decoTimeSeconds: Int32List(n),
    ttsSeconds: Int32List(n),
    gasMixIndex: Uint8List.fromList(List.generate(n, gas ?? (_) => 0)),
    statusFlags: Uint8List(n),
    tankPressuresBar: tanks,
  );
}

DecoReplayResult _replay({required bool signed}) => DecoReplayResult(
      gf99Series: _series((i) => i < 10 ? 0 : (i - 9) * 16.0),
      gf99SignedSeries:
          signed ? _series((i) => i == 3 ? double.nan : i * 9.0 - 60) : null,
      gf99OnGassing: signed
          ? Uint8List.fromList(List.generate(_n, (i) => i < 11 ? 1 : 0))
          : null,
      surfGfSeries: Float32List(_n),
      ceilingMeters: _series((i) => i < 6 || i > 17 ? 0 : 8.0 - (i - 6) * 0.6),
      tissueLoadsPct: const [],
      surfaceGfFinal: 0,
      maxGf99: 0,
      maxSurfGf: 0,
      algorithm: signed ? DecoAlgorithm.zhl16c : DecoAlgorithm.vpmb,
    );

/// Logged stops: 9 m, then 6 m to the end of the hold.
double _stops(int i) => i < 8 || i > 17 ? 0 : (i < 11 ? 9 : 6);

const _ccrMixes = [
  DiveGasMix(oxygenPercent: 18, heliumPercent: 45, isDiluent: true),
  DiveGasMix(oxygenPercent: 50, heliumPercent: 0, isDiluent: false),
];
const _ocMixes = [
  DiveGasMix(oxygenPercent: 21, heliumPercent: 35, isDiluent: false),
  DiveGasMix(oxygenPercent: 50, heliumPercent: 0, isDiluent: false),
  DiveGasMix(oxygenPercent: 100, heliumPercent: 0, isDiluent: false),
];

double _loopPpo2(int i) => i < 3 ? 0.7 : 1.2 + (i % 3) * 0.05;
double _loopSetpoint(int i) => i < 3 ? 0.7 : 1.3;

final _scenes = <String, ProfileChartPainter>{
  'ccr': ProfileChartPainter(
    samples: _samples(
      ppo2: _loopPpo2,
      setpoint: _loopSetpoint,
      temperature: (i) => 14 - i * 0.4,
      gas: (i) => i < 12 ? 0 : 1,
    ),
    visibleTraces: const {
      TraceType.ppo2,
      TraceType.setpoint,
      TraceType.cells,
      TraceType.gasChanges,
      TraceType.density,
      TraceType.end,
      TraceType.waterTemp,
    },
    crosshairIndex: 7,
    palette: AppColors.wreck,
    // The middle cell has no usable factor and takes the default.
    cellCalibration: const [0.024, 0, 0.022],
    gasMixes: _ccrMixes,
    densitySeries: _series((i) => i == 6 ? double.nan : 1.5 + _depths[i] / 9),
    endSeries: _series((i) => i == 8 ? double.nan : _depths[i] * 0.8),
  ),
  'oc_gas_switches_tanks': ProfileChartPainter(
    samples: _samples(
      // Under 0.5 °C of change: no min and max labels.
      temperature: (i) => 20 + (i % 2) * 0.2,
      gas: (i) => i < 11 ? 0 : (i < 14 ? 1 : 2),
      tanks: [
        _series((i) => 220 - i * 7.0),
        Float32List(_n),
        _series((i) => i < 11 ? 0 : 200 - i * 3.0),
      ],
    ),
    visibleTraces: const {
      TraceType.gasChanges,
      TraceType.tanks,
      TraceType.waterTemp,
    },
    crosshairIndex: null,
    palette: AppColors.wreck,
    useSpeedColoredGraph: false,
    gasMixes: _ocMixes,
  ),
  'deco_signed_gf99_turn': ProfileChartPainter(
    samples: _samples(
        ppo2: _loopPpo2, setpoint: _loopSetpoint, stop: _stops),
    visibleTraces: const {
      TraceType.deco,
      TraceType.gf99,
      TraceType.ceiling,
      TraceType.setpoint,
    },
    crosshairIndex: 14,
    palette: AppColors.wreck,
    decoReplay: _replay(signed: true),
    turnIndex: 8,
  ),
  'deco_vpmb_zoomed': ProfileChartPainter(
    samples: _samples(stop: _stops),
    visibleTraces: const {TraceType.deco, TraceType.gf99, TraceType.ceiling},
    crosshairIndex: null,
    palette: AppColors.wreck,
    decoReplay: _replay(signed: false),
    viewStart: 0.4,
    viewEnd: 0.9,
  ),
  'deco_without_replay': ProfileChartPainter(
    samples: _samples(stop: _stops),
    visibleTraces: const {TraceType.deco, TraceType.gf99, TraceType.ceiling},
    crosshairIndex: null,
    palette: AppColors.wreck,
  ),
  'merged_dive_gap': ProfileChartPainter(
    samples: _samples(
      ppo2: (i) => i > 8 && i < 12 ? double.nan : _loopPpo2(i),
      setpoint: (i) => i > 8 && i < 12 ? double.nan : _loopSetpoint(i),
    ),
    visibleTraces: const {TraceType.ppo2, TraceType.setpoint},
    crosshairIndex: null,
    palette: AppColors.wreck,
  ),
  'one_sample': ProfileChartPainter(
    samples: _samples(count: 1, depth: (_) => 12, ppo2: (_) => 0.7),
    visibleTraces: TraceType.values.toSet(),
    crosshairIndex: 5,
    palette: AppColors.wreck,
    gasMixes: _ccrMixes,
  ),
};

List<String> _callsOf(ProfileChartPainter painter, Size size) {
  final canvas = _RecordingCanvas();
  painter.paint(canvas, size);
  return canvas.calls;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const size = Size(400, 260);

  for (final MapEntry(key: name, value: painter) in _scenes.entries) {
    test('$name draws the recorded calls', () {
      final calls = _callsOf(painter, size);
      final file = File('test/ui/widgets/draw_calls/$name.txt');
      if (autoUpdateGoldenFiles) {
        file.parent.createSync(recursive: true);
        file.writeAsStringSync('${calls.join('\n')}\n');
      }
      expect(calls, file.readAsLinesSync());
    });
  }

  test('an empty dive draws nothing', () {
    final painter = ProfileChartPainter(
      samples: _samples(count: 0),
      visibleTraces: TraceType.values.toSet(),
      crosshairIndex: 0,
      palette: AppColors.wreck,
    );
    expect(_callsOf(painter, size), isEmpty);
  });

  test('a chart too small for its margins draws nothing', () {
    expect(_callsOf(_scenes['ccr']!, const Size(80, 30)), isEmpty);
  });
}
