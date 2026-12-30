import 'package:ccrlogger/ui/input/number_field.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _pump(WidgetTester tester, Widget field) =>
    tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Center(child: SizedBox(width: 200, child: field)))));

void main() {
  testWidgets('accepts a comma and reports 1.4', (tester) async {
    num? got;
    await _pump(tester, NumberField(onChanged: (v) => got = v));
    await tester.enterText(find.byType(TextField), '1,4');
    expect(got, 1.4);
  });

  testWidgets('range error is shown and the value is not reported',
      (tester) async {
    final got = <num?>[];
    await _pump(tester, NumberField(min: 1, max: 100, onChanged: got.add));
    await tester.enterText(find.byType(TextField), '40');
    await tester.enterText(find.byType(TextField), '350');
    await tester.pump();
    expect(got, [40]);
    expect(find.text('At most 100'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '0');
    await tester.pump();
    expect(find.text('At least 1'), findsOneWidget);
  });

  testWidgets('an integer field reports an int and drops separators',
      (tester) async {
    num? got;
    await _pump(tester, NumberField(decimal: false, onChanged: (v) => got = v));
    await tester.enterText(find.byType(TextField), '3,5');
    await tester.pump();
    expect(got, 35);
    expect(got, isA<int>());
  });

  testWidgets('minus only when signed', (tester) async {
    num? got;
    await _pump(tester, NumberField(onChanged: (v) => got = v));
    await tester.enterText(find.byType(TextField), '-3');
    expect(got, 3);
    await _pump(
        tester, NumberField(key: UniqueKey(), signed: true, onChanged: (v) => got = v));
    await tester.enterText(find.byType(TextField), '-3,5');
    expect(got, -3.5);
  });

  testWidgets('keyboard has a decimal key only for decimal fields',
      (tester) async {
    await _pump(tester, const NumberField());
    expect(tester.widget<TextField>(find.byType(TextField)).keyboardType,
        const TextInputType.numberWithOptions(decimal: true));
    await _pump(tester, const NumberField(decimal: false));
    expect(tester.widget<TextField>(find.byType(TextField)).keyboardType,
        const TextInputType.numberWithOptions(decimal: false));
  });

  testWidgets('shows the value without float noise', (tester) async {
    await _pump(tester, const NumberField(value: 11.100000001));
    expect(find.text('11.1'), findsOneWidget);
    await _pump(tester, const NumberField(value: 20.0));
    expect(find.text('20'), findsOneWidget);
    await _pump(tester, const NumberField(value: 0.5, fractionDigits: 3));
    expect(find.text('0.500'), findsOneWidget);
  });

  test('format', () {
    expect(NumberField.format(11.1000000004), '11.1');
    expect(NumberField.format(3), '3');
    expect(NumberField.format(2.5, fractionDigits: 0), '3');
  });
}
