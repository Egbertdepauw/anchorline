import 'package:ccrlogger/analysis/bailout/ascent_simulator.dart';
import 'package:ccrlogger/analysis/bailout/bailout_result.dart';
import 'package:ccrlogger/analysis/bailout/team_bailout.dart';
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;
import 'package:ccrlogger/ui/widgets/bailout_section.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

BailoutResult _sampleResult({required BailoutVerdict verdict}) {
  final gas = const DiveGasMix(oxygenPercent: 21, heliumPercent: 35, isDiluent: true);
  return BailoutResult(
    scenario: BailoutScenario.tanksDefined,
    totalTime: const Duration(minutes: 47),
    stops: [
      AscentStop(
        depthStartMeters: 60,
        depthEndMeters: 21,
        duration: const Duration(minutes: 4),
        gas: gas,
        volumeLitresConsumed: 440,
      ),
    ],
    perGas: {
      gas: const GasUsage(requiredL: 440, availableL: 1200),
    },
    verdict: verdict,
    verdictDetails: ['21/35 440 L of 1200 L (760 L surplus)'],
  );
}

void main() {
  testWidgets('renders header + scenario banner + summary + verdict for sufficient',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: BailoutSection(
          result: _sampleResult(verdict: BailoutVerdict.sufficient),
          triggerDepthMeters: 60,
          sacBottom: 30,
          sacDeco: 20,
          bailoutCapableDiluent: false,
        ),
      ),
    ));
    expect(find.textContaining('Bailout'), findsWidgets);
    expect(find.textContaining('760 L surplus'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('loading state shows CircularProgressIndicator', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: BailoutSection(
          result: null,
          triggerDepthMeters: 60,
          sacBottom: 30,
          sacDeco: 20,
          bailoutCapableDiluent: false,
        ),
      ),
    ));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
  });

  testWidgets('Scenario B banner reads differently from A', (tester) async {
    final bResult = BailoutResult(
      scenario: BailoutScenario.standardGases,
      totalTime: const Duration(minutes: 47),
      stops: const [],
      perGas: const {},
      verdict: BailoutVerdict.sufficient,
      verdictDetails: const ['Recommend carrying 3 stages.'],
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: BailoutSection(
          result: bResult,
          triggerDepthMeters: 60,
          sacBottom: 30,
          sacDeco: 20,
          bailoutCapableDiluent: false,
        ),
      ),
    ));
    expect(find.textContaining('Standard gases'), findsWidgets);
  });

  testWidgets('partialShortfall verdict renders amber-ish banner', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: BailoutSection(
            result: _sampleResult(verdict: BailoutVerdict.partialShortfall),
            triggerDepthMeters: 60,
            sacBottom: 30,
            sacDeco: 20,
            bailoutCapableDiluent: false,
          ),
        ),
      ),
    ));
    expect(find.textContaining('760 L surplus'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('insufficient verdict renders without exception', (tester) async {
    final gas =
        const DiveGasMix(oxygenPercent: 21, heliumPercent: 35, isDiluent: true);
    final result = BailoutResult(
      scenario: BailoutScenario.tanksDefined,
      totalTime: const Duration(minutes: 55),
      stops: [
        AscentStop(
          depthStartMeters: 60,
          depthEndMeters: 0,
          duration: const Duration(minutes: 5),
          gas: gas,
          volumeLitresConsumed: 600,
        ),
      ],
      perGas: {
        gas: const GasUsage(requiredL: 600, availableL: 400),
      },
      verdict: BailoutVerdict.insufficient,
      verdictDetails: ['21/35 600 L required, only 400 L available (−200 L)'],
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: BailoutSection(
            result: result,
            triggerDepthMeters: 60,
            sacBottom: 30,
            sacDeco: 20,
            bailoutCapableDiluent: false,
          ),
        ),
      ),
    ));
    expect(find.textContaining('200 L'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a PPO₂ warning is shown above the verdict (#305)',
      (tester) async {
    const tx = DiveGasMix(oxygenPercent: 15, heliumPercent: 55, isDiluent: false);
    final base = _sampleResult(verdict: BailoutVerdict.sufficient);
    final result = BailoutResult(
      scenario: base.scenario,
      totalTime: base.totalTime,
      stops: base.stops,
      perGas: base.perGas,
      verdict: base.verdict,
      verdictDetails: base.verdictDetails,
      ppo2Warnings: const [
        Ppo2Warning(gas: tx, depthMeters: 145, ppo2: 2.325, limit: 1.5),
      ],
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: BailoutSection(
            result: result,
            triggerDepthMeters: 145,
            sacBottom: 30,
            sacDeco: 20,
            bailoutCapableDiluent: true,
          ),
        ),
      ),
    ));
    expect(find.textContaining('PPO₂ too high'), findsOneWidget);
    expect(find.textContaining('at 145 m: 2.33 bar (limit 1.5)'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a hypoxic gas reads as too low, with its floor (#292)',
      (tester) async {
    const tx = DiveGasMix(oxygenPercent: 10, heliumPercent: 65, isDiluent: false);
    final base = _sampleResult(verdict: BailoutVerdict.insufficient);
    final result = BailoutResult(
      scenario: base.scenario,
      totalTime: base.totalTime,
      stops: base.stops,
      perGas: base.perGas,
      verdict: base.verdict,
      verdictDetails: base.verdictDetails,
      ppo2Warnings: const [
        Ppo2Warning(gas: tx, depthMeters: 0, ppo2: 0.10, limit: 0.16),
      ],
    );
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: BailoutSection(
            result: result,
            triggerDepthMeters: 50,
            sacBottom: 30,
            sacDeco: 20,
            bailoutCapableDiluent: false,
          ),
        ),
      ),
    ));
    expect(find.textContaining('PPO₂ too low'), findsOneWidget);
    expect(find.textContaining('at 0 m: 0.10 bar (min 0.16)'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('no PPO₂ banner without warnings', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: BailoutSection(
            result: _sampleResult(verdict: BailoutVerdict.sufficient),
            triggerDepthMeters: 60,
            sacBottom: 30,
            sacDeco: 20,
            bailoutCapableDiluent: false,
          ),
        ),
      ),
    ));
    expect(find.textContaining('PPO₂ too high'), findsNothing);
  });

  // #293: a bailout whose deco can't clear says so in both views.
  testWidgets('an unsolvable stop is shown in the Solo and Team views',
      (tester) async {
    final base = _sampleResult(verdict: BailoutVerdict.insufficient);
    final result = BailoutResult(
      scenario: base.scenario,
      totalTime: base.totalTime,
      stops: base.stops,
      perGas: base.perGas,
      verdict: base.verdict,
      verdictDetails: base.verdictDetails,
      unsolvedStopDepthMeters: 9,
    );
    const gas =
        DiveGasMix(oxygenPercent: 21, heliumPercent: 35, isDiluent: true);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: BailoutSection(
            result: result,
            triggerDepthMeters: 60,
            sacBottom: 30,
            sacDeco: 20,
            bailoutCapableDiluent: false,
            teamCarry: const [
              TeamCarry(diverIndex: 1, stages: [
                TeamGasStage(gas: gas, perStageVolumeL: 1000, tank: null),
              ]),
            ],
          ),
        ),
      ),
    ));
    const msg = 'Deco does not clear: the stop at 9 m';
    expect(find.textContaining(msg), findsOneWidget);
    await tester.tap(find.text('Team'));
    await tester.pumpAndSettle();
    expect(find.textContaining(msg), findsOneWidget);
  });

  // #298: a diver whose own gases can't clear the deco is named in Team.
  testWidgets('a diver whose own ascent does not clear is named in Team',
      (tester) async {
    const gas =
        DiveGasMix(oxygenPercent: 21, heliumPercent: 35, isDiluent: true);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: BailoutSection(
            result: _sampleResult(verdict: BailoutVerdict.sufficient),
            triggerDepthMeters: 60,
            sacBottom: 30,
            sacDeco: 20,
            bailoutCapableDiluent: false,
            teamCarry: const [
              TeamCarry(diverIndex: 1, stages: [
                TeamGasStage(gas: gas, perStageVolumeL: 1000, tank: null),
              ]),
              TeamCarry(
                diverIndex: 2,
                unsolvedStopDepthMeters: 6,
                stages: [
                  TeamGasStage(gas: gas, perStageVolumeL: 1000, tank: null),
                ],
              ),
            ],
          ),
        ),
      ),
    ));
    await tester.tap(find.text('Team'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Diver 2: Deco does not clear'),
        findsOneWidget);
    expect(find.textContaining('Diver 1: Deco does not clear'), findsNothing);
  });
}
