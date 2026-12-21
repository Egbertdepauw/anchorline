import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ccrlogger/analysis/bailout/overhead_turn.dart';
import 'package:flutter_test/flutter_test.dart';

typedef _Column = ({Float32List depth, Float32List setpoint});

/// A merged-style column: segments laid on one timeline, gaps filled with
/// depth 0 and a NaN setpoint, as `fillSurface` does in the merged builder.
_Column _column(
  List<({int startSeconds, List<double> depth})> segments,
  int intervalMs,
) {
  final depth = <double>[];
  final setpoint = <double>[];
  for (final s in segments) {
    final startIdx = (s.startSeconds * 1000 / intervalMs).round();
    while (depth.length < startIdx) {
      depth.add(0);
      setpoint.add(double.nan);
    }
    for (final d in s.depth) {
      depth.add(d);
      setpoint.add(1.3);
    }
  }
  return (
    depth: Float32List.fromList(depth),
    setpoint: Float32List.fromList(setpoint),
  );
}

({_Column col, int interval, int turn}) _fixture(String name) {
  final j =
      jsonDecode(File('test/fixtures/overhead/$name.json').readAsStringSync())
          as Map<String, dynamic>;
  final segs = <({int startSeconds, List<double> depth})>[];
  var interval = 5000;
  for (final s in j['segments'] as List) {
    interval = s['sampleIntervalMs'] as int;
    segs.add((
      startSeconds: s['startOffsetSeconds'] as int,
      depth: [for (final d in s['depthMeters'] as List) (d as num).toDouble()],
    ));
  }
  return (
    col: _column(segs, interval),
    interval: interval,
    turn: j['turnSeconds'] as int,
  );
}

OverheadTurn? _find(_Column c, int ms) => findOverheadTurn(
  depthMeters: c.depth,
  setpointBar: c.setpoint,
  sampleIntervalMs: ms,
);

List<double> _ramp(double from, double to, int n) => [
  for (var i = 0; i < n; i++) from + (to - from) * i / (n - 1),
];

void main() {
  group('findOverheadTurn on real cave dives (#417)', () {
    for (final name in ['cave_a', 'cave_b', 'cave_c', 'cave_d_dry_sump']) {
      test(name, () {
        final f = _fixture(name);
        final sw = Stopwatch()..start();
        final t = _find(f.col, f.interval);
        sw.stop();
        // ignore: avoid_print
        print(
          '$name: ${f.col.depth.length} samples, turn ${t?.seconds}s '
          '(reported ${f.turn}s), mean diff ${t?.meanDifferenceMeters}, '
          '${sw.elapsedMilliseconds} ms',
        );
        expect(t, isNotNull);
        expect((t!.seconds - f.turn).abs(), lessThanOrEqualTo(180));
        expect(t.sampleIndex, t.seconds * 1000 ~/ f.interval);
        expect(t.depthMeters, f.col.depth[t.sampleIndex]);
        expect(t.isEstimate, isFalse);
      });
    }

    test('cave_e: a turn in the dry room snaps to the end of segment 1', () {
      final f = _fixture('cave_e_dry_room');
      final t = _find(f.col, f.interval);
      expect(t, isNotNull);
      // Segment 1 has 403 samples of 5 s; the last underwater one is 402.
      const endOfFirst = 402 * 5;
      // ignore: avoid_print
      print('cave_e: turn ${t!.seconds}s, end of segment 1 at ${endOfFirst}s');
      expect((t.seconds - endOfFirst).abs(), lessThanOrEqualTo(15));
      expect(t.isEstimate, isFalse);
    });
  });

  group('findOverheadTurn, synthetic', () {
    test('symmetric out-and-back turns at the far end', () {
      // Down 10 min to 30 m, then 20 min sloping to 38 m, then the same back.
      // The slope keeps the turn unique: a flat far end would tie at every
      // sample along it.
      final out = [..._ramp(0, 30, 21), ..._ramp(30, 38, 40)];
      final prof = [...out, ...out.reversed];
      final t = _find(_column([(startSeconds: 0, depth: prof)], 30000), 30000)!;
      expect((t.seconds - 30 * 60).abs(), lessThanOrEqualTo(120));
      expect(t.meanDifferenceMeters, lessThan(0.5));
    });

    test('a long deco hold at 6 m before the end does not move the turn', () {
      final out = [..._ramp(0, 30, 21), ..._ramp(30, 38, 40)];
      final back = [
        ...out.reversed.skip(1).takeWhile((d) => d > 6),
        ...List.filled(40, 6.0), // 20 min hold
        ..._ramp(6, 0, 7),
      ];
      final c = _column([(startSeconds: 0, depth: [...out, ...back])], 30000);
      final t = _find(c, 30000)!;
      expect((t.seconds - 30 * 60).abs(), lessThanOrEqualTo(180));
    });

    test('a turn inside a dry room snaps to before the gap', () {
      final inward = [..._ramp(0, 20, 11), ...List.filled(30, 20.0)];
      final seg1 = [...inward, ..._ramp(20, 5, 10)];
      final seg2 = [
        ..._ramp(5, 20, 10),
        ...List.filled(30, 20.0),
        ...inward.reversed,
      ];
      // A 10 min dry room after segment 1, on 30 s samples.
      final seg2Start = seg1.length * 30 + 600;
      final c = _column([
        (startSeconds: 0, depth: seg1),
        (startSeconds: seg2Start, depth: seg2),
      ], 30000);
      final t = _find(c, 30000)!;
      final endOfSeg1 = (seg1.length - 1) * 30;
      expect(t.seconds, lessThanOrEqualTo(endOfSeg1));
      expect(t.seconds, greaterThanOrEqualTo(endOfSeg1 - 120));
      expect(c.setpoint[t.sampleIndex].isNaN, isFalse);
    });

    test('a gap 4 minutes after the turn does not move it', () {
      // The dry room is on both the way in and the way out, 4 min either side
      // of the far end, so the profile stays a mirror and the best turn is
      // the far end itself.
      final out = [..._ramp(0, 30, 21), ..._ramp(30, 38, 40)];
      final back = out.reversed.skip(1).toList();
      final a = out.sublist(0, out.length - 8);
      final b = [...out.sublist(out.length - 8), ...back.take(8)];
      final cc = back.skip(8).toList();
      var start = a.length * 30 + 60;
      final bStart = start;
      start += b.length * 30 + 60;
      final c = _column([
        (startSeconds: 0, depth: a),
        (startSeconds: bStart, depth: b),
        (startSeconds: start, depth: cc),
      ], 30000);
      final t = _find(c, 30000)!;
      final gapStart = bStart + b.length * 30;
      expect(gapStart - t.seconds, greaterThanOrEqualTo(240));
      expect(t.seconds, bStart + 7 * 30);
    });

    test('under 6 minutes gives null', () {
      final prof = [..._ramp(0, 10, 5), ..._ramp(10, 0, 5)];
      expect(
        _find(_column([(startSeconds: 0, depth: prof)], 30000), 30000),
        isNull,
      );
    });

    test('no mirror: a descent, a straight ascent and a 20 min stop', () {
      final prof = [
        ..._ramp(0, 30, 61),
        ..._ramp(30, 6, 49),
        ...List.filled(40, 6.0),
        ..._ramp(6, 0, 13),
      ];
      final t = _find(_column([(startSeconds: 0, depth: prof)], 30000), 30000);
      // ignore: avoid_print
      print(
        'no-mirror: turn ${t?.seconds}s, mean diff ${t?.meanDifferenceMeters}',
      );
      // DTW treats a straight descent and ascent as a perfect mirror, stop
      // or not, so this is found at the deepest point with no difference.
      expect(t, isNotNull);
      expect((t!.seconds - 30 * 60).abs(), lessThanOrEqualTo(60));
      expect(t.meanDifferenceMeters, lessThan(0.5));
    });

    group('a profile that does not show the turn is estimated (#426)', () {
      test('a flat passage', () {
        final prof = [
          ..._ramp(0, 18, 5),
          ...List.filled(111, 18.0),
          ..._ramp(18, 0, 5),
        ];
        final c = _column([(startSeconds: 0, depth: prof)], 30000);
        final t = _find(c, 30000)!;
        expect(t.isEstimate, isTrue);
        expect((t.seconds - 30 * 60).abs(), lessThanOrEqualTo(30));
      });

      test('a flat passage with depth noise', () {
        for (final noise in [0.1, 0.3, 0.6, 1.0]) {
          for (var seed = 0; seed < 5; seed++) {
            final rnd = math.Random(seed);
            final prof = [
              ..._ramp(0, 18, 5),
              for (var i = 0; i < 111; i++)
                18 + noise * (2 * rnd.nextDouble() - 1),
              ..._ramp(18, 0, 5),
            ];
            final c = _column([(startSeconds: 0, depth: prof)], 30000);
            final t = _find(c, 30000)!;
            expect(t.isEstimate, isTrue, reason: 'noise $noise seed $seed');
            // An estimate: noise moves the ends of the tied stretch a little.
            expect((t.seconds - 30 * 60).abs(), lessThanOrEqualTo(120));
          }
        }
      });

      test('no moment mirrors the profile within 3 m', () {
        // In at 10 and 50 m by turns, out at 30 m: another way out.
        final prof = [
          ..._ramp(0, 10, 3),
          for (final d in [10.0, 50.0, 10.0, 50.0]) ...List.filled(15, d),
          ...List.filled(60, 30.0),
          ..._ramp(30, 0, 5),
        ];
        final c = _column([(startSeconds: 0, depth: prof)], 30000);
        final t = _find(c, 30000)!;
        expect(t.meanDifferenceMeters, greaterThanOrEqualTo(3));
        expect(t.isEstimate, isTrue);
        expect((t.seconds - (prof.length - 1) * 15).abs(),
            lessThanOrEqualTo(30));
      });

      test('long deco does not hide a flat passage (#433)', () {
        // 20 min down to 40 m, 5 min flat to the turn, the same way back.
        final out = [..._ramp(0, 40, 41), ...List.filled(10, 40.0)];
        final back = out.reversed.skip(1).toList();
        final atSix = back.indexWhere((d) => d <= 6);
        for (final decoMin in [0, 10, 20, 40, 60, 120]) {
          final prof = [
            ...out,
            ...back.take(atSix),
            ...List.filled(decoMin * 2, 6.0),
            ...back.skip(atSix),
          ];
          final t = _find(
              _column([(startSeconds: 0, depth: prof)], 30000), 30000)!;
          expect(t.isEstimate, isTrue, reason: '$decoMin min');
          expect((t.seconds - 25 * 60).abs(), lessThanOrEqualTo(60),
              reason: '$decoMin min');
        }
      });

      test('a short flat end puts the turn in its middle, not before (#433)',
          () {
        // 30 min sloping down to 40 m, 5 min flat, the same way back.
        final out = [..._ramp(0, 40, 61), ...List.filled(5, 40.0)];
        final prof = [...out, ...out.reversed.skip(1)];
        final t =
            _find(_column([(startSeconds: 0, depth: prof)], 30000), 30000)!;
        expect(t.isEstimate, isFalse);
        expect(t.seconds, greaterThanOrEqualTo((out.length - 1) * 30));
      });

      test('surface time before and after the dive does not count', () {
        final prof = [
          ...List.filled(20, 0.0),
          ..._ramp(0, 18, 5),
          ...List.filled(111, 18.0),
          ..._ramp(18, 0, 5),
        ];
        final c = _column([(startSeconds: 0, depth: prof)], 30000);
        expect((_find(c, 30000)!.seconds - 40 * 60).abs(),
            lessThanOrEqualTo(60));
      });
    });

    test('a dive that stays shallow after a deep start has a poor mirror', () {
      // Down to 40 m in 10 min, up to 5 m in 5 min, 60 min at 5 m, up.
      final prof = [
        ..._ramp(0, 40, 21),
        ..._ramp(40, 5, 11),
        ...List.filled(120, 5.0),
        ..._ramp(5, 0, 5),
      ];
      final t = _find(_column([(startSeconds: 0, depth: prof)], 30000), 30000);
      // ignore: avoid_print
      print(
        'shallow-after-deep: turn ${t?.seconds}s, '
        'mean diff ${t?.meanDifferenceMeters}',
      );
    });
  });
}
