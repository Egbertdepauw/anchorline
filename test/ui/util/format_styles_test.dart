import 'package:ccrlogger/data/blank_to_null.dart';
import 'package:ccrlogger/data/models/dive_plan.dart';
import 'package:ccrlogger/ui/util/format.dart';
import 'package:ccrlogger/ui/util/saved_snack_bar.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:subsurface_core/data/models/dive.dart';

/// Pins the output of each style as the screens showed it before the copies
/// were merged (#512).
void main() {
  final now = DateTime(2026, 4, 19, 12);

  test('formatTimeAgoCompact', () {
    final table = <Duration, String>{
      const Duration(days: -1): 'just now',
      Duration.zero: 'just now',
      const Duration(seconds: 59): 'just now',
      const Duration(minutes: 1): '1m ago',
      const Duration(minutes: 59): '59m ago',
      const Duration(hours: 1): '1h ago',
      const Duration(hours: 23): '23h ago',
      const Duration(days: 1): '1d ago',
      const Duration(days: 6): '6d ago',
      const Duration(days: 7): '1w ago',
      const Duration(days: 29): '4w ago',
      const Duration(days: 30): '1mo ago',
      const Duration(days: 400): '13mo ago',
    };
    table.forEach((age, text) {
      expect(formatTimeAgoCompact(now.subtract(age), now), text, reason: '$age');
    });
  });

  test('formatTimeAgo', () {
    final table = <Duration, String>{
      const Duration(hours: -1): 'just now',
      Duration.zero: 'just now',
      const Duration(seconds: 44): 'just now',
      const Duration(seconds: 45): '45 sec ago',
      const Duration(seconds: 59): '59 sec ago',
      const Duration(minutes: 1): '1 min ago',
      const Duration(minutes: 59): '59 min ago',
      const Duration(hours: 1): '1 hour ago',
      const Duration(hours: 2): '2 hours ago',
      const Duration(hours: 23): '23 hours ago',
      const Duration(hours: 24): '4/18/2026 12:00',
    };
    table.forEach((age, text) {
      expect(formatTimeAgo(now.subtract(age), now), text, reason: '$age');
    });
  });

  test('formatSyncTimestamp', () {
    expect(formatSyncTimestamp(DateTime(2026, 1, 2, 3, 4)), '1/2/2026 03:04');
  });

  test('formatElapsed', () {
    final table = <Duration, String>{
      const Duration(minutes: -5): 'just now',
      Duration.zero: 'just now',
      const Duration(seconds: 59): 'just now',
      const Duration(minutes: 1): '1 min',
      const Duration(minutes: 59): '59 min',
      const Duration(minutes: 60): '1 h 00 min',
      const Duration(minutes: 65): '1 h 05 min',
      const Duration(days: 2): '48 h 00 min',
    };
    table.forEach((d, text) => expect(formatElapsed(d), text, reason: '$d'));
  });

  test('formatRoundedMinutes rounds seconds to the nearest minute', () {
    final table = <int, String>{
      -30: '-1 min',
      0: '0 min',
      29: '0 min',
      30: '1 min',
      89: '1 min',
      3900: '65 min',
    };
    table.forEach((s, text) => expect(formatRoundedMinutes(s), text, reason: '$s'));
  });

  test('formatWholeMinutes truncates', () {
    expect(formatWholeMinutes(Duration.zero), '0 min');
    expect(formatWholeMinutes(const Duration(seconds: 119)), '1 min');
    expect(formatWholeMinutes(const Duration(minutes: 65)), '65 min');
    expect(formatWholeMinutes(const Duration(seconds: -90)), '-1 min');
  });

  test('formatLocalDate', () {
    expect(formatLocalDate(DateTime(2026, 1, 2)), '2026-01-02');
    expect(formatLocalDate(DateTime(2026, 12, 31, 23, 59)), '2026-12-31');
    final utc = DateTime.utc(2026, 1, 1, 23, 30);
    expect(formatLocalDate(utc), utc.toLocal().toString().split(' ').first);
  });

  test('formatDiveStartDateTime reads the wall clock as UTC', () {
    expect(formatDiveStartDateTime(0), '1970-01-01 00:00');
    final late = DateTime.utc(2026, 4, 19, 23, 59);
    expect(formatDiveStartDateTime(late.millisecondsSinceEpoch ~/ 1000),
        '2026-04-19 23:59');
  });

  test('dive and plan gases get the shared mix name', () {
    final table = <(int, int), String>{
      (21, 0): 'Air',
      (32, 0): 'EAN32',
      (100, 0): 'O2',
      (18, 45): 'Tx18/45',
    };
    table.forEach((mix, text) {
      final (o2, he) = mix;
      expect(
          formatDiveGasMix(DiveGasMix(
              oxygenPercent: o2, heliumPercent: he, isDiluent: false)),
          text);
      expect(
          formatPlanGasMix(DivePlanGas(
              oxygenPercent: o2, heliumPercent: he, isDiluent: false)),
          text);
    });
  });

  test('blankToNull keeps the text as typed, trimmedOrNull trims it', () {
    for (final blank in [null, '', '  \n']) {
      expect(blankToNull(blank), isNull);
      expect(trimmedOrNull(blank), isNull);
    }
    expect(blankToNull(' Ann '), ' Ann ');
    expect(trimmedOrNull(' Ann '), 'Ann');
  });

  testWidgets('showSavedSnackBar replaces the current bar', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final messenger = tester.state<ScaffoldMessengerState>(
        find.byType(ScaffoldMessenger));
    messenger.showSnackBar(const SnackBar(content: Text('Earlier')));
    showSavedSnackBar(messenger);
    await tester.pumpAndSettle();

    expect(find.text('Earlier'), findsNothing);
    final bar = tester.widget<SnackBar>(find.byType(SnackBar));
    expect((bar.content as Text).data, 'Saved');
    expect(bar.behavior, SnackBarBehavior.floating);
    expect(bar.duration, const Duration(seconds: 2));
  });
}
