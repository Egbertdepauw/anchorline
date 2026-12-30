import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Fails when the old app name reaches the screen, or when a comment carries
/// a step label ("Phase 2", "Track B") from an implementation plan (#523).
/// Such a label means nothing without the plan and goes stale when the step
/// is done: say what is true now instead.
void main() {
  // Where a comment starts. The space keeps `https://` out.
  final commentStart = RegExp(r'(^|\s)//');
  final planLabel = RegExp(r'\b([Pp]hase \d|Phase-\d|Phase [A-Z]\b|Track [A-Z]\b)');

  Iterable<File> dartFiles(Directory dir) => dir
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.dart'));

  List<String> offenders(
      Iterable<File> files, bool Function(String code, String comment) isBad) {
    final out = <String>[];
    for (final f in files) {
      final lines = f.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final at = lines[i].indexOf(commentStart);
        final code = at < 0 ? lines[i] : lines[i].substring(0, at);
        final comment = at < 0 ? '' : lines[i].substring(at);
        if (isBad(code, comment)) {
          out.add('${f.path.replaceAll('\\', '/')}:${i + 1}');
        }
      }
    }
    return out;
  }

  test('no text under lib/ui uses the old app name', () {
    expect(
        offenders(dartFiles(Directory('lib/ui')),
            (code, _) => code.contains('CCRLog')),
        isEmpty,
        reason: 'The app is called Anchorline.');
  });

  test('no comment carries a plan-step label', () {
    final packages = Directory('packages')
        .listSync()
        .whereType<Directory>()
        .map((p) => Directory('${p.path}/lib'))
        .where((d) => d.existsSync());
    expect(
        offenders([
          for (final dir in [Directory('lib'), ...packages]) ...dartFiles(dir),
        ], (_, comment) => comment.contains(planLabel)),
        isEmpty,
        reason: 'Say what is true now, without the label.');
  });
}
