// Subsurface writes ndl=, stopdepth= and stoptime= each only when that
// value changes (save-git.cpp save_sample) and carries each forward on
// its own when loading (load-git.cpp new_sample). The import must do the
// same: one key must not clear another.
import 'dart:io';

import 'package:subsurface_core/data/models/sample_set.dart';
import 'package:subsurface_core/sync/subsurface_git/format/subsurface_format.dart';
import 'package:subsurface_core/sync/subsurface_git/format/subsurface_parser.dart';
import 'package:subsurface_core/sync/subsurface_git/subsurface_to_ccrlog_mapper.dart';
import 'package:test/test.dart';

// The token order is the one save_sample() writes. The 1:20 line is what
// Subsurface's libdivecomputer import produces when the NDL was still
// above zero on the last sample before deco: the first deco sample keeps
// the old NDL, the next one writes ndl=0:00 while the stop stays at 6 m.
// The 2:00 line is how deco clears on a Shearwater (libdc reports NDL with
// stop depth 0; libdivecomputer.cpp DC_SAMPLE_DECO).
const _dc = '''
model "Shearwater Petrel 3"
dctype CCR
numberofoxygensensors 3
keyvalue "Serial" "b89641e4"
  0:00 0.0m ndl=99:00 tts=1:00 po2=0.7bar
  1:00 30.0m ndl=1:00
  1:10 30.0m tts=5:00 in_deco=1 stoptime=1:00 stopdepth=6.0m
  1:20 30.0m ndl=0:00
  1:30 6.0m stoptime=2:00
  2:00 9.0m ndl=99:00 tts=1:00 in_deco=0 stopdepth=0.0m
  2:10 0.0m tts=0:00
''';

SampleSet _samples() {
  final dir =
      Directory('test/fixtures/subsurface/dives/2025/05/04-Sun-09=48=36');
  final f = dir.listSync().firstWhere(
      (e) => e.path.split(Platform.pathSeparator).last.startsWith('Dive-'));
  return SubsurfaceToCcrlogMapper()
      .mapDive(
        diveLines: parseSubsurfaceFile(File(f.path).readAsStringSync(),
                kind: SubsurfaceFileKind.dive)
            .lines,
        divecomputerLines:
            parseSubsurfaceFile(_dc, kind: SubsurfaceFileKind.divecomputer)
                .lines,
        siteLines: null,
        startTime: DateTime.utc(2025, 5, 4, 9, 48, 36),
        subsurfaceDiveNumber: 656,
      )!
      .converted
      .samples;
}

void main() {
  test('NDL, stop depth and stop time carry forward independently', () {
    final s = _samples();
    final stop = [for (final v in s.decoStopDepthMeters) v.toDouble()];
    expect(stop, [0, 0, 6, 6, 6, 0, 0]);
    // decoTimeSeconds is the stop time in deco, the NDL otherwise.
    expect(s.decoTimeSeconds, [5940, 60, 60, 60, 120, 5940, 5940]);
    expect(s.ttsSeconds, [60, 60, 300, 300, 300, 60, 0]);
  });
}
