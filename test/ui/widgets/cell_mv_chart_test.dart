import 'package:ccrlogger/ui/theme/safety_colors.dart';
import 'package:ccrlogger/ui/widgets/cell_mv_chart.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final surface = <({DateTime date, double mv, String diveId})>[
    (date: DateTime(2025, 5, 1), mv: 12.0, diveId: 'd1'),
    (date: DateTime(2025, 6, 1), mv: 13.0, diveId: 'd2'),
  ];
  final peak = <({DateTime date, double mv, String diveId})>[
    (date: DateTime(2025, 5, 1), mv: 52.0, diveId: 'd1'),
    (date: DateTime(2025, 6, 1), mv: 48.0, diveId: 'd2'),
  ];

  testWidgets('defaults to Peak mV and toggles to Surface without error',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: CellMvChart(
          surfaceSeries: surface,
          peakSeries: peak,
          baselinePeakMv: 52.0,
        ),
      ),
    ));

    expect(find.text('Peak mV'), findsOneWidget);
    expect(find.text('Surface mV'), findsOneWidget);

    await tester.tap(find.text('Surface mV'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('shows empty state when the active (peak) series is empty',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: CellMvChart(
          surfaceSeries: surface,
          peakSeries: const [],
          baselinePeakMv: null,
        ),
      ),
    ));

    expect(find.text('No peak-mV data yet'), findsOneWidget);
  });

  testWidgets('peak view with baseline renders and survives a toggle roundtrip',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: CellMvChart(
          surfaceSeries: surface,
          peakSeries: peak,
          baselinePeakMv: 52.0,
        ),
      ),
    ));

    // Default peak view with a baseline must render the chart, not empty state.
    expect(find.byType(CustomPaint), findsWidgets);
    expect(find.text('No peak-mV data yet'), findsNothing);

    // Surface -> back to Peak must not throw.
    await tester.tap(find.text('Surface mV'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Peak mV'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  // Heights of the horizontal line segments painted in [color] with
  // [strokeWidth]: 1.5 is a solid reference line, 1 a dashed threshold.
  Set<double> lineHeights(
      WidgetTester tester, Color color, double strokeWidth) {
    final heights = <double>{};
    expect(
      find.byWidgetPredicate((w) =>
          w is CustomPaint && '${w.painter.runtimeType}' == '_ChartPainter'),
      paints
        ..everything((method, args) {
          if (method == #drawLine) {
            final paint = args[2] as Paint;
            if (paint.color.toARGB32() == color.toARGB32() &&
                paint.strokeWidth == strokeWidth) {
              heights.add((args[0] as Offset).dy);
            }
          }
          return true;
        }),
    );
    return heights;
  }

  for (final c in <(String, double, Color, Color)>[
    ('WATCH', 42.5, SafetyColors.success, SafetyColors.warning),
    ('REPLACE', 35.0, SafetyColors.warning, SafetyColors.danger),
  ]) {
    testWidgets('a recent peak on the ${c.$1} line takes the better colour',
        (tester) async {
      // Baseline 50 mV, so 42.5 mV is 85% and 35 mV is 70% of it.
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: CellMvChart(
            surfaceSeries: surface,
            peakSeries: peak,
            baselinePeakMv: 50.0,
            recentPeakMv: c.$2,
          ),
        ),
      ));

      final recent = lineHeights(tester, c.$3, 1.5);
      expect(recent, hasLength(1));
      expect(lineHeights(tester, c.$4, 1), recent);
    });
  }

  testWidgets('help dialog states the limits and the window', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: CellMvChart(surfaceSeries: surface, peakSeries: peak),
      ),
    ));
    await tester.tap(find.byIcon(Icons.help_outline));
    await tester.pumpAndSettle();

    expect(find.textContaining('first 5 dives'), findsOneWidget);
    expect(find.textContaining('last 5 dives'), findsOneWidget);
    expect(find.textContaining('at least 85% of BASELINE'), findsOneWidget);
    expect(find.textContaining('Watch if at least 70%'), findsOneWidget);
  });

  testWidgets('help button opens the cell-health explanation dialog',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: CellMvChart(
          surfaceSeries: surface,
          peakSeries: peak,
          baselinePeakMv: 90.0,
          recentPeakMv: 80.0,
        ),
      ),
    ));

    expect(find.text('Reading cell health'), findsNothing);
    await tester.tap(find.byIcon(Icons.help_outline));
    await tester.pumpAndSettle();
    expect(find.text('Reading cell health'), findsOneWidget);

    await tester.tap(find.text('Got it'));
    await tester.pumpAndSettle();
    expect(find.text('Reading cell health'), findsNothing);
  });
}
