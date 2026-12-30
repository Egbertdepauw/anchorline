// Run time and CCR loop values in the plan table (#299).
import 'package:ccrlogger/analysis/bailout/ascent_simulator.dart';
import 'package:ccrlogger/analysis/deco/ppo2_limits.dart' show ppo2AtDepth;
import 'package:ccrlogger/analysis/gas_density.dart';
import 'package:ccrlogger/ui/widgets/stop_ladder_table.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:subsurface_core/data/models/dive.dart';

const _dil = DiveGasMix(oxygenPercent: 18, heliumPercent: 45, isDiluent: true);

AscentStop _leg(double from, double to, Duration d) => AscentStop(
    depthStartMeters: from,
    depthEndMeters: to,
    duration: d,
    gas: _dil,
    volumeLitresConsumed: 10,
    setpointBar: 1.3);

void main() {
  testWidgets('RT counts the ascent between two stops', (tester) async {
    final stops = [
      _leg(9, 9, const Duration(minutes: 2)),
      _leg(9, 6, const Duration(minutes: 10)),
      _leg(6, 6, const Duration(minutes: 3)),
    ];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: StopLadderTable(
              stops: stops, scheme: ThemeData.dark().colorScheme),
        ),
      ),
    ));
    // 2 + 10 + 3: the old table ended at 5 because the 10 min vanished.
    expect(find.text('15'), findsOneWidget);
    expect(find.text('5'), findsNothing);
  });

  test('density and END at a shallow CC stop use the loop, not the diluent',
      () {
    // At 3 m with SP 1.3 the loop is 99 % O2; the diluent holds 45 % He.
    expect(StopLadderTable.densityAt(_dil, 3, setpointBar: 1.3),
        greaterThan(StopLadderTable.densityAt(_dil, 3)));
    expect(StopLadderTable.endAt(_dil, 3, setpointBar: 1.3), closeTo(3, 0.3));
    // Setpoint above ambient: the loop is pure O2.
    expect(StopLadderTable.densityAt(_dil, 0, setpointBar: 1.3),
        closeTo(mixDensityAt1Atm(1, 0) * 1.013, 1e-6));
  });

  // #524: the loop's cap is a ppO₂, so it counts 1 bar at the surface.
  test('CC ppO₂ above ambient is capped at 1 bar + 1 bar per 10 m', () {
    expect(StopLadderTable.ppo2At(_dil, 0, setpointBar: 1.3), 1.0);
    expect(StopLadderTable.ppo2At(_dil, 3, setpointBar: 1.6),
        closeTo(1.3, 1e-12));
  });

  // #292: the table shows the ppO₂ the planner's limit check uses, so O₂ at
  // 6 m reads 1.60 at a 1.6 limit, not 1.61.
  test('OC ppO₂ uses the planner convention, 1 bar + 1 bar per 10 m', () {
    const o2 =
        DiveGasMix(oxygenPercent: 100, heliumPercent: 0, isDiluent: false);
    expect(StopLadderTable.ppo2At(o2, 6), ppo2AtDepth(o2, 6));
    expect(StopLadderTable.ppo2At(o2, 6), closeTo(1.6, 1e-12));
  });
}
