import 'package:ccrlogger/analysis/bailout/bailout_planner.dart';
import 'package:ccrlogger/analysis/bailout/bailout_result.dart';
import 'package:ccrlogger/analysis/bailout/overhead_exit.dart'
    show OverheadRoute, RouteStep;
import 'package:ccrlogger/analysis/bailout/tank_recommender.dart'
    show TankSpec, kAl40, kAl80, kTank12L300, kTank68L300;
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;
import 'package:flutter_test/flutter_test.dart';

// ---------------------------------------------------------------------------
// Shared fixtures
// ---------------------------------------------------------------------------

/// Minimal 16-compartment tissue state: air-saturated at surface.
/// N2 ≈ 0.75 bar (surface), He = 0 bar.
List<double> get _surfaceN2 => List.filled(16, 0.75);
List<double> get _surfaceHe => List.filled(16, 0.0);

/// A lightly loaded tissue state that produces a non-trivial but short deco
/// plan from 30 m.  Compartments are bumped up slightly from surface values
/// to guarantee at least one stop.
List<double> get _loadedN2 => List.generate(16, (i) => i < 4 ? 1.1 : 0.75);

/// Heavily-loaded tissue state representing a real tech bailout from
/// 80–145 m after ~30 min of bottom time. Forces multi-stop deco so
/// deco-gas consumption is non-trivial (above the planner's "useful
/// stage" threshold of 200 L). Surface tissues with deep depth give a
/// "blink-and-bailout" plan with trivial deco gas use, which the trivial-
/// gas filter correctly drops — useful behaviour but not what these
/// depth-driven tests are pinning.
List<double> get _techLoadedN2 =>
    List.generate(16, (i) => i < 8 ? 2.6 : 1.6);
List<double> get _techLoadedHe =>
    List.generate(16, (i) => i < 8 ? 0.7 : 0.3);

const _ean32 = DiveGasMix(oxygenPercent: 32, heliumPercent: 0, isDiluent: false);
const _ean50 = DiveGasMix(oxygenPercent: 50, heliumPercent: 0, isDiluent: false);
const _o2 = DiveGasMix(oxygenPercent: 100, heliumPercent: 0, isDiluent: false);
const _air = DiveGasMix(oxygenPercent: 21, heliumPercent: 0, isDiluent: false);

const _defaultTanks = [kAl40, kAl80, kTank68L300, kTank12L300];

BailoutResult _plan({
  double maxDepth = 30.0,
  DiveGasMix? recordedDiluent,
  List<double>? n2,
  List<double>? he,
  List<DiveGasMix> userTanks = const [],
  Map<DiveGasMix, double> userVolumes = const {},
  bool bailoutCapableDiluent = false,
  List<TankSpec> availableTanks = _defaultTanks,
  int sacBottom = 20,
  int sacDeco = 15,
  double decoPpo2Max = 1.6,
  double? bottomPpo2Max,
  double? triggerDepth,
  OverheadRoute? route,
}) =>
    planBailout(
      maxDepthMeters: maxDepth,
      recordedDiluent: recordedDiluent,
      tissueN2Bar: n2 ?? _surfaceN2,
      tissueHeBar: he ?? _surfaceHe,
      userBailoutTanks: userTanks,
      userTankVolumesL: userVolumes,
      bailoutCapableDiluent: bailoutCapableDiluent,
      gfLow: 30,
      gfHigh: 80,
      sacBottom: sacBottom,
      sacDeco: sacDeco,
      ascentRateFast: 18,
      ascentRateSlow: 9,
      availableTanks: availableTanks,
      decoPpo2Max: decoPpo2Max,
      bottomPpo2Max: bottomPpo2Max,
      triggerDepthMeters: triggerDepth,
      route: route,
    );

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

void main() {
  group('planBailout — Scenario A (user-defined tanks)', () {
    test('sufficient: every gas has ample volume', () {
      // Give very generous volumes so nothing can be short.
      final result = _plan(
        maxDepth: 25.0,
        userTanks: [_air, _ean50],
        userVolumes: {_air: 2000.0, _ean50: 2000.0},
        n2: _surfaceN2,
      );

      expect(result.scenario, BailoutScenario.tanksDefined);
      expect(result.verdict, BailoutVerdict.sufficient);
      // perGas must cover at least the gases returned by the simulator.
      expect(result.perGas, isNotEmpty);
      // Every used gas must have an availableL value.
      for (final usage in result.perGas.values) {
        expect(usage.availableL, isNotNull);
        expect(usage.recommendedTank, isNull);
      }
      // Verdict details: one line per gas entry, plus a leading
      // bottom-mix PPO2 / ρ summary line.
      expect(result.verdictDetails.length, equals(result.perGas.length + 1));
    });

    test('partialShortfall: one gas is short, another is fine', () {
      // EAN 50 gets generous volume; Air gets 0 L (the bottom mix will need
      // some volume, so this forces a shortfall on Air).
      final result = _plan(
        maxDepth: 25.0,
        userTanks: [_air, _ean50],
        userVolumes: {
          _air: 10.0,  // deliberately very small — below any real requirement
          _ean50: 2000.0,
        },
        n2: _loadedN2,
      );

      expect(result.scenario, BailoutScenario.tanksDefined);
      // The plan consumed some Air. 10 L is almost certainly not enough.
      // We expect either partialShortfall or insufficient depending on whether
      // EAN 50 is actually used. At minimum the verdict must NOT be sufficient.
      expect(
        result.verdict,
        anyOf(BailoutVerdict.partialShortfall, BailoutVerdict.insufficient),
      );
      expect(result.stops, isNotEmpty);
    });

    test('structure: stops list + totalTime are populated', () {
      final result = _plan(
        maxDepth: 30.0,
        userTanks: [_air, _ean32, _ean50, _o2],
        userVolumes: {
          _air: 3000.0,
          _ean32: 500.0,
          _ean50: 500.0,
          _o2: 200.0,
        },
        n2: _loadedN2,
      );

      expect(result.stops, isNotEmpty);
      expect(result.totalTime.inSeconds, greaterThan(0));
      // Number of perGas entries must be ≥ 1 (at least the bottom mix was used).
      expect(result.perGas.length, greaterThanOrEqualTo(1));
    });

    test(
        'bailout-capable diluent drops EAN 32: a 67 m dive bails out on TMX + EAN50 + O2 '
        'only, not EAN 32', () {
      const dil18_45 = DiveGasMix(
        oxygenPercent: 18,
        heliumPercent: 45,
        isDiluent: true,
      );
      final result = _plan(
        maxDepth: 67.0,
        recordedDiluent: dil18_45,
        bailoutCapableDiluent: true,
      );
      final gasesUsed = result.perGas.keys.toSet();
      expect(
        gasesUsed.any((g) => g.oxygenPercent == 32 && g.heliumPercent == 0),
        isFalse,
        reason: 'standard-gas bailout never carries EAN 32',
      );
    });

    test(
        'bailout-capable diluent: shallow dive (≤ 21 m) → only the bottom mix is in the '
        'gas list (no deco gases)', () {
      const dil21 = DiveGasMix(
        oxygenPercent: 21,
        heliumPercent: 0,
        isDiluent: true,
      );
      final result = _plan(
        maxDepth: 20.0,
        recordedDiluent: dil21,
        bailoutCapableDiluent: true,
      );
      // No EAN 50 or O2 in any used gas.
      for (final gas in result.perGas.keys) {
        expect(gas.oxygenPercent, lessThanOrEqualTo(21),
            reason:
                'shallow bailout (≤21 m) should not pick up EAN50 / O2');
      }
    });

    test(
        'bailout-capable diluent: 50 m dive → 2 stages (bottom + EAN50, no O2)', () {
      const dil21_35 = DiveGasMix(
        oxygenPercent: 21,
        heliumPercent: 35,
        isDiluent: true,
      );
      final result = _plan(
        maxDepth: 50.0,
        recordedDiluent: dil21_35,
        bailoutCapableDiluent: true,
      );
      final hasO2 = result.perGas.keys
          .any((g) => g.oxygenPercent == 100 && g.heliumPercent == 0);
      expect(hasO2, isFalse,
          reason:
              'bailout under 65 m should not need an O₂ deco stage');
    });

    test(
        'Scenario A with only deco gases at 51 m → planner injects a bottom '
        'mix so the first leg is not breathed on EAN 50', () {
      // User defined ONLY deco cylinders (50/100). At 51 m none of them are
      // safe (PPO2 > 1.6). The planner must prepend a resolved bottom mix
      // so the first ascent leg isn't pure-CNS-hit territory.
      const dil18_45 = DiveGasMix(
        oxygenPercent: 18,
        heliumPercent: 45,
        isDiluent: true,
      );
      final result = _plan(
        maxDepth: 51.0,
        recordedDiluent: dil18_45,
        userTanks: const [_ean50, _o2],
        userVolumes: {_ean50: 1800.0, _o2: 1800.0},
        bailoutCapableDiluent: true,
      );
      expect(result.stops, isNotEmpty);
      final firstGas = result.stops.first.gas;
      const ambient51m = 1.013 + 5.1;
      final firstGasPpo2 = (firstGas.oxygenPercent / 100.0) * ambient51m;
      // With the flag on, Scenario A gates the bottom gas at 1.4 (#305).
      expect(firstGasPpo2, lessThanOrEqualTo(1.4),
          reason:
              'planner must prepend a depth-safe bottom mix when user tanks are deco-only');
    });
  });

  // #274: the volume map is keyed by mix. A caller that builds the tank
  // list and the volume map from separate DiveGasMix instances must
  // still find the volume.
  test('Scenario A finds the tank volume through a different instance '
      'of the same mix', () {
    DiveGasMix air() =>
        DiveGasMix(oxygenPercent: 21, heliumPercent: 0, isDiluent: false);
    final tank = air();
    final volumeKey = air();
    expect(identical(tank, volumeKey), isFalse);
    final result = _plan(
      maxDepth: 25.0,
      userTanks: [tank],
      userVolumes: {volumeKey: 2000.0},
      n2: _loadedN2,
    );
    expect(result.perGas, hasLength(1));
    expect(result.perGas.values.single.availableL, 2000.0);
    expect(result.verdict, BailoutVerdict.sufficient);
  });

  group('planBailout — Scenario B (standard gases / catalogue)', () {
    test('reserve 30 raises every recommended fill by 30 bar (#298)', () {
      final none = _plan(maxDepth: 20.0);
      final reserve = planBailout(
        maxDepthMeters: 20.0,
        recordedDiluent: null,
        tissueN2Bar: _surfaceN2,
        tissueHeBar: _surfaceHe,
        userBailoutTanks: const [],
        userTankVolumesL: const {},
        bailoutCapableDiluent: false,
        gfLow: 30,
        gfHigh: 80,
        sacBottom: 20,
        sacDeco: 15,
        ascentRateFast: 18,
        ascentRateSlow: 9,
        availableTanks: _defaultTanks,
        reserveBar: 30,
      );
      expect(reserve.perGas.keys, none.perGas.keys);
      var compared = 0;
      for (final g in none.perGas.keys) {
        final a = none.perGas[g]!.recommendedTank!;
        final b = reserve.perGas[g]!.recommendedTank!;
        // Never over the tank's rating.
        expect(
            b.minFillPressureBar, lessThanOrEqualTo(b.tank.ratedPressureBar));
        if (b.tank == a.tank && b.count == a.count) {
          expect(b.minFillPressureBar, a.minFillPressureBar + 30);
          compared++;
        } else {
          expect(b.tank.waterCapacityL,
              greaterThanOrEqualTo(a.tank.waterCapacityL));
        }
      }
      expect(compared, greaterThan(0));
    });

    test('returns tank recommendations for all used gases', () {
      final result = _plan(
        maxDepth: 30.0,
        n2: _surfaceN2,
        // No user tanks → Scenario B
      );

      expect(result.scenario, BailoutScenario.standardGases);
      expect(result.perGas, isNotEmpty);
      // In Scenario B availableL must be null; recommendedTank may be non-null.
      for (final usage in result.perGas.values) {
        expect(usage.availableL, isNull);
      }
      // At least the bottom-mix gas must appear.
      expect(result.stops, isNotEmpty);
      expect(result.totalTime.inSeconds, greaterThan(0));
    });

    test('verdict is sufficient when catalogue covers all volumes', () {
      // At 20 m with surface tissues the required volumes are modest — the
      // default catalogue (AL40 → AL80 → 6.8L → 12L) should cover them.
      final result = _plan(
        maxDepth: 20.0,
        n2: _surfaceN2,
      );

      expect(result.scenario, BailoutScenario.standardGases);
      expect(result.verdict, BailoutVerdict.sufficient);
      // Every used gas must have a recommendation.
      for (final entry in result.perGas.entries) {
        if (entry.value.requiredL > 0) {
          expect(
            entry.value.recommendedTank,
            isNotNull,
            reason: 'No recommendation for ${entry.key}',
          );
        }
      }
      // Verdict details: one line per perGas entry, plus a leading
      // bottom-mix PPO2 / ρ summary line.
      expect(result.verdictDetails.length, equals(result.perGas.length + 1));
    });

    test('insufficient when no tank in catalogue can cover extreme volume', () {
      // Very deep dive with heavily loaded tissues → huge gas requirement.
      // Pass an empty availableTanks list so recommend() always returns null.
      final result = planBailout(
        maxDepthMeters: 80.0,
        recordedDiluent: null,
        tissueN2Bar: List.filled(16, 2.5), // heavily loaded
        tissueHeBar: List.filled(16, 1.0),
        userBailoutTanks: const [],
        userTankVolumesL: const {},
        bailoutCapableDiluent: false,
        gfLow: 20,
        gfHigh: 70,
        sacBottom: 20,
        sacDeco: 15,
        ascentRateFast: 18,
        ascentRateSlow: 9,
        availableTanks: const [], // empty catalogue → no recommendations possible
      );

      expect(result.scenario, BailoutScenario.standardGases);
      expect(result.verdict, BailoutVerdict.insufficient);
    });

    test(
        'bailout-capable diluent at 51 m on 18/45 diluent uses a trimix bottom mix, never '
        'starts the ascent on a deco gas (CNS-hit regression)', () {
      // Reproducer for the EAN 50 @ 51 m bug: a CCR diver on 18/45 diluent
      // bails out at 51 m. The OC plan must NOT start on EAN 50 — PPO2
      // would be ~3 bar.
      const dil18_45 = DiveGasMix(
        oxygenPercent: 18,
        heliumPercent: 45,
        isDiluent: true,
      );
      final result = _plan(
        maxDepth: 51.0,
        recordedDiluent: dil18_45,
        bailoutCapableDiluent: true,
      );
      expect(result.stops, isNotEmpty);
      final firstGas = result.stops.first.gas;
      // The first breathed gas must be safe to inhale at 51 m (PPO2 ≤ 1.6).
      const ambient51m = 1.013 + 5.1;
      final firstGasPpo2 = (firstGas.oxygenPercent / 100.0) * ambient51m;
      expect(firstGasPpo2, lessThanOrEqualTo(1.4),
          reason: 'first bailout gas PPO2 at 51 m must be ≤ 1.4 bar with '
              'a bailout-capable diluent (#305)');
      expect(firstGas.heliumPercent, greaterThan(0),
          reason: 'a 51 m bailout must start on trimix, not nitrox');
    });

    test(
        'bailout-capable diluent at 80 m with normal catalogue: NO intermediate trimix — '
        '3 stages (bottom + EAN50 + O2) is enough', () {
      // Volume-driven escalation: at 80 m on 18/45 with the default
      // catalogue (largest tank = 12L/300 = 3600 L), bottom-mix on the OC
      // ascent fits comfortably in one stage. No reason to carry TX 21/35.
      const dil18_45 = DiveGasMix(
        oxygenPercent: 18,
        heliumPercent: 45,
        isDiluent: true,
      );
      final result = _plan(
        maxDepth: 80.0,
        recordedDiluent: dil18_45,
        bailoutCapableDiluent: true,
        // Moderate tissue load — enough deco for EAN 50 / O₂ to see real
        // use (≥ 200 L, above the trivial-stage threshold) without
        // pushing bottom-mix volume past AL80. Heavier load would force
        // an intermediate trimix; lighter would filter EAN 50 out.
        n2: List.generate(16, (i) => i < 8 ? 2.0 : 1.2),
        he: List.generate(16, (i) => i < 8 ? 0.3 : 0.1),
      );
      final gases = result.perGas.keys.toSet();
      bool hasMix(int o2, int he) => gases.any(
          (g) => g.oxygenPercent == o2 && g.heliumPercent == he);
      expect(hasMix(21, 35), isFalse,
          reason: 'TX 21/35 not needed — bottom mix fits in one tank');
      expect(hasMix(35, 25), isFalse,
          reason: 'TX 35/25 not needed at 80 m');
      expect(hasMix(50, 0), isTrue);
      expect(hasMix(100, 0), isTrue);
    });

    test(
        'bailout-capable diluent at 145 m with constrained catalogue (AL80 only) adds '
        'intermediate trimixes when bottom-mix would overflow one tank', () {
      // Reproducer for the deep-cave-dive feedback (2026-05-19): once
      // bottom-mix volume overflows the largest tank in the catalogue,
      // the planner must insert TX 21/35 (57 m switch) and then TX 35/25
      // (36 m switch) to drop bottom-mix consumption.
      const dil10_70 = DiveGasMix(
        oxygenPercent: 10,
        heliumPercent: 70,
        isDiluent: true,
      );
      final result = _plan(
        maxDepth: 145.0,
        recordedDiluent: dil10_70,
        bailoutCapableDiluent: true,
        // Force overflow: AL80 (2575 L) caps the largest stage; a heavily
        // breathing diver tips bottom-mix over the edge at this depth.
        availableTanks: const [kAl40, kAl80],
        sacBottom: 50,
        // Realistic deep-trimix loading so the deco gases (EAN 50, O₂)
        // see meaningful use and survive the trivial-gas filter.
        n2: _techLoadedN2,
        he: _techLoadedHe,
      );
      final gases = result.perGas.keys.toSet();
      bool hasMix(int o2, int he) => gases.any(
          (g) => g.oxygenPercent == o2 && g.heliumPercent == he);
      expect(hasMix(21, 35), isTrue,
          reason: 'TX 21/35 must be added once bottom-mix overflows AL80');
      expect(hasMix(50, 0), isTrue, reason: 'EAN 50 must be present');
      expect(hasMix(100, 0), isTrue, reason: 'O₂ must be present');
    });
  });

  // #305: a gas that is too rich for its depth is reported, not hidden.
  group('PPO₂ warnings', () {
    const dil10_70 =
        DiveGasMix(oxygenPercent: 10, heliumPercent: 70, isDiluent: true);
    const dil18_45 =
        DiveGasMix(oxygenPercent: 18, heliumPercent: 45, isDiluent: true);
    const tx21_35 =
        DiveGasMix(oxygenPercent: 21, heliumPercent: 35, isDiluent: false);

    test('145 m, bailout-capable diluent: the 15/55 fallback is flagged', () {
      final r = _plan(
        maxDepth: 145.0,
        recordedDiluent: dil10_70,
        bailoutCapableDiluent: true,
        n2: _techLoadedN2,
        he: _techLoadedHe,
      );
      final w = r.ppo2Warnings
          .singleWhere((w) => w.gas.oxygenPercent == 15 && w.gas.heliumPercent == 55);
      expect(w.depthMeters, 145);
      expect(w.ppo2, closeTo(2.325, 1e-6));
      expect(w.limit, 1.5);
    });

    test('145 m without the flag: 10/70 at 1.55 is over the 1.5 deep limit',
        () {
      final r = _plan(
        maxDepth: 145.0,
        recordedDiluent: dil10_70,
        n2: _techLoadedN2,
        he: _techLoadedHe,
      );
      final w = r.ppo2Warnings.single;
      expect(w.gas, dil10_70);
      expect(w.ppo2, closeTo(1.55, 1e-6));
    });

    test('a breathable plan has no warnings', () {
      final r = _plan(
        maxDepth: 100.0,
        recordedDiluent: dil10_70,
        bailoutCapableDiluent: true,
        n2: _techLoadedN2,
        he: _techLoadedHe,
      );
      expect(r.ppo2Warnings, isEmpty);
    });

    test('Scenario A: a tank at 1.47 bar is used without the flag and '
        'replaced with it', () {
      // TX 21/35 at 60 m: 0.21 × 7.013 = 1.47, between the 1.4 and 1.6
      // gates.
      BailoutResult run(bool flag) => _plan(
            maxDepth: 60.0,
            recordedDiluent: dil18_45,
            userTanks: const [tx21_35, _ean50],
            userVolumes: {tx21_35: 2000.0, _ean50: 2000.0},
            bailoutCapableDiluent: flag,
          );
      expect(run(false).stops.first.gas, tx21_35);
      expect(run(true).stops.first.gas, isNot(tx21_35));
    });

    // #292: a plan with no breathable gas at some depth is not sufficient.
    test('150 m, bailout-capable diluent: starting on 15/55 at 2.40 bar is '
        'insufficient', () {
      final r = _plan(
        maxDepth: 150.0,
        recordedDiluent: dil10_70,
        bailoutCapableDiluent: true,
        n2: _techLoadedN2,
        he: _techLoadedHe,
        availableTanks: const [kAl40, kAl80, kTank68L300, kTank12L300],
      );
      expect(r.stops.first.gas.oxygenPercent, 15);
      final w = r.ppo2Warnings.singleWhere((w) => w.gas.oxygenPercent == 15);
      expect(w.ppo2, closeTo(2.40, 1e-9));
      expect(r.verdict, BailoutVerdict.insufficient);
    });

    test('only Tx10/65 from 50 m: surfacing on 0.10 bar is insufficient', () {
      const tx10_65 =
          DiveGasMix(oxygenPercent: 10, heliumPercent: 65, isDiluent: false);
      final r = _plan(
        maxDepth: 50.0,
        recordedDiluent: dil18_45,
        userTanks: const [tx10_65],
        userVolumes: {tx10_65: 100000.0},
        n2: _techLoadedN2,
        he: _techLoadedHe,
      );
      expect(r.stops.last.gas, tx10_65);
      final w = r.ppo2Warnings.singleWhere((w) => w.tooLow);
      expect(w.gas, tx10_65);
      expect(w.depthMeters, 0);
      expect(w.ppo2, closeTo(0.10, 1e-9));
      expect(w.limit, 0.16);
      expect(r.verdict, BailoutVerdict.insufficient);
    });

    test('the deco ppO₂ limit moves the bailout switches: EAN50 at 18 m '
        'and O₂ at 3 m at 1.4 bar', () {
      final r = _plan(
        maxDepth: 45.0,
        userTanks: const [tx21_35, _ean50, _o2],
        userVolumes: {tx21_35: 10000.0, _ean50: 10000.0, _o2: 10000.0},
        n2: _techLoadedN2,
        he: _techLoadedHe,
        decoPpo2Max: 1.4,
      );
      double firstOn(DiveGasMix g) =>
          r.stops.firstWhere((s) => s.gas == g).depthStartMeters;
      expect(firstOn(_ean50), 18);
      expect(firstOn(_o2), 3);
      expect(r.ppo2Warnings, isEmpty);
      expect(r.verdict, BailoutVerdict.sufficient);
    });

    test('pruning a light deco gas never makes a warning worse', () {
      // Tx8/65 from 30 m: without EAN50 it surfaces at 0.08 bar.
      const tx8_65 =
          DiveGasMix(oxygenPercent: 8, heliumPercent: 65, isDiluent: true);
      final r = _plan(
        maxDepth: 30.0,
        recordedDiluent: tx8_65,
        decoPpo2Max: 1.0,
      );
      expect(r.stops.any((s) => s.gas.oxygenPercent == 50), isTrue);
      expect(r.ppo2Warnings, isEmpty);
    });

    test('pruning never trades a high warning for a hypoxic one', () {
      // No-stop bailout from 25 m on Tx7/65 at a 1.0 bar limit: EAN50 from
      // 13 m is over its limit (1.15 bar) but little of it is used. Without
      // it Tx7/65 surfaces at 0.07 bar.
      const tx7_65 =
          DiveGasMix(oxygenPercent: 7, heliumPercent: 65, isDiluent: true);
      final r = _plan(
        maxDepth: 25.0,
        recordedDiluent: tx7_65,
        decoPpo2Max: 1.0,
        sacDeco: 20,
      );
      expect(r.stops.any((s) => s.gas.oxygenPercent == 50), isTrue);
      expect(r.ppo2Warnings.where((w) => w.tooLow), isEmpty);
    });

    test('Scenario A: the bottom-tank gate uses the deep bottom limit', () {
      // Tx19/50 at 70 m is 1.52 bar, over the 1.5 limit deeper than 65 m:
      // the standard bottom mix goes in front of it.
      const tx19_50 =
          DiveGasMix(oxygenPercent: 19, heliumPercent: 50, isDiluent: false);
      final r = _plan(
        maxDepth: 70.0,
        userTanks: const [tx19_50],
        userVolumes: {tx19_50: 100000.0},
        n2: _techLoadedN2,
        he: _techLoadedHe,
      );
      expect(r.stops.first.gas, isNot(tx19_50));
      expect(r.ppo2Warnings.where((w) => w.gas == tx19_50), isEmpty);
    });

    test('a gas that is never breathed gives no warning', () {
      // 5 m on plenty of air: Tx10/65 is listed but never breathed.
      const tx10_65 =
          DiveGasMix(oxygenPercent: 10, heliumPercent: 65, isDiluent: false);
      final r = _plan(
        maxDepth: 5.0,
        userTanks: const [tx10_65, _air],
        userVolumes: {tx10_65: 1000.0, _air: 10000.0},
      );
      expect(r.stops.every((s) => s.gas == _air), isTrue);
      expect(r.ppo2Warnings, isEmpty);
      expect(r.verdict, BailoutVerdict.sufficient);
    });

    test('a deco gas that keeps the ascent breathable is not pruned as '
        'trivial', () {
      // 15/55 is hypoxic at the surface (0.15 bar): EAN50 must stay even
      // when little of it is used.
      final r = _plan(
        maxDepth: 40.0,
        recordedDiluent:
            const DiveGasMix(oxygenPercent: 15, heliumPercent: 55, isDiluent: true),
        bailoutCapableDiluent: true,
      );
      expect(r.stops.first.gas.oxygenPercent, 15);
      expect(r.stops.last.gas.oxygenPercent, greaterThan(15));
      expect(r.ppo2Warnings, isEmpty);
    });
  });

  // #298: rounding must not turn a shortfall into a tick.
  // #541: the diver's own maximum ppO₂ for the bottom bailout gas.
  group('max ppO₂ for the bottom bailout gas', () {
    const dil18_45 =
        DiveGasMix(oxygenPercent: 18, heliumPercent: 45, isDiluent: true);
    const dil21_35 =
        DiveGasMix(oxygenPercent: 21, heliumPercent: 35, isDiluent: true);
    const tx21_35 =
        DiveGasMix(oxygenPercent: 21, heliumPercent: 35, isDiluent: false);

    // The issue's dive: at 60 m a 21/35 tank is 1.47 bar.
    BailoutResult at60({
      required double? max,
      required bool flag,
      DiveGasMix diluent = dil18_45,
    }) =>
        _plan(
          maxDepth: 60.0,
          recordedDiluent: diluent,
          userTanks: const [tx21_35, _ean50],
          userVolumes: {tx21_35: 5000.0, _ean50: 5000.0},
          bailoutCapableDiluent: flag,
          bottomPpo2Max: max,
        );

    test('not set: 1.4 for a tank with a bailout-capable diluent, else 1.6',
        () {
      expect(at60(max: null, flag: false).stops.first.gas, tx21_35);
      expect(at60(max: null, flag: false).verdict, BailoutVerdict.sufficient);

      final refused = at60(max: null, flag: true);
      expect(refused.stops.first.gas, dil18_45);
      expect(refused.verdict, BailoutVerdict.insufficient);

      // The same mix as diluent is held to 1.6, so it replaces the tank.
      final swapped = at60(max: null, flag: true, diluent: dil21_35);
      expect(swapped.stops.first.gas, dil21_35);
      expect(swapped.perGas[dil21_35]!.availableL, 0);
      expect(swapped.verdict, BailoutVerdict.insufficient);
    });

    test('not set: 1.5 below 65 m', () {
      // Tx19/50 is 1.52 bar at 70 m.
      const tx19_50 =
          DiveGasMix(oxygenPercent: 19, heliumPercent: 50, isDiluent: false);
      BailoutResult run(double? max) => _plan(
            maxDepth: 70.0,
            userTanks: const [tx19_50],
            userVolumes: {tx19_50: 100000.0},
            bottomPpo2Max: max,
          );
      expect(run(null).stops.first.gas, isNot(tx19_50));
      // Set, the value holds at every depth.
      final r = run(1.6);
      expect(r.stops.first.gas, tx19_50);
      expect(r.ppo2Warnings, isEmpty);
      expect(r.verdict, BailoutVerdict.sufficient);
    });

    test('1.6 uses the 1.47 bar tank in both toggle positions', () {
      for (final flag in [true, false]) {
        for (final diluent in [dil18_45, dil21_35]) {
          final r = at60(max: 1.6, flag: flag, diluent: diluent);
          expect(r.stops.first.gas, tx21_35);
          expect(r.perGas[tx21_35]!.requiredL, greaterThan(0));
          expect(r.perGas.containsKey(diluent), isFalse);
          expect(r.ppo2Warnings, isEmpty);
          expect(r.verdict, BailoutVerdict.sufficient);
        }
      }
    });

    test('1.3 refuses the 1.47 bar tank in both toggle positions', () {
      for (final flag in [true, false]) {
        expect(at60(max: 1.3, flag: flag).stops.first.gas, dil18_45);
        // As diluent, 21/35 is refused too: a leaner standard mix goes in.
        final r = at60(max: 1.3, flag: flag, diluent: dil21_35);
        expect(r.stops.first.gas.oxygenPercent, lessThan(21));
        expect(r.ppo2Warnings, isEmpty);
      }
    });

    test('the diluent fallback and the standard mixes follow the value', () {
      BailoutResult run(double? max) => _plan(
            maxDepth: 60.0,
            recordedDiluent: dil21_35,
            n2: _techLoadedN2,
            he: _techLoadedHe,
            bottomPpo2Max: max,
          );
      expect(run(null).stops.first.gas, dil21_35);
      expect(run(1.3).stops.first.gas.oxygenPercent, 18);
    });

    test('the warning uses the value as its limit', () {
      // No mix in the bailout-diluent table is within 1.0 bar at 60 m;
      // 15/55 is 1.05.
      final r = at60(max: 1.0, flag: true);
      expect(r.stops.first.gas.oxygenPercent, 15);
      final w = r.ppo2Warnings.singleWhere((w) => !w.tooLow);
      expect(w.limit, 1.0);
      expect(w.ppo2, closeTo(1.05, 1e-9));
      expect(r.verdict, BailoutVerdict.insufficient);
    });

    test('a refused tank is not the start gas because its deco switch depth '
        'is deeper', () {
      // At 55 m 21/35 is 1.365 bar and its table switch is 57 m.
      BailoutResult run({double? max, OverheadRoute? route}) => _plan(
            maxDepth: 55.0,
            recordedDiluent: dil18_45,
            userTanks: const [tx21_35, _ean50],
            userVolumes: {tx21_35: 5000.0, _ean50: 5000.0},
            n2: _techLoadedN2,
            he: _techLoadedHe,
            bottomPpo2Max: max,
            route: route,
          );
      expect(run().stops.first.gas, tx21_35);
      const route = OverheadRoute(startDepthMeters: 55, steps: [
        RouteStep(seconds: 300, endDepthMeters: 55),
        RouteStep(seconds: 600, endDepthMeters: 0),
      ]);
      for (final r in [run(max: 1.3), run(max: 1.3, route: route)]) {
        expect(r.stops.first.gas, dil18_45);
        // Used once it is within the value: 51 m is 1.28 bar.
        final on = r.stops.firstWhere((s) => s.gas == tx21_35);
        expect(on.depthStartMeters, 51);
      }
    });

    test('a deco gas switched to on the ascent keeps its own limit', () {
      final r = at60(max: 1.3, flag: false);
      final on = r.stops.firstWhere((s) => s.gas == _ean50);
      expect(on.depthStartMeters, 21);
      expect(r.stops.firstWhere((s) => s.gas == tx21_35).depthStartMeters, 57);
    });
  });

  test('a sub-litre shortfall reads as short, not ✓', () {
    BailoutResult run(double litres) => _plan(
          maxDepth: 30.0,
          n2: _loadedN2,
          userTanks: const [_air],
          userVolumes: {_air: litres},
        );
    final required = run(10000).perGas[_air]!.requiredL;
    final r = run(required - 0.4);
    expect(r.verdict, isNot(BailoutVerdict.sufficient));
    final line = r.verdictDetails.singleWhere((l) => l.startsWith('Air'));
    expect(line, contains('short'));
    expect(line, contains('+1L'));
  });

  // #293: a bailout whose deco can't be completed is not "sufficient".
  test('a stop that never clears makes the bailout insufficient', () {
    const heliox =
        DiveGasMix(oxygenPercent: 21, heliumPercent: 79, isDiluent: false);
    final r = planBailout(
      maxDepthMeters: 9,
      recordedDiluent: null,
      // Nitrogen-loaded, no helium: heliox loads helium faster than the
      // nitrogen leaves, so 9 m never clears.
      tissueN2Bar: List.filled(16, 1.9),
      tissueHeBar: List.filled(16, 0.0),
      userBailoutTanks: const [heliox],
      userTankVolumesL: {heliox: 100000.0},
      bailoutCapableDiluent: false,
      gfLow: 30,
      gfHigh: 85,
      sacBottom: 20,
      sacDeco: 15,
      ascentRateFast: 9,
      ascentRateSlow: 3,
      availableTanks: const [kAl80],
    );
    expect(r.unsolvedStopDepthMeters, isNotNull);
    expect(r.verdict, BailoutVerdict.insufficient);
  });
}
