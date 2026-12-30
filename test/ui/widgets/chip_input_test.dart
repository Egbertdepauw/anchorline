import 'package:ccrlogger/ui/widgets/chip_input.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('renders initial chips', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ChipInput(
          values: const ['Alex', 'Sam'],
          autocompleteOptions: const [],
          onChanged: (_) {},
        ),
      ),
    ));
    expect(find.text('Alex'), findsOneWidget);
    expect(find.text('Sam'), findsOneWidget);
  });

  testWidgets('typing + Enter promotes text to a chip', (tester) async {
    final captured = <List<String>>[];
    var values = const <String>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) => ChipInput(
            values: values,
            autocompleteOptions: const [],
            onChanged: (v) {
              captured.add(v);
              setState(() => values = v);
            },
          ),
        ),
      ),
    ));

    await tester.enterText(find.byType(TextField), 'Robin');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();

    expect(find.widgetWithText(Chip, 'Robin'), findsOneWidget);
    expect(captured.last, ['Robin']);
  });

  testWidgets('tap + adds the typed text as a chip', (tester) async {
    final captured = <List<String>>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) {
            var values = <String>[];
            return ChipInput(
              values: values,
              autocompleteOptions: const [],
              onChanged: (v) {
                setState(() => values = v);
                captured.add(v);
              },
            );
          },
        ),
      ),
    ));

    await tester.enterText(find.byType(TextField), 'Robin');
    await tester.tap(find.byIcon(Icons.add));
    await tester.pump();

    expect(captured.last, ['Robin']);
  });

  testWidgets('picking a suggestion adds it and empties the field (#325)',
      (tester) async {
    final captured = <List<String>>[];
    var values = const <String>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) => ChipInput(
            values: values,
            autocompleteOptions: const ['Jose', 'Sam'],
            onChanged: (v) {
              captured.add(v);
              setState(() => values = v);
            },
          ),
        ),
      ),
    ));

    await tester.enterText(find.byType(TextField), 'Jo');
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(
        of: find.byType(ListView), matching: find.text('Jose')));
    await tester.pumpAndSettle();

    expect(captured.last, ['Jose']);
    expect(find.widgetWithText(Chip, 'Jose'), findsOneWidget);
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text, isEmpty);
  });

  testWidgets('tap chip × removes it', (tester) async {
    final captured = <List<String>>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ChipInput(
          values: const ['Alex', 'Sam'],
          autocompleteOptions: const [],
          onChanged: captured.add,
        ),
      ),
    ));

    final closeIcons = find.byIcon(Icons.close);
    expect(closeIcons, findsNWidgets(2));
    await tester.tap(closeIcons.first);
    await tester.pump();

    expect(captured.last, ['Sam']);
  });
}
