import 'package:flutter_test/flutter_test.dart';

/// Real time given to outstanding database work between two pumps.
const _step = Duration(milliseconds: 20);

/// Bounds the wait at about 10 s, inside the default 30 s test timeout.
const _maxSteps = 500;

/// Pumps until [finder] matches, for screens that load from a real database:
/// a fixed wait is too short on a busy machine. Call it outside `runAsync`.
/// Returns when the steps run out too, so the caller's `expect` reports what
/// is missing.
Future<void> pumpUntilFound(WidgetTester tester, Finder finder) async {
  await tester.pump();
  for (var i = 0; i < _maxSteps && finder.evaluate().isEmpty; i++) {
    await tester.runAsync(() => Future<void>.delayed(_step));
    await tester.pump();
  }
}
