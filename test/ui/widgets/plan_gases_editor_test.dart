import 'package:ccrlogger/data/models/dive_plan.dart';
import 'package:ccrlogger/ui/widgets/plan_gases_editor.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('add gas → onAdd called with default 21/0 diluent',
      (tester) async {
    DivePlanGas? added;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: PlanGasesEditor(
          gases: const [],
          onAdd: (g) => added = g,
          onRemove: (_) {},
          onReplace: (_, _) {},
        ),
      ),
    ));
    await tester.tap(find.byKey(const ValueKey('add-gas')));
    expect(added,
        const DivePlanGas(oxygenPercent: 21, heliumPercent: 0, isDiluent: true));
  });

  testWidgets('rows expose O2 + He as editable TextFields seeded with the gas',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: PlanGasesEditor(
          gases: const [
            DivePlanGas(oxygenPercent: 21, heliumPercent: 35, isDiluent: true),
            DivePlanGas(oxygenPercent: 50, heliumPercent: 0, isDiluent: false),
          ],
          onAdd: (_) {},
          onRemove: (_) {},
          onReplace: (_, _) {},
        ),
      ),
    ));
    final fields = tester
        .widgetList<TextField>(find.byType(TextField))
        .toList(growable: false);
    // 2 rows × 2 fields each = 4 TextFields.
    expect(fields.length, 4);
    expect(fields[0].controller!.text, '21');
    expect(fields[1].controller!.text, '35');
    expect(fields[2].controller!.text, '50');
    expect(fields[3].controller!.text, '0');
  });

  testWidgets('editing O2 fires onReplace with the new oxygen percent',
      (tester) async {
    DivePlanGas? replaced;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: PlanGasesEditor(
          gases: const [
            DivePlanGas(oxygenPercent: 21, heliumPercent: 35, isDiluent: true),
          ],
          onAdd: (_) {},
          onRemove: (_) {},
          onReplace: (_, g) => replaced = g,
        ),
      ),
    ));
    await tester.enterText(find.byType(TextField).at(0), '18');
    await tester.pump();
    expect(replaced!.oxygenPercent, 18);
    expect(replaced!.heliumPercent, 35);
    expect(replaced!.isDiluent, isTrue);
  });

  testWidgets('editing He fires onReplace with the new helium percent',
      (tester) async {
    DivePlanGas? replaced;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: PlanGasesEditor(
          gases: const [
            DivePlanGas(oxygenPercent: 21, heliumPercent: 35, isDiluent: true),
          ],
          onAdd: (_) {},
          onRemove: (_) {},
          onReplace: (_, g) => replaced = g,
        ),
      ),
    ));
    await tester.enterText(find.byType(TextField).at(1), '45');
    await tester.pump();
    expect(replaced!.heliumPercent, 45);
  });

  group('invalid input is shown on the field and not stored (#299)', () {
    const tooMuch = "O₂ + He can't exceed 100 %";

    Future<List<DivePlanGas>> pump(WidgetTester tester) async {
      final replaced = <DivePlanGas>[];
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: PlanGasesEditor(
            gases: const [
              DivePlanGas(
                  oxygenPercent: 21, heliumPercent: 35, isDiluent: true),
            ],
            onAdd: (_) {},
            onRemove: (_) {},
            onReplace: (_, g) => replaced.add(g),
          ),
        ),
      ));
      return replaced;
    }

    testWidgets('O2 + He over 100 is rejected with a message', (tester) async {
      final replaced = await pump(tester);
      await tester.enterText(find.byType(TextField).at(0), '80');
      await tester.pump();
      expect(replaced, isEmpty);
      expect(find.text(tooMuch), findsOneWidget);

      await tester.enterText(find.byType(TextField).at(0), '60');
      await tester.pump();
      expect(replaced.single.oxygenPercent, 60);
      expect(find.text(tooMuch), findsNothing);
    });

    testWidgets('He pushing the sum over 100 is rejected', (tester) async {
      final replaced = await pump(tester);
      await tester.enterText(find.byType(TextField).at(1), '90');
      await tester.pump();
      expect(replaced, isEmpty);
      expect(find.text(tooMuch), findsOneWidget);
    });

    testWidgets('O2 of 0 or above 100 is rejected', (tester) async {
      final replaced = await pump(tester);
      await tester.enterText(find.byType(TextField).at(0), '0');
      await tester.pump();
      expect(find.text('At least 1'), findsOneWidget);
      await tester.enterText(find.byType(TextField).at(0), '101');
      await tester.pump();
      expect(find.text('At most 100'), findsOneWidget);
      expect(replaced, isEmpty);
    });

    testWidgets('a minus sign or letters cannot be typed', (tester) async {
      final replaced = await pump(tester);
      await tester.enterText(find.byType(TextField).at(1), '-5x');
      await tester.pump();
      expect(
          tester
              .widget<TextField>(find.byType(TextField).at(1))
              .controller!
              .text,
          '5');
      expect(replaced.single.heliumPercent, 5);
    });
  });
}
