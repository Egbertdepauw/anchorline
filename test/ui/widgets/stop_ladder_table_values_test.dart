// Run time and CCR loop values in the plan table (#299).
import 'package:ccrlogger/analysis/bailout/ascent_simulator.dart';
import 'package:ccrlogger/analysis/gas_density.dart';
import 'package:ccrlogger/ui/widgets/stop_ladder_table.dart';
import 'package:flutter/material.dart';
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
}
