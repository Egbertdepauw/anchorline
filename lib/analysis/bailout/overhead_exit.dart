/// Overhead bailout: exit the way you came in (#417, spec
/// 2026-12-09-overhead-bailout-design.md, sections 2.4 to 2.6).
///
/// In a cave, mine or wreck penetration the diver can't go up, so a bailout
/// follows the route already dived, back out, at the depths of that route.
/// This file builds that route ([routeFromSamples] for a logged dive,
/// [routeFromPlan] for a plan) and walks it ([simulateOverheadExit]):
/// slowed rises, deco holds in the overhead, stage pickups, and then the
/// ordinary open-water ascent for the last part that only rises.
///
/// Pure Dart; no I/O.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;

import '../ambient_pressure.dart';
import '../deco/deco_planner.dart'
    show
        TravelPiece,
        ceilingMeters,
        gradientFactorAt,
        planDeco,
        standardSwitchDepth;
import '../deco/gas_pressures.dart' show inertPartialPressures;
import '../deco/ppo2_limits.dart'
    show
        belowFloor,
        hypoxicDepth,
        kDecoPpo2MaxDefault,
        ocGasMaxPpo2,
        ppo2SwitchDepth;
import '../deco/schreiner.dart' show advanceTissues;
import 'ascent_simulator.dart' show AscentPlan, AscentStop;
import 'bailout_result.dart' show StagePickup;

const double _eps = 1e-9;

/// A plan has no recorded surface pressure, so it uses the standard one.
double _ambientBar(double depthMeters) => ambientPressureBar(depthMeters,
    surfacePressureBar: kStandardAtmosphereBar);

/// A gas switch holds one minute on the new gas, as in the open-water
/// ascent.
const double _switchHoldSec = 60;

/// Hold limit per overhead hold, the same runaway cap as the open-water
/// planner (10 h).
const int _holdCapMinutes = 600;

/// Depth tolerance (m) when simplifying a logged profile into steps.
const double _simplifyToleranceMeters = 1.0;

/// Air, breathed on a surface gap (a dry room).
const DiveGasMix _air =
    DiveGasMix(oxygenPercent: 21, heliumPercent: 0, isDiluent: false);

// ---------------------------------------------------------------------------
// Route types
// ---------------------------------------------------------------------------

/// One step of an exit route: [seconds] to reach [endDepthMeters] from the
/// end of the step before (or from [OverheadRoute.startDepthMeters]).
class RouteStep {
  final double seconds;
  final double endDepthMeters;

  /// A surface gap (a dry room): depth 0, breathed on air, no cylinder gas.
  final bool isSurfaceGap;

  const RouteStep({
    required this.seconds,
    required this.endDepthMeters,
    this.isSurfaceGap = false,
  });
}

/// The way out: where it starts (the turn) and its steps, in the order the
/// diver swims them.
class OverheadRoute {
  final double startDepthMeters;
  final List<RouteStep> steps;

  const OverheadRoute({required this.startDepthMeters, required this.steps});

  /// Time of the route as dived or planned.
  Duration get duration => Duration(
      milliseconds: (steps.fold<double>(0, (s, st) => s + st.seconds) * 1000)
          .round());
}

class _Leg {
  final double from;
  final double to;
  final double secs;
  final bool gap;
  const _Leg(this.from, this.to, this.secs, this.gap);
  bool get rising => !gap && to < from - _eps;
}

OverheadRoute _reverse(List<_Leg> forward, double factor) {
  final steps = [
    for (final l in forward.reversed)
      RouteStep(
        seconds: l.secs * factor,
        endDepthMeters: l.from,
        isSurfaceGap: l.gap,
      ),
  ];
  return OverheadRoute(
    startDepthMeters: forward.isEmpty ? 0 : forward.last.to,
    steps: steps,
  );
}

/// The route out of a logged profile: samples 0 to [turnIndex], reversed.
/// Each step keeps the time it took on the way in. A sample at depth 0 with
/// a NaN setpoint is a surface gap of a merged dive (see
/// `merged_sample_builder.dart`); time next to it becomes a gap step. Runs
/// of samples are simplified to a polyline within 1 m of the logged depth,
/// so the route has a sane number of steps and keeps its shape. Surface
/// time before the descent and after the last ascent is dropped.
///
/// The legs into and out of a surface gap are ordinary dive legs that end or
/// start at 0 m; only the time between two gap samples is a gap step.
/// [keepDepths] are depths the simplification must not smooth over, so a
/// sample on the other side of one stays a vertex: pass the switch depths of
/// the stage gases, or a drop that is only just past a gas's depth is lost.
OverheadRoute routeFromSamples(
  Float32List depth,
  Float32List setpoint,
  int sampleIntervalMs,
  int turnIndex, {
  List<double> keepDepths = const [],
}) {
  if (depth.isEmpty || turnIndex <= 0) {
    return OverheadRoute(
        startDepthMeters: depth.isEmpty ? 0 : depth[0].toDouble(), steps: []);
  }
  final last = math.min(turnIndex, depth.length - 1);
  final dt = sampleIntervalMs / 1000.0;
  bool isGap(int i) =>
      depth[i] <= 0 && (i >= setpoint.length || setpoint[i].isNaN);

  final forward = <_Leg>[];
  var gapSecs = 0.0;
  int? runStart;

  void flushGap() {
    if (gapSecs > 0) forward.add(_Leg(0, 0, gapSecs, true));
    gapSecs = 0;
  }

  void flushRun(int endIdx) {
    final s = runStart;
    if (s == null) return;
    runStart = null;
    final keep = _simplify(depth, s, endIdx, keepDepths);
    for (var k = 1; k < keep.length; k++) {
      forward.add(_Leg(depth[keep[k - 1]].toDouble(), depth[keep[k]].toDouble(),
          (keep[k] - keep[k - 1]) * dt, false));
    }
  }

  for (var i = 0; i < last; i++) {
    final gapLeg = isGap(i) && isGap(i + 1);
    if (gapLeg) {
      flushRun(i);
      gapSecs += dt;
    } else {
      flushGap();
      runStart ??= i;
    }
  }
  flushGap();
  flushRun(last);

  bool surfaceFlat(_Leg l) => !l.gap && l.from <= 0.3 && l.to <= 0.3;
  while (forward.isNotEmpty && surfaceFlat(forward.first)) {
    forward.removeAt(0);
  }
  while (forward.isNotEmpty && surfaceFlat(forward.last)) {
    forward.removeLast();
  }
  final route = _reverse(forward, 1.0);
  return OverheadRoute(
    startDepthMeters: depth[last].toDouble(),
    steps: route.steps,
  );
}

/// Sample indexes from [a] to [b] inclusive that keep the depth within
/// [_simplifyToleranceMeters] (Ramer-Douglas-Peucker on depth over time).
List<int> _simplify(
    Float32List depth, int a, int b, List<double> keepDepths) {
  final keep = <int>{a, b};
  final stack = <(int, int)>[(a, b)];
  while (stack.isNotEmpty) {
    final (lo, hi) = stack.removeLast();
    if (hi - lo < 2) continue;
    var worst = 0.0;
    var at = -1;
    for (var i = lo + 1; i < hi; i++) {
      final t = (i - lo) / (hi - lo);
      final line = depth[lo] + (depth[hi] - depth[lo]) * t;
      var d = (depth[i] - line).abs();
      for (final m in keepDepths) {
        if ((depth[i] > m) != (line > m)) d += 1e6;
      }
      if (d > worst) {
        worst = d;
        at = i;
      }
    }
    if (at >= 0 && worst > _simplifyToleranceMeters) {
      keep.add(at);
      stack.add((lo, at));
      stack.add((at, hi));
    }
  }
  return keep.toList()..sort();
}

/// The route out of a plan: [wayIn] (the plan's legs from the surface to the
/// end of the last level, stops held between levels included) reversed,
/// every step's time times [exitTimeFactor] (0.5 to 2.0).
OverheadRoute routeFromPlan(List<AscentStop> wayIn, double exitTimeFactor) =>
    _reverse(
      [
        for (final l in wayIn)
          _Leg(l.depthStartMeters, l.depthEndMeters,
              l.duration.inMilliseconds / 1000.0, false),
      ],
      exitTimeFactor.clamp(0.5, 2.0).toDouble(),
    );

// ---------------------------------------------------------------------------
// The walk
// ---------------------------------------------------------------------------

/// What [simulateOverheadExit] returns: the exit as an [AscentPlan] and the
/// stage pickups of the gases it breathes.
class OverheadExitPlan {
  final AscentPlan plan;
  final List<StagePickup> pickups;
  const OverheadExitPlan({required this.plan, required this.pickups});
}

/// Walks [route] from its start (the turn) with the tissues given, then
/// plans the last rising part as an open-water ascent.
///
/// [availableGases] is bottom gas first, as for `planDeco`. A deco gas is
/// available from the point on the route after which the route never goes
/// deeper than its switch depth (the stage was dropped there on the way
/// in); a gas the route never exceeded is available from the start. No gas
/// is breathed before it is available.
///
/// A step that rises faster than the ascent rate is slowed to it. The rate
/// is the fast one until the first hold and the slow one after, as in the
/// open-water ascent. Before a step to shallower water the GF ceiling must
/// allow it, or the diver holds where they are; GF Low applies at the first
/// hold and deeper, rising to GF High at the surface, as for the open-water
/// stops. Before the first hold the test is GF High (no stop needed), and
/// the first hold depth anchors the GF line.
OverheadExitPlan simulateOverheadExit({
  required OverheadRoute route,
  required List<double> initialN2Bar,
  required List<double> initialHeBar,
  required List<DiveGasMix> availableGases,
  required int gfLow,
  required int gfHigh,
  required int ascentRateFast,
  required int ascentRateSlow,
  required int sacBottom,
  required int sacDeco,
  double decoPpo2Max = kDecoPpo2MaxDefault,
  double bottomPpo2Max = kDecoPpo2MaxDefault,
  Set<DiveGasMix> bottomLimitedGases = const {},
}) {
  assert(initialN2Bar.length == 16 && initialHeBar.length == 16);
  assert(availableGases.isNotEmpty);
  final gases = availableGases;
  final bottomGas = gases.first;
  final n2 = List<double>.from(initialN2Bar);
  final he = List<double>.from(initialHeBar);

  // Legs of the route, then cut where a deco gas becomes available.
  final raw = <_Leg>[];
  var at = route.startDepthMeters;
  for (final s in route.steps) {
    raw.add(_Leg(s.isSurfaceGap ? 0 : at, s.isSurfaceGap ? 0 : s.endDepthMeters,
        s.seconds, s.isSurfaceGap));
    at = s.isSurfaceGap ? 0 : s.endDepthMeters;
  }

  double switchDepthOf(DiveGasMix g) => math.min(
      standardSwitchDepth(g),
      ppo2SwitchDepth(
          g,
          ocGasMaxPpo2(g,
              bottomGas: bottomGas,
              bottomPpo2Max: bottomPpo2Max,
              decoPpo2Max: decoPpo2Max,
              bottomLimitedGases: bottomLimitedGases)));

  // Per deco gas: the leg and depth it is picked up at. The last leg that
  // goes deeper than the gas's depth is where the stage was dropped; the
  // exit crosses that depth on the way up, inside that leg.
  final cutsByLeg = <int, Set<double>>{};
  final pickupAt = <DiveGasMix, (int, double?)>{}; // (leg, cut depth)
  for (final g in gases.skip(1)) {
    final m = switchDepthOf(g);
    if (m <= 0) continue; // never chosen on an ascent
    var j = -1;
    for (var i = raw.length - 1; i >= 0; i--) {
      if (!raw[i].gap && math.max(raw[i].from, raw[i].to) > m + _eps) {
        j = i;
        break;
      }
    }
    if (j < 0) {
      pickupAt[g] = (0, null);
    } else if (raw[j].to < m - _eps && raw[j].from > m + _eps) {
      (cutsByLeg[j] ??= {}).add(m);
      pickupAt[g] = (j, m);
    } else {
      pickupAt[g] = (j + 1, null); // deeper at the end: after this leg
    }
  }

  final legs = <_Leg>[];
  final firstPieceOfLeg = <int>[]; // raw leg index -> piece index
  final pieceAtCut = <(int, double), int>{};
  for (var i = 0; i < raw.length; i++) {
    firstPieceOfLeg.add(legs.length);
    final l = raw[i];
    final cuts = (cutsByLeg[i] ?? {}).toList()..sort((a, b) => b.compareTo(a));
    var from = l.from;
    for (final c in cuts) {
      legs.add(_Leg(from, c, l.secs * (from - c) / (l.from - l.to), false));
      pieceAtCut[(i, c)] = legs.length;
      from = c;
    }
    legs.add(_Leg(
        from,
        l.to,
        cuts.isEmpty ? l.secs : l.secs * (from - l.to) / (l.from - l.to),
        l.gap));
  }
  firstPieceOfLeg.add(legs.length);
  final pickupPiece = <DiveGasMix, int>{
    for (final e in pickupAt.entries)
      e.key: e.value.$2 != null
          ? pieceAtCut[(e.value.$1, e.value.$2!)]!
          : firstPieceOfLeg[e.value.$1],
  };

  // The final rising part: the trailing legs that only rise.
  var suffix = legs.length;
  // A zero-length, zero-time leg doesn't break it.
  while (suffix > 0 &&
      (legs[suffix - 1].rising ||
          (!legs[suffix - 1].gap &&
              legs[suffix - 1].secs <= _eps &&
              (legs[suffix - 1].to - legs[suffix - 1].from).abs() <= _eps))) {
    suffix--;
  }

  // State of the walk.
  final stops = <AscentStop>[];
  final volumeByGas = <DiveGasMix, double>{};
  var clock = 0.0;
  var depth = route.startDepthMeters;
  var gas = bottomGas;
  var inDeco = false;
  var held = false;
  double? anchor;
  double? unsolved;
  final available = <DiveGasMix>{bottomGas};
  final pickups = <StagePickup>[];

  // Switch depth and floor test as the open-water ascent applies them.
  DiveGasMix pick(double from, double to) {
    final deep = math.max(from, to);
    final shallow = math.min(from, to);
    DiveGasMix? best;
    for (final g in available) {
      if (g.oxygenPercent <= 0 || switchDepthOf(g) < deep - _eps) continue;
      if (belowFloor(g, shallow)) continue;
      if (best == null || g.oxygenPercent > best.oxygenPercent) best = g;
    }
    return best ?? bottomGas;
  }

  void advance(List<double> pn2, List<double> phe, DiveGasMix g,
      double ambient, double secs) {
    final (paN2, paHe) = inertPartialPressures(
        ambientBar: ambient, mix: g, setpointBar: 0.0);
    advanceTissues(
      pN2: pn2,
      pHe: phe,
      inertN2Bar: paN2,
      inertHeBar: paHe,
      intervalSeconds: secs,
    );
  }

  // Tissues over a leg from [from] to [to]. A long slope is loaded a minute
  // at a time: its average depth would read low at the end of a descent and
  // high at the end of a rise.
  void travel(List<double> pn2, List<double> phe, DiveGasMix g, double from,
      double to, double secs) {
    final parts =
        (to - from).abs() < _eps ? 1 : math.max(1, (secs / 60).ceil());
    for (var i = 0; i < parts; i++) {
      final mid = from + (to - from) * (i + 0.5) / parts;
      advance(pn2, phe, g, _ambientBar(mid), secs / parts);
    }
  }

  void record(double from, double to, double secs, DiveGasMix g) {
    final avg = _ambientBar((from + to) / 2.0);
    final litres = (inDeco ? sacDeco : sacBottom) * avg * secs / 60.0;
    stops.add(AscentStop(
      depthStartMeters: from,
      depthEndMeters: to,
      duration: Duration(milliseconds: (secs * 1000).round()),
      gas: g,
      volumeLitresConsumed: litres,
      inOverhead: true,
    ));
    volumeByGas[g] = (volumeByGas[g] ?? 0.0) + litres;
    clock += secs;
  }

  // Adds [secs] to the flat hold just recorded, or starts one.
  void recordHold(double d, double secs, DiveGasMix g) {
    final avg = _ambientBar(d);
    final litres = (inDeco ? sacDeco : sacBottom) * avg * secs / 60.0;
    final prev = stops.isEmpty ? null : stops.last;
    if (prev != null &&
        prev.inOverhead &&
        prev.depthStartMeters == d &&
        prev.depthEndMeters == d &&
        prev.gas == g &&
        !prev.isSurfaceGap) {
      stops[stops.length - 1] = AscentStop(
        depthStartMeters: d,
        depthEndMeters: d,
        duration: prev.duration + Duration(seconds: secs.round()),
        gas: g,
        volumeLitresConsumed: prev.volumeLitresConsumed + litres,
        inOverhead: true,
      );
      volumeByGas[g] = (volumeByGas[g] ?? 0.0) + litres;
      clock += secs;
      return;
    }
    record(d, d, secs, g);
  }

  double gfAt(double d) => anchor == null
      ? gfHigh / 100.0
      : gradientFactorAt(
          depthMeters: d,
          firstStopDepthMeters: anchor!,
          gfLow: gfLow,
          gfHigh: gfHigh);

  // Whether the diver may go from [from] up to [to] with tissues [pn2] and
  // [phe]: the ceiling allows it now and on arrival (tissues still load on
  // the way up).
  bool clearsWith(List<double> pn2, List<double> phe, double from, double to,
      DiveGasMix g, double secs,
      {double? gf}) {
    gf ??= gfAt(to);
    if (ceilingMeters(pN2: pn2, pHe: phe, gfFraction: gf) > to + 1e-6) {
      return false;
    }
    final t2 = List<double>.from(pn2);
    final th = List<double>.from(phe);
    travel(t2, th, g, from, to, secs);
    return ceilingMeters(pN2: t2, pHe: th, gfFraction: gf) <= to + 1e-6;
  }

  void move(double from, double to, double secs) {
    final g = pick(from, to);
    if (g != gas) {
      gas = g;
      if (g != bottomGas) inDeco = true;
      advance(n2, he, g, _ambientBar(from), _switchHoldSec);
      record(from, from, _switchHoldSec, g);
    }
    final rising = to < from - _eps;
    // A rise is never faster than the ascent rate: the fast one until the
    // first hold, the slow one after, as in the open-water ascent.
    if (rising) {
      final rate = (held ? ascentRateSlow : ascentRateFast).toDouble();
      secs = math.max(secs, (from - to) / rate * 60);
    }
    if (rising && !clearsWith(n2, he, from, to, g, secs)) {
      // A passage that slopes up can be stopped anywhere along it: walk up
      // to the shallowest whole metre the ceiling allows, hold there until
      // it allows the end of the step, then do the rest of the step. Holding
      // at the bottom of a long rise would burn gas at depth. The first
      // hold is placed as the open-water planner places its first stop: by
      // GF Low. Holds after it follow the GF line from that first one.
      final span = from - to;
      final scratchN2 = List<double>.from(n2);
      final scratchHe = List<double>.from(he);
      var h = from;
      while (h > to + _eps) {
        final next = math.max(to, (h - _eps).ceil() - 1.0);
        final part = secs * (h - next) / span;
        final gf = anchor == null ? gfLow / 100.0 : gfAt(next);
        if (!clearsWith(scratchN2, scratchHe, h, next, g, part, gf: gf)) break;
        travel(scratchN2, scratchHe, g, h, next, part);
        h = next;
      }
      if (h < from - _eps) {
        final part = secs * (from - h) / span;
        travel(n2, he, g, from, h, part);
        record(from, h, part, g);
        secs -= part;
      }
      if (h > to + _eps) {
        anchor ??= h;
        held = true;
        var mins = 0;
        while (mins < _holdCapMinutes && !clearsWith(n2, he, h, to, g, secs)) {
          advance(n2, he, g, _ambientBar(h), 60);
          recordHold(h, 60, g);
          mins++;
        }
        if (mins >= _holdCapMinutes && !clearsWith(n2, he, h, to, g, secs)) {
          unsolved ??= h;
        }
        // The rest of the leg is after the first stop: the slow rate.
        secs = math.max(secs, (h - to) / ascentRateSlow * 60);
      }
      from = h;
    }
    travel(n2, he, g, from, to, secs);
    record(from, to, secs, g);
    depth = to;
  }

  for (var i = 0; i < suffix; i++) {
    for (final e in pickupPiece.entries) {
      if (e.value == i && available.add(e.key)) {
        pickups.add(StagePickup(
            gas: e.key, depthMeters: legs[i].from, minutesIntoExit: clock / 60));
      }
    }
    final l = legs[i];
    if (l.gap) {
      advance(n2, he, _air, kStandardAtmosphereBar, l.secs);
      stops.add(AscentStop(
        depthStartMeters: 0,
        depthEndMeters: 0,
        duration: Duration(milliseconds: (l.secs * 1000).round()),
        gas: _air,
        volumeLitresConsumed: 0,
        inOverhead: true,
        isSurfaceGap: true,
      ));
      clock += l.secs;
      depth = 0;
      continue;
    }
    final from = depth;
    final secs = l.secs;
    // Cut at the depths where an available gas starts or stops being
    // breathable, so a switch happens where it should.
    final cuts = <double>{
      for (final g in available) ...[switchDepthOf(g), hypoxicDepth(g)],
    }.where((d) => d > math.min(from, l.to) + _eps && d < math.max(from, l.to) - _eps).toList()
      ..sort((a, b) => from >= l.to ? b.compareTo(a) : a.compareTo(b));
    var pos = from;
    for (final c in [...cuts, l.to]) {
      final span = (from - l.to).abs();
      final part = span < _eps ? secs : secs * (pos - c).abs() / span;
      move(pos, c, part);
      pos = c;
    }
  }

  // Final rising part: today's open-water ascent from its deepest point.
  // Every stage is picked up by the end of the route, so all gases count;
  // the ascent switches to each at its own switch depth.
  // It keeps the route's own pace over the same depths: a passage that
  // slopes up all the way out is part of it too (#426), and its gas and
  // tissue loading count at the depths of that passage (#433).
  List<TravelPiece> finalPieces(double from, double to) {
    final out = <TravelPiece>[];
    var at = from;
    for (final l in legs.skip(suffix)) {
      final span = l.from - l.to;
      if (span <= _eps) continue;
      final a = math.min(at, l.from);
      final b = math.max(to, l.to);
      if (a - b <= _eps) continue;
      // Depths the route doesn't cover go at the ascent rate.
      if (at - a > _eps) out.add((fromMeters: at, toMeters: a, seconds: 0));
      out.add((fromMeters: a, toMeters: b, seconds: l.secs * (a - b) / span));
      at = b;
    }
    if (at - to > _eps || out.isEmpty) {
      out.add((fromMeters: at, toMeters: to, seconds: 0));
    }
    return out;
  }

  final finalClock = clock;
  AscentPlan? tail;
  if (depth > 0.5) {
    // A stage picked up inside this part is usable from its pickup depth up.
    final maxDepthOf = <DiveGasMix, double>{
      for (final e in pickupPiece.entries)
        if (e.value >= suffix)
          e.key: legs.isEmpty || e.value >= legs.length
              ? depth
              : legs[e.value].from,
    };
    final steps = planDeco(
      initialN2Bar: n2,
      initialHeBar: he,
      triggerDepthMeters: depth,
      gases: gases,
      gfLow: gfLow,
      gfHigh: gfHigh,
      ascentRateFastMPerMin: ascentRateFast,
      ascentRateSlowMPerMin: ascentRateSlow,
      decoPpo2MaxBar: decoPpo2Max,
      bottomPpo2MaxBar: bottomPpo2Max,
      bottomLimitedGases: bottomLimitedGases,
      gasMaxDepthMeters: maxDepthOf,
      travelPieces: finalPieces,
    );
    final tailStops = <AscentStop>[];
    var total = Duration.zero;
    for (final s in steps) {
      if (s.isStop || s.gas != bottomGas) inDeco = true;
      final avg = _ambientBar((s.depthStartMeters + s.depthEndMeters) / 2.0);
      final litres = (inDeco ? sacDeco : sacBottom) *
          avg *
          s.duration.inMilliseconds /
          60000.0;
      tailStops.add(AscentStop(
        depthStartMeters: s.depthStartMeters,
        depthEndMeters: s.depthEndMeters,
        duration: s.duration,
        gas: s.gas,
        volumeLitresConsumed: litres,
      ));
      volumeByGas[s.gas] = (volumeByGas[s.gas] ?? 0.0) + litres;
      total += s.duration;
    }
    final bad = steps.where((s) => s.notCleared);
    tail = AscentPlan(
      stops: tailStops,
      totalTime: total,
      volumeByGas: const {},
      unsolvedStopDepthMeters: bad.isEmpty ? null : bad.first.depthStartMeters,
    );
    stops.addAll(tailStops);
  }

  // Pickups inside the final part: the time the ascent reaches the depth.
  for (final e in pickupPiece.entries) {
    if (e.value < suffix) continue;
    final d = legs.isEmpty || e.value >= legs.length
        ? depth
        : legs[e.value].from;
    var t = finalClock;
    for (final s in tail?.stops ?? const <AscentStop>[]) {
      final dur = s.duration.inMilliseconds / 1000.0;
      if (s.depthEndMeters <= d + _eps) {
        final span = s.depthStartMeters - s.depthEndMeters;
        if (span > _eps && s.depthStartMeters > d) {
          t += dur * (s.depthStartMeters - d) / span;
        }
        break;
      }
      t += dur;
    }
    pickups.add(StagePickup(gas: e.key, depthMeters: d, minutesIntoExit: t / 60));
  }
  pickups.sort((a, b) => a.minutesIntoExit.compareTo(b.minutesIntoExit));

  var totalTime = Duration.zero;
  for (final s in stops) {
    totalTime += s.duration;
  }
  final unsolvedDepth = unsolved ?? tail?.unsolvedStopDepthMeters;
  return OverheadExitPlan(
    plan: AscentPlan(
      stops: stops,
      totalTime: totalTime,
      volumeByGas: volumeByGas,
      unsolvedStopDepthMeters: unsolvedDepth,
    ),
    pickups: [
      for (final p in pickups)
        if ((volumeByGas[p.gas] ?? 0) > 0) p,
    ],
  );
}
