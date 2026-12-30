import 'package:ccrlogger/analysis/bailout/ascent_simulator.dart';
import 'package:ccrlogger/analysis/bailout/bailout_result.dart';
import 'package:ccrlogger/analysis/planner/plan_result.dart';
import 'package:subsurface_core/data/models/dive.dart';
import 'package:ccrlogger/data/models/dive_plan.dart' show DivePlanMode;
import 'package:ccrlogger/ui/widgets/plan_output_section.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('shows summary chips when result is non-null', (tester) async {
    const air = DiveGasMix(
        oxygenPercent: 21, heliumPercent: 0, isDiluent: true);
    final result = PlanResult(
      profile: const [],
      diveAscent: const [],
      decoRequired: false,
      bailout: BailoutResult(
        scenario: BailoutScenario.tanksDefined,
        totalTime: const Duration(minutes: 5),
        stops: const [
          AscentStop(
              depthStartMeters: 0,
              depthEndMeters: 0,
              duration: Duration(minutes: 5),
              gas: air,
              volumeLitresConsumed: 100),
        ],
        perGas: {},
        verdict: BailoutVerdict.sufficient,
        verdictDetails: const [],
      ),
      bailoutTriggerDepthMeters: 0,
      bailoutProfile: const [],
      cnsPercent: 12.5,
      otuTotal: 80,
      maxDensityGramsPerLitre: 4.2,
      totalRuntime: const Duration(minutes: 30),
      oxygenConsumedLitres: 30,
      gasConsumedLitres: 30,
      gasConsumedByMix: const [],
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: PlanOutputSection(result: result, scheme: ThemeData.dark().colorScheme),
      ),
    ));
    expect(find.textContaining('CNS'), findsOneWidget);
    expect(find.textContaining('12.5'), findsOneWidget);
    expect(find.textContaining('OTU'), findsOneWidget);
    // Full runtime is not time to surface (#299).
    expect(find.text('Run time 30 min'), findsOneWidget);
    expect(find.textContaining('TTS'), findsNothing);
  });

  testWidgets('shows hint when result is null (empty plan)', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: PlanOutputSection(result: null, scheme: ThemeData.dark().colorScheme),
      ),
    ));
    expect(find.textContaining('Add gases and segments'), findsOneWidget);
  });

  testWidgets(
      'OC mode renders per-gas consumption chips (one per mix) instead '
      'of a single lumped Gas chip', (tester) async {
    const tx = DiveGasMix(
        oxygenPercent: 18, heliumPercent: 45, isDiluent: true);
    const ean50 = DiveGasMix(
        oxygenPercent: 50, heliumPercent: 0, isDiluent: false);
    final result = PlanResult(
      profile: const [],
      diveAscent: const [],
      decoRequired: false,
      bailout: BailoutResult(
        scenario: BailoutScenario.tanksDefined,
        totalTime: const Duration(minutes: 5),
        stops: const [],
        perGas: const {},
        verdict: BailoutVerdict.sufficient,
        verdictDetails: const [],
      ),
      bailoutTriggerDepthMeters: 0,
      bailoutProfile: const [],
      cnsPercent: 12.5,
      otuTotal: 80,
      maxDensityGramsPerLitre: 4.2,
      totalRuntime: const Duration(minutes: 30),
      oxygenConsumedLitres: 30,
      gasConsumedLitres: 4380,
      gasConsumedByMix: [
        (gas: tx, litres: 3400),
        (gas: ean50, litres: 980),
      ],
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: PlanOutputSection(
          result: result,
          scheme: ThemeData.dark().colorScheme,
          mode: DivePlanMode.oc,
        ),
      ),
    ));
    expect(find.text('Tx18/45 3400 L'), findsOneWidget);
    expect(find.text('EAN50 980 L'), findsOneWidget);
    // The lumped fallback is NOT shown when a per-gas list is present.
    expect(find.text('Gas 4380 L'), findsNothing);
  });

  group('NDL note follows decoRequired (#291)', () {
    const air = DiveGasMix(
        oxygenPercent: 21, heliumPercent: 0, isDiluent: false);
    PlanResult result(
            {required bool deco,
            double? unsolvedAt,
            List<Ppo2Warning> ppo2Warnings = const []}) =>
        PlanResult(
          profile: const [],
          // A no-stop plan now has an ascent too.
          diveAscent: const [
            AscentStop(
                depthStartMeters: 18,
                depthEndMeters: 0,
                duration: Duration(minutes: 2),
                gas: air,
                volumeLitresConsumed: 0),
          ],
          decoRequired: deco,
          unsolvedStopDepthMeters: unsolvedAt,
          ppo2Warnings: ppo2Warnings,
          bailout: BailoutResult(
            scenario: BailoutScenario.tanksDefined,
            totalTime: Duration.zero,
            stops: const [],
            perGas: const {},
            verdict: BailoutVerdict.sufficient,
            verdictDetails: const [],
          ),
          bailoutTriggerDepthMeters: 0,
          bailoutProfile: const [],
          cnsPercent: 1,
          otuTotal: 1,
          maxDensityGramsPerLitre: 1,
          totalRuntime: const Duration(minutes: 30),
          oxygenConsumedLitres: 0,
          gasConsumedLitres: 0,
          gasConsumedByMix: const [],
        );
    Future<void> pump(WidgetTester tester, PlanResult r) =>
        tester.pumpWidget(MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: PlanOutputSection(
                  result: r, scheme: ThemeData.dark().colorScheme),
            ),
          ),
        ));

    testWidgets('shown for a no-stop plan with an ascent', (tester) async {
      await pump(tester, result(deco: false));
      expect(find.textContaining('NDL'), findsOneWidget);
    });

    testWidgets('an unsolvable stop is shown in red (#293)', (tester) async {
      await pump(tester, result(deco: true, unsolvedAt: 9));
      expect(find.textContaining('Deco does not clear: the stop at 9 m'),
          findsOneWidget);
    });

    testWidgets('a gas outside the ppO₂ range is shown (#292)',
        (tester) async {
      const o2 = DiveGasMix(
          oxygenPercent: 100, heliumPercent: 0, isDiluent: false);
      await pump(
          tester,
          result(deco: true, ppo2Warnings: const [
            Ppo2Warning(gas: o2, depthMeters: 12, ppo2: 2.2, limit: 1.6),
          ]));
      expect(find.textContaining('PPO₂ too high'), findsOneWidget);
      expect(find.textContaining('at 12 m: 2.20 bar (limit 1.6)'),
          findsOneWidget);
      // Another gas may well be breathable there: don't claim none is.
      expect(find.textContaining('no breathable gas'), findsNothing);
    });

    testWidgets('no ppO₂ banner without warnings', (tester) async {
      await pump(tester, result(deco: true));
      expect(find.textContaining('PPO₂'), findsNothing);
    });

    testWidgets('hidden for a deco plan', (tester) async {
      await pump(tester, result(deco: true));
      expect(find.textContaining('NDL'), findsNothing);
    });
  });
}
