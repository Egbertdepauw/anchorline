import 'package:ccrlogger/analysis/cell_health.dart';
import 'package:ccrlogger/ui/theme/app_themes.dart';
import 'package:ccrlogger/ui/theme/safety_colors.dart';
import 'package:ccrlogger/ui/widgets/cell_health_strip.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Widget wrap(CellHealth h) => MaterialApp(
        theme: AppThemes.byId('catppuccin').themeData,
        home: Scaffold(body: CellHealthStrip(health: h, slot: 1)),
      );

  CellHealth health(double months, CellMvStatus s) => CellHealth(
        ageMonths: months,
        diveCount: 10,
        mvStatus: s,
        baselinePeakMv: 50,
        recentPeakMv: 50,
      );

  Color barColor(WidgetTester tester) {
    final bar = tester
        .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator));
    return (bar.valueColor! as AlwaysStoppedAnimation<Color>).value;
  }

  Color pillBorder(WidgetTester tester) {
    final box = tester
        .widgetList<Container>(find.byType(Container))
        .map((c) => c.decoration)
        .whereType<BoxDecoration>()
        .firstWhere((d) => d.border != null);
    return (box.border! as Border).top.color;
  }

  for (final c in <(String, double, CellMvStatus, Color)>[
    ('healthy', 5, CellMvStatus.healthy, SafetyColors.success),
    ('watch', 10, CellMvStatus.watch, SafetyColors.warning),
    ('replace', 13, CellMvStatus.replace, SafetyColors.danger),
  ]) {
    testWidgets('${c.$1} cell renders the safety colour on a non-default theme',
        (tester) async {
      await tester.pumpWidget(wrap(health(c.$2, c.$3)));
      expect(barColor(tester), c.$4);
      expect(pillBorder(tester), c.$4.withValues(alpha: 0.5));
    });
  }

  testWidgets('age bar turns amber at 8 months and red at 12',
      (tester) async {
    for (final c in <(double, Color)>[
      (7.9, SafetyColors.success),
      (8, SafetyColors.warning),
      (11.9, SafetyColors.warning),
      (12, SafetyColors.danger),
    ]) {
      await tester.pumpWidget(wrap(health(c.$1, CellMvStatus.healthy)));
      expect(barColor(tester), c.$2, reason: '${c.$1} months');
    }
  });

  testWidgets('age bar fills over 12 months', (tester) async {
    await tester.pumpWidget(wrap(health(6, CellMvStatus.healthy)));
    final bar = tester.widget<LinearProgressIndicator>(
        find.byType(LinearProgressIndicator));
    expect(bar.value, 0.5);
    expect(find.text('6.0 mo / 12 mo  ·  10 dives'), findsOneWidget);
  });

  testWidgets('insufficient data pill uses the theme muted text colour',
      (tester) async {
    final t = AppThemes.byId('catppuccin');
    await tester.pumpWidget(
        wrap(health(5, CellMvStatus.insufficientData)));
    expect(pillBorder(tester), t.palette.textMuted.withValues(alpha: 0.5));
  });
}
