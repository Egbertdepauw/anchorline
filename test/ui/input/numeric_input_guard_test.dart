import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Fails when code under `lib/ui` reads a typed number without the shared
/// `NumberField` / `parseDecimal` (#309). A numeric `TextField` that parses
/// with `double.tryParse` drops a decimal comma on an iPhone in a comma
/// locale, and `TextInputType.number` has no separator key there at all.
///
/// To add a genuine exception, put the file in `allowed` with the reason.
void main() {
  const forbidden = [
    'double.tryParse',
    'double.parse',
    'num.tryParse',
    'num.parse',
    'TextInputType.number',
  ];

  const allowed = <String, String>{
    'lib/ui/input/number_field.dart': 'the widget itself',
    'lib/ui/input/parse_decimal.dart': 'the shared parser itself',
    'lib/ui/notifiers/settings_notifier.dart':
        'reads stored preference strings, not user input',
    'lib/ui/screens/settings/sync_tab.dart':
        'the email confirmation code is digits, not a quantity',
  };

  test('no numeric input bypasses NumberField', () {
    final offenders = <String>[];
    for (final f in Directory('lib/ui')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))) {
      final path = f.path.replaceAll('\\', '/');
      if (allowed.containsKey(path)) continue;
      final lines = f.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i];
        if (line.trimLeft().startsWith('//')) continue;
        for (final needle in forbidden) {
          if (line.contains(needle)) {
            offenders.add('$path:${i + 1}: $needle');
          }
        }
      }
    }
    expect(offenders, isEmpty,
        reason: 'Use NumberField (lib/ui/input/number_field.dart) for the '
            'field and parseDecimal for text, or add the file to the '
            'allow-list in this test with a reason.');
  });

  test('every allow-listed file still exists', () {
    for (final p in allowed.keys) {
      expect(File(p).existsSync(), isTrue, reason: '$p is gone: drop it');
    }
  });
}
