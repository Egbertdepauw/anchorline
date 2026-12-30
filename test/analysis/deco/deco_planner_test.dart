import 'package:ccrlogger/analysis/deco/deco_planner.dart';
import 'package:ccrlogger/analysis/deco/deco_step.dart';
import 'package:ccrlogger/analysis/deco/tissue_model.dart';
import 'dart:math' as math;
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;
import 'package:flutter_test/flutter_test.dart';

const _air = DiveGasMix(oxygenPercent: 21, heliumPercent: 0, isDiluent: false);
const _ean50 = DiveGasMix(oxygenPercent: 50, heliumPercent: 0, isDiluent: false);
const _o2 = DiveGasMix(oxygenPercent: 100, heliumPercent: 0, isDiluent: false);

List<double> _surfaceN2() =>
    List<double>.filled(16, (1.013 - 0.0627) * 0.79);
List<double> _zeroHe() => List<double>.filled(16, 0.0);

/// Heavily loaded across all compartments — represents a long deep dive.
List<double> _heavilyLoadedN2() => List<double>.filled(16, 4.0);

/// Tissues after [minutes] on air at [depth] m, from surface saturation,
/// with an instant descent (Haldane, same water-vapour convention as the
/// planner).
List<double> _airLoadedN2(double depth, double minutes) {
  final inspired = (1.013 + depth / 10.0 - 0.0627) * 0.79;
  return [
    for (final t in zhl16cTissues)
      (1.013 - 0.0627) * 0.79 +
          (inspired - (1.013 - 0.0627) * 0.79) *
              (1 - math.pow(2, -minutes / t.halfTimeN2Min)),
  ];
}


// ── Replay helpers: the same loading the planner uses (Haldane at the
// leg's mean ambient, water vapour 0.0627 bar, surface 1.013 bar). ──

class _Tissues {
  final List<double> n2;
  final List<double> he;
  _Tissues(this.n2, this.he);
  _Tissues copy() => _Tissues(List.of(n2), List.of(he));

  static _Tissues surface() => _Tissues(
      List<double>.filled(16, (1.013 - 0.0627) * 0.79),
      List<double>.filled(16, 0.0));

  void load(DiveGasMix gas, double meanDepth, double seconds) {
    final inspired = 1.013 + meanDepth / 10.0 - 0.0627;
    final fHe = gas.heliumPercent / 100.0;
    final fN2 = 1.0 - gas.oxygenPercent / 100.0 - fHe;
    for (var c = 0; c < 16; c++) {
      final t = zhl16cTissues[c];
      n2[c] += (inspired * fN2 - n2[c]) *
          (1 - math.pow(2, -seconds / 60 / t.halfTimeN2Min));
      he[c] += (inspired * fHe - he[c]) *
          (1 - math.pow(2, -seconds / 60 / t.halfTimeHeMin));
    }
  }

  double ceiling(double gf) {
    var worst = 0.0;
    for (var c = 0; c < 16; c++) {
      final t = zhl16cTissues[c];
      final load = n2[c] + he[c];
      final rN2 = n2[c] / math.max(load, 1e-9);
      final a = t.aN2 * rN2 + t.aHe * (1 - rN2);
      final b = t.bN2 * rN2 + t.bHe * (1 - rN2);
      final tol = (load - a * gf) * b / (b + gf * (1 - b));
      worst = math.max(worst, (tol - 1.013) * 10);
    }
    return worst;
  }
}

/// Replays [steps] from [start] and returns the worst excess (m) of the
/// ceiling over the arrival depth of each ladder leg, at the GF for that
/// depth. <= 0 means every stop was cleared before it was left.
double _worstArrivalExcess(
    _Tissues start, List<DecoStep> steps, int gfLow, int gfHigh) {
  final t = start.copy();
  // The ladder starts at the first stop: its legs are longer than the
  // 1 m travel legs below it.
  final firstStop = steps
      .firstWhere((s) => s.depthStartMeters - s.depthEndMeters > 1.5)
      .depthStartMeters;
  var worst = double.negativeInfinity;
  for (final s in steps) {
    t.load(s.gas, (s.depthStartMeters + s.depthEndMeters) / 2,
        s.duration.inSeconds.toDouble());
    if (s.isStop || s.depthStartMeters > firstStop) continue;
    final gf = gradientFactorAt(
        depthMeters: s.depthEndMeters,
        firstStopDepthMeters: firstStop,
        gfLow: gfLow,
        gfHigh: gfHigh);
    worst = math.max(worst, t.ceiling(gf) - s.depthEndMeters);
  }
  return worst;
}

/// Schedule invariants every plan must keep (#296, #299): it starts at
/// [start] and climbs without a gap or a descent to 0 m; every hold sits
/// on a 3 m multiple, the last stop, the start depth or a depth in
/// [extraHoldDepths]; every gas change opens with a hold on the new gas at
/// the depth it happens; and the travel legs add up to the distance at
/// the ascent rates, within the 1 s of one rounding.
void _expectValidSchedule(
  List<DecoStep> steps, {
  required double start,
  required double lastStop,
  required int fast,
  required int slow,
  DiveGasMix? startGas,
  Set<double> extraHoldDepths = const <double>{},
}) {
  expect(steps, isNotEmpty);
  expect(steps.first.depthStartMeters, start);
  expect(steps.last.depthEndMeters, 0);
  var gas = startGas ?? steps.first.gas;
  var travelSec = 0;
  var exactSec = 0.0;
  for (var i = 0; i < steps.length; i++) {
    final s = steps[i];
    if (i > 0) {
      expect(s.depthStartMeters, steps[i - 1].depthEndMeters,
          reason: 'depth jumps between steps ${i - 1} and $i');
    }
    expect(s.depthEndMeters, lessThanOrEqualTo(s.depthStartMeters));
    if (s.gas != gas) {
      expect(s.isStop, isTrue,
          reason: 'gas changes to ${s.gas.oxygenPercent} % at '
              '${s.depthStartMeters} m without a hold');
      gas = s.gas;
    }
    if (s.isStop) {
      final d = s.depthStartMeters;
      final ok = (d % 3).abs() < 1e-9 ||
          d == lastStop ||
          d == start ||
          extraHoldDepths.contains(d);
      expect(ok, isTrue, reason: 'hold at $d m is off the ladder');
      expect(s.duration.inSeconds % 60, 0);
    } else {
      final dist = s.depthStartMeters - s.depthEndMeters;
      final asFast = dist / fast * 60;
      final asSlow = dist / slow * 60;
      final secs = s.duration.inSeconds;
      exactSec +=
          (secs - asFast).abs() <= (secs - asSlow).abs() ? asFast : asSlow;
      travelSec += secs;
    }
  }
  expect(travelSec, closeTo(exactSec, 1.0),
      reason: 'travel time does not match the distance at the set rates');
}

const _tx1845 =
    DiveGasMix(oxygenPercent: 18, heliumPercent: 45, isDiluent: false);
const _tx3245 =
    DiveGasMix(oxygenPercent: 32, heliumPercent: 45, isDiluent: false);
const _tx3166 =
    DiveGasMix(oxygenPercent: 31, heliumPercent: 66, isDiluent: false);

void main() {
  group('stop ladder and switch depths (#296, #299)', () {
    test('a fractional start keeps the stops on 3 m and the last stop', () {
      final t = _Tissues.surface()..load(_air, 45, 30 * 60);
      final steps = planDeco(
        initialN2Bar: t.n2,
        initialHeBar: t.he,
        triggerDepthMeters: 20.2,
        gases: const [_air],
        gfLow: 30,
        gfHigh: 85,
        ascentRateFastMPerMin: 9,
        ascentRateSlowMPerMin: 9,
      );
      final holds = steps.where((s) => s.isStop).toList();
      expect(holds.first.depthStartMeters, greaterThan(18),
          reason: 'the first stop is deeper than 18 m on these tissues');
      expect(holds.map((s) => s.depthStartMeters),
          containsAllInOrder([18.0, 15.0, 12.0, 9.0, 6.0, 3.0]));
      expect(holds.last.depthStartMeters, 3);
      _expectValidSchedule(steps, start: 20.2, lastStop: 3, fast: 9, slow: 9);
    });

    test('a last stop of 5 m holds at 5 m, not 6 -> 0', () {
      final t = _Tissues.surface()..load(_air, 45, 30 * 60);
      final steps = planDeco(
        initialN2Bar: t.n2,
        initialHeBar: t.he,
        triggerDepthMeters: 45,
        gases: const [_air],
        gfLow: 30,
        gfHigh: 85,
        ascentRateFastMPerMin: 9,
        ascentRateSlowMPerMin: 9,
        lastStopDepthMeters: 5,
      );
      final holds = steps.where((s) => s.isStop).toList();
      expect(holds.last.depthStartMeters, 5);
      expect(holds.map((s) => s.depthStartMeters), isNot(contains(3.0)));
      final leg =
          steps.singleWhere((s) => s.depthStartMeters == 6 && !s.isStop);
      expect(leg.depthEndMeters, 5);
      expect(leg.duration, const Duration(seconds: 7)); // 1 m at 9 m/min
      expect(steps.last.depthStartMeters, 5);
      expect(steps.last.duration, const Duration(seconds: 33)); // 40 s total
      _expectValidSchedule(steps, start: 45, lastStop: 5, fast: 9, slow: 9);
    });

    test('a 30.4 m start switches to EAN50 at 21 m, with its hold', () {
      for (final minutes in [0, 40]) {
        final t = _Tissues.surface()..load(_air, 30.4, minutes * 60.0);
        final steps = planDeco(
          initialN2Bar: t.n2,
          initialHeBar: t.he,
          triggerDepthMeters: 30.4,
          gases: const [_air, _ean50],
          gfLow: 30,
          gfHigh: 85,
          ascentRateFastMPerMin: 9,
          ascentRateSlowMPerMin: 9,
        );
        final firstEan50 = steps.firstWhere((s) => s.gas == _ean50);
        expect(firstEan50.isStop, isTrue, reason: '$minutes min');
        expect(firstEan50.depthStartMeters, 21, reason: '$minutes min');
        _expectValidSchedule(steps,
            start: 30.4, lastStop: 3, fast: 9, slow: 9, startGas: _air);
      }
    });

    test('the first ascent leg does not switch gas without a hold', () {
      // The plan ends at 18 m on air; EAN50 is carried for the ascent.
      final steps = planDeco(
        initialN2Bar: _airLoadedN2(18, 30),
        initialHeBar: _zeroHe(),
        triggerDepthMeters: 18,
        gases: const [_air, _ean50],
        startGas: _air,
        gfLow: 30,
        gfHigh: 85,
        ascentRateFastMPerMin: 9,
        ascentRateSlowMPerMin: 9,
      );
      expect(steps.first.isStop, isTrue);
      expect(steps.first.depthStartMeters, 18);
      expect(steps.first.gas, _ean50);
      expect(steps.first.duration, const Duration(minutes: 1));
      _expectValidSchedule(steps,
          start: 18, lastStop: 3, fast: 9, slow: 9, startGas: _air);
    });

    test('an explicit switch takes effect at its own depth', () {
      // A CCR plan from 30 m whose diluent change is set for 21 m: the
      // ascent stays on the first gas until 21 m.
      final t = _Tissues.surface()..load(_air, 30, 60 * 60);
      final steps = planDeco(
        initialN2Bar: t.n2,
        initialHeBar: t.he,
        triggerDepthMeters: 30,
        gases: const [_air, _ean50],
        startGas: _air,
        gasSwitches: const [(depthMeters: 21, gas: _ean50)],
        gfLow: 50,
        gfHigh: 95,
        ascentRateFastMPerMin: 9,
        ascentRateSlowMPerMin: 9,
      );
      expect(steps.where((s) => s.depthStartMeters > 21).map((s) => s.gas),
          everyElement(_air));
      final firstEan50 = steps.firstWhere((s) => s.gas == _ean50);
      expect(firstEan50.isStop, isTrue);
      expect(firstEan50.depthStartMeters, 21);
      _expectValidSchedule(steps,
          start: 30, lastStop: 3, fast: 9, slow: 9, startGas: _air);
    });

    test('a switch between two stops holds at its depth', () {
      final t = _Tissues.surface()..load(_air, 45, 30 * 60);
      final steps = planDeco(
        initialN2Bar: t.n2,
        initialHeBar: t.he,
        triggerDepthMeters: 45,
        gases: const [_air, _ean50],
        startGas: _air,
        gasSwitches: const [(depthMeters: 20, gas: _ean50)],
        gfLow: 30,
        gfHigh: 85,
        ascentRateFastMPerMin: 9,
        ascentRateSlowMPerMin: 9,
      );
      expect(steps.where((s) => s.isStop && s.depthStartMeters > 20),
          isNotEmpty,
          reason: 'the ladder starts above the switch on these tissues');
      final at20 =
          steps.singleWhere((s) => s.isStop && s.depthStartMeters == 20);
      expect(at20.gas, _ean50);
      expect(at20.gasSwitchOnly, isTrue);
      expect(at20.duration, const Duration(minutes: 1));
      _expectValidSchedule(steps,
          start: 45,
          lastStop: 3,
          fast: 9,
          slow: 9,
          startGas: _air,
          extraHoldDepths: {20});
    });

    test('an explicit switch shallower than the last stop still holds', () {
      final t = _Tissues.surface()..load(_air, 45, 30 * 60);
      final steps = planDeco(
        initialN2Bar: t.n2,
        initialHeBar: t.he,
        triggerDepthMeters: 45,
        gases: const [_air, _o2],
        startGas: _air,
        gasSwitches: const [(depthMeters: 4, gas: _o2)],
        gfLow: 30,
        gfHigh: 85,
        ascentRateFastMPerMin: 9,
        ascentRateSlowMPerMin: 9,
        lastStopDepthMeters: 6,
      );
      expect(decoRequired(steps), isTrue);
      final at4 = steps.singleWhere((s) => s.isStop && s.depthStartMeters == 4);
      expect(at4.gas, _o2);
      expect(at4.duration, const Duration(minutes: 1));
      expect(steps.where((s) => s.depthStartMeters >= 6).map((s) => s.gas),
          everyElement(_air));
      _expectValidSchedule(steps,
          start: 45,
          lastStop: 6,
          fast: 9,
          slow: 9,
          startGas: _air,
          extraHoldDepths: {4});
    });

    test('integer plans keep the invariants at every last stop', () {
      final cases = [
        (_Tissues.surface()..load(_air, 45, 30 * 60), 45.0),
        (_Tissues.surface()..load(_air, 40, 25 * 60), 40.0),
        (_Tissues.surface(), 24.0),
      ];
      for (final (t, start) in cases) {
        for (final last in [3.0, 5.0, 6.0]) {
          final steps = planDeco(
            initialN2Bar: t.n2,
            initialHeBar: t.he,
            triggerDepthMeters: start,
            gases: const [_air, _ean50, _o2],
            gfLow: 30,
            gfHigh: 85,
            ascentRateFastMPerMin: 9,
            ascentRateSlowMPerMin: 3,
            lastStopDepthMeters: last,
          );
          _expectValidSchedule(steps,
              start: start, lastStop: last, fast: 9, slow: 3, startGas: _air);
        }
      }
    });
  });

  group('gradientFactorAt (#295)', () {
    test('runs from GF Low at the first stop to GF High at the surface', () {
      double gf(double d) => gradientFactorAt(
          depthMeters: d, firstStopDepthMeters: 21, gfLow: 30, gfHigh: 85);
      expect(gf(21), closeTo(0.30, 1e-9));
      expect(gf(30), closeTo(0.30, 1e-9));
      expect(gf(6), closeTo(0.85 - 0.55 * 6 / 21, 1e-9)); // 69.3 %
      expect(gf(0), closeTo(0.85, 1e-9));
    });
  });


  group('stop clearance (#295 review)', () {
    test('the no-stop test credits no more ascent time than the plan', () {
      // 30.1 m x 15:20 on air: borderline at GF 85. If planDeco says no
      // stop, a direct ascent at 9 m/min must surface within GF 85.
      final t = _Tissues.surface()..load(_air, 30.1, 920);
      final steps = planDeco(
        initialN2Bar: t.n2,
        initialHeBar: t.he,
        triggerDepthMeters: 30.1,
        gases: const [_air],
        gfLow: 30,
        gfHigh: 85,
        ascentRateFastMPerMin: 9,
        ascentRateSlowMPerMin: 9,
      );
      if (steps.where((s) => s.isStop).isEmpty) {
        final direct = t.copy()..load(_air, 30.1 / 2, 30.1 / 9 * 60);
        expect(direct.ceiling(0.85), lessThanOrEqualTo(1e-6));
      }
    });

    test('a gas-switch hold that loads helium is cleared before leaving', () {
      final t = _Tissues.surface()
        ..load(_tx1845, 60, 40 * 60)
        ..load(_air, 54, 20 * 60);
      final steps = planDeco(
        initialN2Bar: t.n2,
        initialHeBar: t.he,
        triggerDepthMeters: 54,
        gases: const [_air, _tx3245],
        gfLow: 10,
        gfHigh: 95,
        ascentRateFastMPerMin: 9,
        ascentRateSlowMPerMin: 3,
      );
      expect(_worstArrivalExcess(t, steps, 10, 95), lessThanOrEqualTo(1e-6));
    });

    test('a leg whose ceiling rises in transit waits at the stop', () {
      final t = _Tissues.surface()..load(_air, 43, 34 * 60);
      final steps = planDeco(
        initialN2Bar: t.n2,
        initialHeBar: t.he,
        triggerDepthMeters: 43,
        gases: const [_air, _tx3166],
        gfLow: 11,
        gfHigh: 74,
        ascentRateFastMPerMin: 12,
        ascentRateSlowMPerMin: 9,
        lastStopDepthMeters: 6,
      );
      expect(_worstArrivalExcess(t, steps, 11, 74), lessThanOrEqualTo(1e-6));
    });
  });

  group('gasSwitchOnly on the stop ladder (#291)', () {
    test('marks only 1-minute switch holds deco did not need', () {
      final t = _Tissues.surface()..load(_air, 45, 30 * 60);
      final steps = planDeco(
        initialN2Bar: t.n2,
        initialHeBar: t.he,
        triggerDepthMeters: 45,
        gases: const [_air, _ean50, _o2],
        gfLow: 30,
        gfHigh: 85,
        ascentRateFastMPerMin: 9,
        ascentRateSlowMPerMin: 9,
        lastStopDepthMeters: 6,
      );
      expect(decoRequired(steps), isTrue);
      final stops = steps.where((s) => s.isStop).toList();
      for (final s in stops.where((s) => s.gasSwitchOnly)) {
        expect(s.duration, const Duration(minutes: 1));
        expect([21.0, 6.0], contains(s.depthStartMeters),
            reason: 'only the EAN50 and O₂ switch depths');
      }
      // The long O₂ stop at 6 m is a deco stop, not just a switch.
      final at6 = stops.singleWhere((s) => s.depthStartMeters == 6);
      expect(at6.gas, _o2);
      expect(at6.duration.inMinutes, greaterThan(1));
      expect(at6.gasSwitchOnly, isFalse);
    });

    test('a no-stop ascent is not a deco dive', () {
      final steps = planDeco(
        initialN2Bar: _surfaceN2(),
        initialHeBar: _zeroHe(),
        triggerDepthMeters: 24,
        gases: const [_air, _ean50],
        gfLow: 30,
        gfHigh: 85,
        ascentRateFastMPerMin: 9,
        ascentRateSlowMPerMin: 9,
      );
      expect(steps.where((s) => s.isStop), isNotEmpty);
      expect(decoRequired(steps), isFalse);
    });
  });

  group('unsolvable stop (#293)', () {
    test('a stop that never clears within the cap is flagged', () {
      // Nitrogen-loaded tissues, then heliox only: breathing it loads
      // helium faster than the nitrogen leaves, so 9 m never clears.
      const heliox = DiveGasMix(
          oxygenPercent: 21, heliumPercent: 79, isDiluent: false);
      final t = _Tissues.surface()
        ..load(_air, 18, 45 * 60)
        ..load(_ean50, 15, 60);
      final steps = planDeco(
        initialN2Bar: t.n2,
        initialHeBar: t.he,
        triggerDepthMeters: 9,
        gases: const [heliox],
        gfLow: 30,
        gfHigh: 85,
        ascentRateFastMPerMin: 9,
        ascentRateSlowMPerMin: 3,
        lastStopDepthMeters: 9,
      );
      expect(decoUnsolved(steps), isTrue);
      final capped = steps.singleWhere((s) => s.notCleared);
      expect(capped.depthStartMeters, 9);
      expect(capped.duration, const Duration(minutes: 600));
    });

    test('an ordinary deco plan is not flagged', () {
      final t = _Tissues.surface()..load(_air, 45, 30 * 60);
      final steps = planDeco(
        initialN2Bar: t.n2,
        initialHeBar: t.he,
        triggerDepthMeters: 45,
        gases: const [_air, _ean50, _o2],
        gfLow: 30,
        gfHigh: 85,
        ascentRateFastMPerMin: 9,
        ascentRateSlowMPerMin: 9,
      );
      expect(decoUnsolved(steps), isFalse);
    });
  });

  group('no-stop test (#295)', () {
    test('a dive that GF High clears on a direct ascent gets no stop', () {
      // 30 m x 12 min on air: the GF 30 ceiling is below the surface on the
      // way up, but GF 85 allows surfacing, as on a Shearwater NDL.
      final steps = planDeco(
        initialN2Bar: _airLoadedN2(30, 12),
        initialHeBar: _zeroHe(),
        triggerDepthMeters: 30,
        gases: const [_air],
        gfLow: 30,
        gfHigh: 85,
        ascentRateFastMPerMin: 9,
        ascentRateSlowMPerMin: 9,
      );
      expect(steps.where((s) => s.isStop), isEmpty);
    });

    test('a no-stop dive still ascends to the surface at the fast rate (#291)',
        () {
      final steps = planDeco(
        initialN2Bar: _surfaceN2(),
        initialHeBar: _zeroHe(),
        triggerDepthMeters: 18,
        gases: const [_air],
        gfLow: 30,
        gfHigh: 85,
        ascentRateFastMPerMin: 9,
        ascentRateSlowMPerMin: 3,
      );
      expect(steps.first.depthStartMeters, 18);
      expect(steps.last.depthEndMeters, 0);
      expect(steps.where((s) => s.isStop), isEmpty);
      final total =
          steps.fold<int>(0, (sum, s) => sum + s.duration.inSeconds);
      expect(total, closeTo(120, 2)); // 18 m at 9 m/min
    });

    test('a no-stop ascent still holds a minute at each gas switch (#291)',
        () {
      final steps = planDeco(
        initialN2Bar: _surfaceN2(),
        initialHeBar: _zeroHe(),
        triggerDepthMeters: 24,
        gases: const [_air, _ean50],
        gfLow: 30,
        gfHigh: 85,
        ascentRateFastMPerMin: 9,
        ascentRateSlowMPerMin: 9,
      );
      final holds = steps.where((s) => s.isStop).toList();
      expect(holds, hasLength(1));
      expect(holds.single.depthStartMeters, 21);
      expect(holds.single.gas, _ean50);
      expect(holds.single.gasSwitchOnly, isTrue);
      expect(steps.last.depthEndMeters, 0);
    });

    test('a dive past what GF High allows still gets stops', () {
      final steps = planDeco(
        initialN2Bar: _airLoadedN2(30, 40),
        initialHeBar: _zeroHe(),
        triggerDepthMeters: 30,
        gases: const [_air],
        gfLow: 30,
        gfHigh: 85,
        ascentRateFastMPerMin: 9,
        ascentRateSlowMPerMin: 9,
      );
      expect(steps.where((s) => s.isStop), isNotEmpty);
    });
  });

  group('planDeco', () {
    test('NDL dive returns no stops', () {
      final steps = planDeco(
        initialN2Bar: _surfaceN2(),
        initialHeBar: _zeroHe(),
        triggerDepthMeters: 20,
        gases: const [_air],
        gfLow: 50,
        gfHigh: 95,
        ascentRateFastMPerMin: 18,
        ascentRateSlowMPerMin: 9,
      );
      expect(steps.where((s) => s.isStop), isEmpty);
    });

    test('first stop depth lies on a 3m multiple', () {
      final steps = planDeco(
        initialN2Bar: _heavilyLoadedN2(),
        initialHeBar: _zeroHe(),
        triggerDepthMeters: 40,
        gases: const [_air, _ean50, _o2],
        gfLow: 50,
        gfHigh: 95,
        ascentRateFastMPerMin: 18,
        ascentRateSlowMPerMin: 9,
      );
      final stops = steps.where((s) => s.isStop).toList();
      expect(stops, isNotEmpty);
      for (final s in stops) {
        expect(s.depthStartMeters % 3, 0,
            reason: 'every stop must be at a 3m multiple');
      }
    });

    test('GF Low 20 produces a deeper first stop than GF Low 80', () {
      // Deep trigger + heavy load with a steep gradient between fast and
      // slow compartments. Wide GF spread (20 vs 80) so the first-stop
      // depth shifts by multiple 3 m increments — making the comparison
      // robust to ties at single boundaries.
      final n2 = List<double>.generate(
        16,
        (c) => c < 4
            ? 5.0 // fast comps near-saturated at 90 m
            : (c < 10 ? 4.5 : 3.8),
      );
      List<DecoStep> run(int gfLow) => planDeco(
            initialN2Bar: n2,
            initialHeBar: _zeroHe(),
            triggerDepthMeters: 90,
            gases: const [_air, _ean50, _o2],
            gfLow: gfLow,
            gfHigh: 85,
            ascentRateFastMPerMin: 18,
            ascentRateSlowMPerMin: 9,
          );
      // Use the deepest stop (always a deco stop here — well above the
      // EAN50 gas-switch hold at 21 m) to avoid confusion with the
      // gas-switch holds the planner now emits at the standard depths.
      double deepestStop(List<DecoStep> steps) => steps
          .where((s) => s.isStop)
          .map((s) => s.depthStartMeters)
          .fold<double>(0.0, (a, b) => b > a ? b : a);
      final deep = deepestStop(run(20));
      final shallow = deepestStop(run(80));
      expect(deep, greaterThan(shallow),
          reason: 'GF Low 20 should put the deepest stop deeper than GF Low '
              '80 (deep=$deep, shallow=$shallow)');
      // Sanity: both deeper than 21 m so we're past the EAN50 gas-switch
      // hold and looking at actual deco stops.
      expect(deep, greaterThan(21));
    });

    test('every stop depth is divisible by 3', () {
      final steps = planDeco(
        initialN2Bar: _heavilyLoadedN2(),
        initialHeBar: _zeroHe(),
        triggerDepthMeters: 45,
        gases: const [_air, _ean50, _o2],
        gfLow: 50,
        gfHigh: 95,
        ascentRateFastMPerMin: 18,
        ascentRateSlowMPerMin: 9,
      );
      for (final s in steps.where((s) => s.isStop)) {
        expect(s.depthStartMeters % 3, 0);
      }
    });

    test('heavier tissue loading produces longer total stop time', () {
      Duration totalStopTime(List<double> n2) {
        final steps = planDeco(
          initialN2Bar: n2,
          initialHeBar: _zeroHe(),
          triggerDepthMeters: 40,
          gases: const [_air, _ean50, _o2],
          gfLow: 50,
          gfHigh: 95,
          ascentRateFastMPerMin: 18,
          ascentRateSlowMPerMin: 9,
        );
        return steps.where((s) => s.isStop).fold(
              Duration.zero,
              (sum, s) => sum + s.duration,
            );
      }

      final heavy = List<double>.filled(16, 4.5);
      final lighter = List<double>.filled(16, 3.0);
      expect(totalStopTime(heavy), greaterThan(totalStopTime(lighter)));
    });

    test('every leg respects PPO2 ≤ 1.6 on the chosen gas', () {
      final steps = planDeco(
        initialN2Bar: _heavilyLoadedN2(),
        initialHeBar: _zeroHe(),
        triggerDepthMeters: 40,
        gases: const [_air, _ean50, _o2],
        gfLow: 50,
        gfHigh: 95,
        ascentRateFastMPerMin: 18,
        ascentRateSlowMPerMin: 9,
      );
      for (final s in steps) {
        final ambient = 1.013 + s.depthStartMeters / 10.0;
        final ppo2 = (s.gas.oxygenPercent / 100.0) * ambient;
        // Strict cap is 1.6 ata = 1.6 × 1.013 ≈ 1.621 bar absolute.
        // The standardSwitchDepth table puts O₂ at 6 m (a 3-m stop
        // boundary), where PPO₂ on 100 % O₂ is exactly 1.613 bar — that
        // 0.013 bar overage is the atmospheric-pressure contribution,
        // not a planner bug. Allow it.
        expect(ppo2, lessThanOrEqualTo(1.621 + 1e-6),
            reason: 'breathing ${s.gas.oxygenPercent}% at '
                '${s.depthStartMeters}m gives PPO2 $ppo2');
      }
    });

    test('plan terminates at the surface (final depthEnd == 0)', () {
      final steps = planDeco(
        initialN2Bar: _heavilyLoadedN2(),
        initialHeBar: _zeroHe(),
        triggerDepthMeters: 40,
        gases: const [_air, _ean50, _o2],
        gfLow: 50,
        gfHigh: 95,
        ascentRateFastMPerMin: 18,
        ascentRateSlowMPerMin: 9,
      );
      expect(steps, isNotEmpty);
      expect(steps.last.depthEndMeters, 0);
    });

    test(
        'gas-switch hold: emit a flat 1-min stop at the standard switch '
        'depth (21 m for EAN50, 6 m for O₂) on a deco ascent', () {
      // Loaded enough that Phase 1 produces a non-trivial first stop
      // depth — planDeco returns the empty list when no deco is needed
      // (NDL fast-path), so we can't observe gas-switch holds in that
      // case. Heavy load on the slow compartments forces a deco ladder.
      final steps = planDeco(
        initialN2Bar: List<double>.filled(16, 3.5),
        initialHeBar: _zeroHe(),
        triggerDepthMeters: 40,
        gases: const [_air, _ean50, _o2],
        gfLow: 50,
        gfHigh: 95,
        ascentRateFastMPerMin: 18,
        ascentRateSlowMPerMin: 9,
      );
      // A flat hold at exactly 21 m on EAN50 — could be a gas-switch
      // hold or a coinciding deco hold. Either way, EAN50 should be
      // the breathed gas at this depth.
      final at21 = steps.firstWhere(
        (s) =>
            s.isStop &&
            s.depthStartMeters == 21 &&
            s.gas.oxygenPercent == 50,
        orElse: () => throw StateError(
            'expected an EAN50 stop at 21 m in: '
            '${steps.where((s) => s.isStop).toList()}'),
      );
      expect(at21.duration.inSeconds, greaterThanOrEqualTo(60));
      // A flat hold at exactly 6 m on O₂.
      final at6 = steps.firstWhere(
        (s) =>
            s.isStop &&
            s.depthStartMeters == 6 &&
            s.gas.oxygenPercent == 100,
        orElse: () => throw StateError(
            'expected an O₂ stop at 6 m in: '
            '${steps.where((s) => s.isStop).toList()}'),
      );
      expect(at6.duration.inSeconds, greaterThanOrEqualTo(60));
    });
  });

  group('standardSwitchDepth', () {
    test('standard gases map to their canonical switch depths', () {
      expect(standardSwitchDepth(_o2), 6);
      expect(standardSwitchDepth(_ean50), 21);
      expect(
          standardSwitchDepth(const DiveGasMix(
              oxygenPercent: 35, heliumPercent: 25, isDiluent: false)),
          36);
      expect(
          standardSwitchDepth(const DiveGasMix(
              oxygenPercent: 21, heliumPercent: 35, isDiluent: true)),
          57);
      expect(
          standardSwitchDepth(const DiveGasMix(
              oxygenPercent: 18, heliumPercent: 45, isDiluent: true)),
          66);
      expect(
          standardSwitchDepth(const DiveGasMix(
              oxygenPercent: 15, heliumPercent: 55, isDiluent: true)),
          75);
    });

    test('non-standard mixes fall back to MOD-derived 3 m boundary', () {
      // 19 % O₂, no He → MOD@1.6 = (1.6/0.19 − 1) × 10 = 74.2 m → 72 m.
      expect(
          standardSwitchDepth(const DiveGasMix(
              oxygenPercent: 19, heliumPercent: 0, isDiluent: false)),
          72);
      // Heliox-style mix with 1 % O₂ would have MOD way past the 90 m
      // clamp; verify the clamp.
      expect(
          standardSwitchDepth(const DiveGasMix(
              oxygenPercent: 1, heliumPercent: 50, isDiluent: true)),
          90);
    });

    test('a MOD that lands exactly on a stop is not lost to floating-point '
        'noise (#450)', () {
      // At 1.4 bar these three divide out a hair below a whole stop.
      for (final (o2, depth) in [(14, 90.0), (20, 60.0), (56, 15.0)]) {
        expect(
            standardSwitchDepth(DiveGasMix(
                oxygenPercent: o2, heliumPercent: 20, isDiluent: false)),
            depth,
            reason: '$o2/20');
      }
    });
  });
}
