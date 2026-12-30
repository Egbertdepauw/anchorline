import 'package:subsurface_core/sync/subsurface_git/repo_layout.dart';
import 'package:test/test.dart';

void main() {
  String? at(String path) => parseDiveFolder(path.split('/'))
      ?.let((d) => DateTime.fromMillisecondsSinceEpoch(d.startTime * 1000,
              isUtc: true)
          .toIso8601String());

  test('isTripFolderName', () {
    for (final name in ['18-Dahab', '18-trip~1a2b3c4']) {
      expect(isTripFolderName(name), isTrue, reason: name);
    }
    for (final name in ['Pictures', 'Dahab', '18', '18-', '1-Dahab']) {
      expect(isTripFolderName(name), isFalse, reason: name);
    }
  });

  test('reads every dive folder form Subsurface writes', () {
    expect(at('2026/04/19-Sun-15=18=45'), '2026-04-19T15:18:45.000Z');
    expect(at('2026/04/19-Sun-15=18=45~1a2b3c4'), '2026-04-19T15:18:45.000Z');
    expect(at('2026/04/19-Sun-15:18:45'), '2026-04-19T15:18:45.000Z');
    expect(at('2026/04/18-Dahab/19-Sun-15=18=45'), '2026-04-19T15:18:45.000Z');
    expect(at('2026/04/18-trip~1a2b3c4/05-01-Fri-08=00=00'),
        '2026-05-01T08:00:00.000Z');
    // crosses New Year: every dive in the trip carries the year and month
    expect(at('2025/12/30-Dahab/2025-12-31-Wed-09=00=00'),
        '2025-12-31T09:00:00.000Z');
    expect(at('2025/12/30-Dahab/2026-01-01-Thu-09=00=00'),
        '2026-01-01T09:00:00.000Z');
  });

  test('second 60 rolls over and is accepted', () {
    expect(at('2026/04/30-Thu-23=59=60'), '2026-05-01T00:00:00.000Z');
  });

  test('rejects what Subsurface would not load', () {
    for (final bad in [
      '2026/02/02-30-Mon-09=00=00',
      '2026/13/01-Thu-09=00=00',
      '2026/04/31-Fri-09=00=00',
      '2026/04/19-Sun-25=00=00',
      '2026/04/Dahab/19-Sun-15=18=45',
      '2026/04/18-Dahab/extra/19-Sun-15=18=45',
      '2026/04/18-Dahab',
      '01-Divesites/x/y',
      '2026/04/19-Sun-15=18=45/Pictures',
    ]) {
      expect(at(bad), isNull, reason: bad);
    }
  });

  test('segments are kept as on disk', () {
    final d = parseDiveFolder(['2026', '04', '18-Dahab', '19-Sun-15=18=45'])!;
    expect(d.segments, ['2026', '04', '18-Dahab', '19-Sun-15=18=45']);
  });

  test('file names', () {
    expect(
        ['Dive-42', 'Dive-042', 'Dive', 'Dive-', 'Dive-x', 'Divecomputer']
            .map(diveFileNumber),
        [42, 42, 0, null, null, null]);
    expect(
        ['Divecomputer', 'Divecomputer-001', 'Divecomputer-x', 'Dive-1']
            .map(divecomputerIndex),
        [0, 1, null, null]);
  });

  test('the first Divecomputer file is the lowest number, in any order', () {
    for (final (names, want) in [
      (['Divecomputer-10', 'Divecomputer-2'], 'Divecomputer-2'),
      (['Divecomputer-010', 'Divecomputer-9'], 'Divecomputer-9'),
      (['Divecomputer-001', 'Divecomputer'], 'Divecomputer'),
      // The same number twice: by text.
      (['Divecomputer-0', 'Divecomputer'], 'Divecomputer'),
      (['Divecomputer-01', 'Divecomputer-001'], 'Divecomputer-001'),
      (['Dive-1', 'Divecomputer-old', 'Divecomputer-3'], 'Divecomputer-3'),
      (['Dive-1', 'Divecomputer-old'], null),
      (<String>[], null),
    ]) {
      expect(firstDivecomputerFile(names), want, reason: '$names');
      expect(firstDivecomputerFile(names.reversed), want,
          reason: '${names.reversed}');
    }
  });

  test('a file number too large for int is not a dive file', () {
    expect(diveFileNumber('Dive-99999999999999999999'), isNull);
    expect(divecomputerIndex('Divecomputer-99999999999999999999'), isNull);
  });
}

extension<T> on T {
  R let<R>(R Function(T) f) => f(this);
}
