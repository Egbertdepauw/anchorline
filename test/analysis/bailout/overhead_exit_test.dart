import 'dart:typed_data';

import 'package:ccrlogger/analysis/bailout/ascent_simulator.dart'
    show AscentStop;
import 'package:ccrlogger/analysis/bailout/bailout_planner.dart';
import 'package:ccrlogger/analysis/bailout/bailout_result.dart';
import 'package:ccrlogger/analysis/bailout/overhead_exit.dart';
import 'package:ccrlogger/analysis/bailout/tank_recommender.dart'
    show kAl40, kAl80, kTank12L300, kTank68L300;
import 'package:ccrlogger/data/models/dive_plan.dart' show DivePlanSegment;
import 'package:flutter_test/flutter_test.dart';
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;

const _tx2135 =
    DiveGasMix(oxygenPercent: 21, heliumPercent: 35, isDiluent: false);
const _ean50 = DiveGasMix(oxygenPercent: 50, heliumPercent: 0, isDiluent: false);

List<double> get _surfaceN2 => List.filled(16, 0.75);
List<double> get _surfaceHe => List.filled(16, 0.0);
List<double> get _loadedN2 => List.generate(16, (i) => i < 4 ? 1.1 : 0.75);
List<double> get _techLoadedN2 => List.generate(16, (i) => i < 8 ? 2.6 : 1.6);
List<double> get _techLoadedHe => List.generate(16, (i) => i < 8 ? 0.7 : 0.3);

/// Scenario A with generous cylinders, so a test reads stops and litres and
/// not the verdict.
BailoutResult _plan({
  OverheadRoute? route,
  double maxDepth = 30,
  List<double>? n2,
  List<double>? he,
  List<DiveGasMix> tanks = const [_tx2135, _ean50],
  double? triggerDepth,
}) =>
    planBailout(
      diveId: 't',
      maxDepthMeters: maxDepth,
      triggerDepthMeters: triggerDepth,
      recordedDiluent: null,
      tissueN2Bar: n2 ?? _surfaceN2,
      tissueHeBar: he ?? _surfaceHe,
      userBailoutTanks: tanks,
      userTankVolumesL: {for (final t in tanks) t: 100000.0},
      bailoutCapableDiluent: false,
      gfLow: 30,
      gfHigh: 80,
      sacBottom: 20,
      sacDeco: 15,
      ascentRateFast: 18,
      ascentRateSlow: 9,
      availableTanks: const [kAl40, kAl80, kTank68L300, kTank12L300],
      route: route,
    );

double _litres(BailoutResult r) =>
    r.perGas.values.fold(0.0, (s, u) => s + u.requiredL);

Iterable<AscentStop> _holds(BailoutResult r) =>
    r.stops.where((s) => s.isStop && s.inOverhead && !s.isSurfaceGap);

void main() {
  group('routeFromSamples', () {
    test('reverses the profile and keeps each step time', () {
      // 10 s samples: surface, descent over 40 s, 50 s at 20 m.
      final depth =
          Float32List.fromList([0, 0, 5, 10, 15, 20, 20, 20, 20, 20, 20]);
      final sp = Float32List.fromList(List.filled(11, 1.3));
      final route = routeFromSamples(depth, sp, 10000, 10);
      expect(route.startDepthMeters, 20);
      expect(route.steps.length, 2);
      expect(route.steps[0].seconds, 50);
      expect(route.steps[0].endDepthMeters, 20);
      expect(route.steps[1].seconds, 40);
      expect(route.steps[1].endDepthMeters, 0);
      expect(route.steps.any((s) => s.isSurfaceGap), isFalse);
      expect(route.duration, const Duration(seconds: 90));
    });

    test('a surface gap becomes a gap step; the legs beside it stay dives', () {
      const nan = double.nan;
      final depth = Float32List.fromList([0, 10, 10, 0, 0, 0, 10, 10]);
      final sp =
          Float32List.fromList([1.3, 1.3, 1.3, nan, nan, nan, 1.3, 1.3]);
      final route = routeFromSamples(depth, sp, 10000, 7);
      // Out: flat at 10 m, up to 0, the gap, down to 10, up to 0.
      expect(route.steps.map((s) => s.endDepthMeters), [10, 0, 0, 10, 10, 0]);
      expect(route.steps.map((s) => s.isSurfaceGap),
          [false, false, true, false, false, false]);
      // Only the time at the surface is the gap: samples 3 to 5, 20 s.
      expect(route.steps[2].seconds, 20);
      expect(route.steps[1].seconds, 10);
      expect(route.steps[3].seconds, 10);
    });

    test('keepDepths keeps a stage drop the simplification would erase', () {
      final depth = Float32List.fromList([0, 20.8, 21.5, 20.8, 20.8, 20.8]);
      final sp = Float32List.fromList(List.filled(6, 1.3));
      final plain = routeFromSamples(depth, sp, 10000, 5);
      expect(plain.steps.any((s) => s.endDepthMeters > 21), isFalse);
      final route = routeFromSamples(depth, sp, 10000, 5, keepDepths: [21]);
      expect(route.steps.any((s) => s.endDepthMeters > 21), isTrue);
      final r = _plan(route: route, maxDepth: 21.5);
      expect(r.stagePickups.single.gas, _ean50);
      expect(r.stagePickups.single.depthMeters, 21);
    });

    test('a long profile is coalesced to a few steps', () {
      // 30 min at 20 m with 0.3 m wobble, 1 s samples.
      final depth = Float32List.fromList([
        for (var i = 0; i < 1800; i++) 20 + (i % 7 == 0 ? 0.3 : 0.0),
      ]);
      final sp = Float32List.fromList(List.filled(1800, 1.3));
      final route = routeFromSamples(depth, sp, 1000, 1799);
      expect(route.steps.length, lessThan(5));
      expect(route.duration.inSeconds, 1799);
    });
  });

  group('routeFromPlan', () {
    const segs = [
      DivePlanSegment(depthMeters: 30, durationMinutes: 10, gasMixIndex: 0),
      // A 0-minute segment after the last level is an ascent switch.
      DivePlanSegment(depthMeters: 21, durationMinutes: 0, gasMixIndex: 1),
    ];

    test('factor 1.5 makes every step 1.5 times longer', () {
      final a = routeFromPlan(segs, 18, 1.0);
      final b = routeFromPlan(segs, 18, 1.5);
      expect(a.steps.length, 2);
      expect(a.steps[0].seconds, 600);
      expect(a.steps[0].endDepthMeters, 30);
      expect(a.steps[1].endDepthMeters, 0);
      expect(a.startDepthMeters, 30);
      for (var i = 0; i < a.steps.length; i++) {
        expect(b.steps[i].seconds, closeTo(a.steps[i].seconds * 1.5, 1e-9));
      }
    });

    test('a rising transit between levels uses the ascent rate', () {
      const two = [
        DivePlanSegment(depthMeters: 30, durationMinutes: 10, gasMixIndex: 0),
        DivePlanSegment(depthMeters: 15, durationMinutes: 10, gasMixIndex: 0),
      ];
      final r = routeFromPlan(two, 18, 1.0, ascentRateMpm: 9);
      // Exit: 10 min at 15 m, 15 to 30 m (the way in rose 15 m at 9 m/min:
      // 100 s), 10 min at 30 m, 30 to 0 m at 18 m/min.
      expect(r.steps.map((s) => s.seconds), [600, 100, 600, 100]);
      expect(r.steps.map((s) => s.endDepthMeters), [15, 30, 30, 0]);
      final d = routeFromPlan(two, 18, 1.0);
      expect(d.steps[1].seconds, closeTo(50, 1e-9),
          reason: 'without a rate the descent rate is used both ways');
    });

    test('the factor is clamped to 0.5 to 2.0', () {
      expect(routeFromPlan(segs, 18, 9).steps[0].seconds, 1200);
      expect(routeFromPlan(segs, 18, 0.1).steps[0].seconds, 300);
    });

    test('a slower exit needs more gas', () {
      final fast = _plan(
          route: routeFromPlan(segs, 18, 1.0),
          n2: _techLoadedN2,
          he: _techLoadedHe);
      final slow = _plan(
          route: routeFromPlan(segs, 18, 1.5),
          n2: _techLoadedN2,
          he: _techLoadedHe);
      expect(_litres(slow), greaterThan(_litres(fast)));
    });
  });

  group('exit route', () {
    test('a fast reversed rise is slowed to the ascent rate', () {
      // 30 m to 10 m in 20 s is 60 m/min; the fast rate is 18.
      const route = OverheadRoute(startDepthMeters: 30, steps: [
        RouteStep(seconds: 20, endDepthMeters: 10),
        RouteStep(seconds: 60, endDepthMeters: 10),
        RouteStep(seconds: 60, endDepthMeters: 0),
      ]);
      final r = _plan(route: route, tanks: const [_tx2135]);
      expect(r.stops.first.depthStartMeters, 30);
      final rise = r.stops
          .where((s) => s.inOverhead && s.depthStartMeters > s.depthEndMeters);
      final secs = rise.fold<int>(0, (s, x) => s + x.duration.inSeconds);
      // 20 m at 18 m/min is 66.7 s, not 20 s.
      expect(secs, inInclusiveRange(66, 68));
    });

    test('a shallow sump holds before it when the ceiling is deeper', () {
      const route = OverheadRoute(startDepthMeters: 30, steps: [
        RouteStep(seconds: 120, endDepthMeters: 9),
        RouteStep(seconds: 120, endDepthMeters: 20),
        RouteStep(seconds: 120, endDepthMeters: 0),
      ]);
      final r = _plan(route: route, n2: _techLoadedN2, he: _techLoadedHe);
      final holds = _holds(r).toList();
      expect(holds, isNotEmpty);
      // A hold sits deeper than the sump, before the first arrival at 9 m.
      final arrive9 = r.stops.indexWhere(
          (s) => s.inOverhead && !s.isStop && s.depthEndMeters == 9);
      expect(arrive9, greaterThan(r.stops.indexOf(holds.first)));
      expect(holds.first.depthStartMeters, greaterThan(9));

      // Surface tissues need no hold on the same route.
      expect(_holds(_plan(route: route)).where((s) => s.duration.inSeconds > 60),
          isEmpty);
    });

    test('a long rising step holds part-way up, not at its bottom', () {
      const route = OverheadRoute(startDepthMeters: 40, steps: [
        RouteStep(seconds: 600, endDepthMeters: 6),
        RouteStep(seconds: 60, endDepthMeters: 6),
        RouteStep(seconds: 60, endDepthMeters: 0),
      ]);
      final r = _plan(
          route: route,
          maxDepth: 40,
          n2: _techLoadedN2,
          he: _techLoadedHe,
          tanks: const [_tx2135]);
      final hold = _holds(r).first;
      expect(hold.depthStartMeters, lessThan(40));
      expect(hold.depthStartMeters, greaterThan(6));
      // The step is walked up to the hold first.
      final idx = r.stops.indexOf(hold);
      expect(r.stops[idx - 1].depthEndMeters, hold.depthStartMeters);
      expect(r.stops[idx - 1].depthStartMeters, 40);
      // The same minutes at 40 m would take more gas (bottom SAC 20 L/min).
      final minutes = hold.duration.inSeconds / 60.0;
      expect(hold.volumeLitresConsumed, lessThan(20 * 5.013 * minutes));
    });

    const slope = OverheadRoute(startDepthMeters: 40, steps: [
      RouteStep(seconds: 600, endDepthMeters: 6),
      RouteStep(seconds: 60, endDepthMeters: 6),
      RouteStep(seconds: 60, endDepthMeters: 0),
    ]);

    test('the first hold is not above the GF Low ceiling in force', () {
      final r = _plan(
          route: slope,
          maxDepth: 40,
          n2: _techLoadedN2,
          he: _techLoadedHe,
          tanks: const [_tx2135]);
      // GF Low (30) puts the ceiling at about 20.65 m where the walk gets
      // to; a hold at 17 m was above it.
      final hold = _holds(r).firstWhere((s) => s.duration.inSeconds > 60);
      expect(hold.depthStartMeters, greaterThanOrEqualTo(20));
    });

    test('after a hold the rest of the leg runs at the slow rate', () {
      const quick = OverheadRoute(startDepthMeters: 40, steps: [
        RouteStep(seconds: 10, endDepthMeters: 6),
        RouteStep(seconds: 60, endDepthMeters: 6),
        RouteStep(seconds: 60, endDepthMeters: 0),
      ]);
      final r = _plan(
          route: quick,
          maxDepth: 40,
          n2: _techLoadedN2,
          he: _techLoadedHe,
          tanks: const [_tx2135]);
      final hold = _holds(r).firstWhere((s) => s.duration.inSeconds > 60);
      final next = r.stops[r.stops.indexOf(hold) + 1];
      expect(next.depthStartMeters, hold.depthStartMeters);
      expect(next.depthEndMeters, 6);
      final need = (hold.depthStartMeters - 6) / 9 * 60;
      expect(next.duration.inSeconds, greaterThanOrEqualTo(need.floor()));
    });

    test('legs into and out of a dry room are ordinary: ceiling, gas', () {
      const route = OverheadRoute(startDepthMeters: 10, steps: [
        RouteStep(seconds: 60, endDepthMeters: 0),
        RouteStep(seconds: 600, endDepthMeters: 0, isSurfaceGap: true),
      ]);
      final r = _plan(
          route: route,
          maxDepth: 10,
          n2: _techLoadedN2,
          he: _techLoadedHe,
          tanks: const [_tx2135]);
      final gapAt = r.stops.indexWhere((s) => s.isSurfaceGap);
      expect(gapAt, greaterThan(0));
      final before = r.stops.sublist(0, gapAt);
      expect(before.any((s) => s.isStop && s.duration.inSeconds > 60), isTrue,
          reason: 'holds before surfacing into the room');
      expect(before.last.depthEndMeters, 0);
      expect(before.last.volumeLitresConsumed, greaterThan(0));
    });

    test('a pickup split at a step end does not end the rising suffix', () {
      const route = OverheadRoute(startDepthMeters: 30, steps: [
        RouteStep(seconds: 60, endDepthMeters: 21),
        RouteStep(seconds: 60, endDepthMeters: 0),
      ]);
      final r = _plan(route: route, maxDepth: 30);
      final tail = r.stops.where((s) => !s.inOverhead).toList();
      expect(tail.first.depthStartMeters, 30);
      expect(r.stops.any((s) => s.inOverhead), isFalse);
    });

    test('the final ascent matches the open-water ascent (last stop, rates)',
        () {
      const route = OverheadRoute(startDepthMeters: 30, steps: [
        RouteStep(seconds: 120, endDepthMeters: 0),
      ]);
      final a = _plan(
          route: route, n2: _techLoadedN2, he: _techLoadedHe, triggerDepth: 30);
      final b = _plan(n2: _techLoadedN2, he: _techLoadedHe, triggerDepth: 30);
      String sig(BailoutResult r) => r.stops
          .map((s) =>
              '${s.depthStartMeters}-${s.depthEndMeters}/${s.duration.inSeconds}/${s.gas.oxygenPercent}')
          .join(',');
      expect(sig(a), sig(b));
    });

    test('the final ascent never breathes a stage above its pickup depth', () {
      const tx875 =
          DiveGasMix(oxygenPercent: 8, heliumPercent: 75, isDiluent: false);
      const o2 =
          DiveGasMix(oxygenPercent: 100, heliumPercent: 0, isDiluent: false);
      const route = OverheadRoute(startDepthMeters: 40, steps: [
        RouteStep(seconds: 200, endDepthMeters: 0),
      ]);
      final r = _plan(
          route: route, maxDepth: 40, tanks: const [tx875, o2]);
      expect(
          r.stops.where((s) => s.gas == o2 && s.depthStartMeters > 6), isEmpty);
      // The hypoxic bottom mix is reported, not hidden by an unavailable gas.
      expect(r.ppo2Warnings.any((w) => w.tooLow && w.gas == tx875), isTrue);
      expect(r.verdict, BailoutVerdict.insufficient);
    });

    test('the final rising part uses 3 m stops', () {
      const route = OverheadRoute(startDepthMeters: 30, steps: [
        RouteStep(seconds: 120, endDepthMeters: 9),
        RouteStep(seconds: 120, endDepthMeters: 20),
        RouteStep(seconds: 120, endDepthMeters: 0),
      ]);
      final r = _plan(route: route, n2: _techLoadedN2, he: _techLoadedHe);
      final tail = r.stops.where((s) => !s.inOverhead).toList();
      final tailStops =
          tail.where((s) => s.isStop && s.duration.inSeconds > 60);
      expect(tailStops, isNotEmpty);
      for (final s in tailStops) {
        expect(s.depthStartMeters % 3, 0,
            reason: 'stop at ${s.depthStartMeters}');
      }
      expect(tail.first.depthStartMeters, 20);
    });
  });

  group('stage pickup', () {
    // In: 0 to 25 m (where the stage was dropped), then 15 m. Out: 10 min at
    // 15 m, back down to 25 m, then up.
    const route = OverheadRoute(startDepthMeters: 15, steps: [
      RouteStep(seconds: 600, endDepthMeters: 15),
      RouteStep(seconds: 60, endDepthMeters: 25),
      RouteStep(seconds: 300, endDepthMeters: 25),
      RouteStep(seconds: 90, endDepthMeters: 0),
    ]);

    test('EAN50 is not breathed before its pickup, then it is', () {
      final r = _plan(route: route, maxDepth: 25, n2: _loadedN2);
      final inside = r.stops.where((s) => s.inOverhead);
      expect(inside.every((s) => s.gas == _tx2135), isTrue,
          reason: 'bottom gas all the way to the pickup at 21 m');
      final after = r.stops.where((s) => !s.inOverhead);
      expect(after.any((s) => s.gas == _ean50), isTrue);
      expect(r.perGas[_ean50]!.requiredL, greaterThan(0));
      expect(r.stagePickups.length, 1);
      final p = r.stagePickups.single;
      expect(p.gas, _ean50);
      expect(p.depthMeters, 21);
      // 10 min at 15 m, 1 min down, 5 min at 25 m: later than that.
      expect(p.minutesIntoExit, greaterThan(16));
    });

    test('a gas the route never exceeded is available from the start', () {
      const shallow = OverheadRoute(startDepthMeters: 15, steps: [
        RouteStep(seconds: 480, endDepthMeters: 15),
        RouteStep(seconds: 60, endDepthMeters: 0),
      ]);
      final r = _plan(route: shallow, maxDepth: 15, n2: _techLoadedN2);
      expect(r.stagePickups.single.gas, _ean50);
      expect(r.stagePickups.single.minutesIntoExit, 0);
      expect(r.stops.first.gas, _ean50);
      expect(r.perGas[_ean50]!.requiredL, greaterThan(0));
    });
  });

  group('surface gap', () {
    test('uses no cylinder gas and off-gasses on air', () {
      OverheadRoute withGap(double secs) => OverheadRoute(
            startDepthMeters: 10,
            steps: [
              const RouteStep(seconds: 60, endDepthMeters: 10),
              RouteStep(seconds: secs, endDepthMeters: 0, isSurfaceGap: true),
              const RouteStep(seconds: 60, endDepthMeters: 10),
              const RouteStep(seconds: 60, endDepthMeters: 0),
            ],
          );
      final long = _plan(
          route: withGap(1800),
          maxDepth: 10,
          n2: _techLoadedN2,
          he: _techLoadedHe,
          tanks: const [_tx2135]);
      final short = _plan(
          route: withGap(1),
          maxDepth: 10,
          n2: _techLoadedN2,
          he: _techLoadedHe,
          tanks: const [_tx2135]);
      final gap = long.stops.singleWhere((s) => s.isSurfaceGap);
      expect(gap.volumeLitresConsumed, 0);
      expect(gap.depthStartMeters, 0);
      expect(gap.duration.inSeconds, 1800);
      expect(gap.gas.oxygenPercent, 21);
      expect(gap.gas.heliumPercent, 0);
      expect(long.perGas.keys, [_tx2135]);
      Duration nonGap(BailoutResult r) => r.stops
          .where((s) => !s.isSurfaceGap)
          .fold(Duration.zero, (a, s) => a + s.duration);
      expect(nonGap(long), lessThan(nonGap(short)));
    });
  });

  test('without a route the result has no overhead fields', () {
    final r = _plan(maxDepth: 30);
    expect(r.stagePickups, isEmpty);
    expect(r.routeDuration, isNull);
    expect(r.stops.any((s) => s.inOverhead), isFalse);
  });
}
