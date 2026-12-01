/// Phase D — turn the files of a cloned Subsurface repo into the
/// data structures the [SyncPlanner] consumes.
///
/// The snapshot is *only* the bits the planner needs:
///
/// - `existingTopLevel`     — parsed lines of `00-Subsurface`
/// - `existingSites`        — `{ hexId: parsed lines of Site-<hexId> }`
/// - `remoteDives`          — every dive folder with a Dive file and a
///   recording that can be read, in a trip or not, so the planner can match
///   a CCRLog dive against it and write to that folder and file. Each
///   recording's serial is read per brand.
/// - `existingMaxDiveNumber` — highest Dive-NNN seen. The planner no
///   longer numbers from it (#384).
/// - A folder with several Dive files (`Dive`, `Dive-NNN`) is read through
///   its highest and lists every one in `diveFiles`; the planner writes none.
///
/// Folder and file names are read by `repo_layout.dart`.
///
/// Tolerance: any single file that fails to parse, or whose text is `null`
/// (present but unreadable), is treated as a read failure: the top level
/// comes back empty, a site is skipped, and a Dive file still counts by name
/// with empty lines (so the planner aborts that dive rather than
/// overwriting it). A Divecomputer that is unreadable, has no readable line
/// or has an unknown name is left out of the recordings and sets
/// `hasUnusableRecording`. A parsed Divecomputer with no Serial keyvalue has
/// serial 0, the serial the bootstrap gives that dive.
///
/// A folder without a Dive file or without any usable recording is not in
/// `remoteDives`, so no CCRLog dive matches it; the planner still sees it in
/// `existingPaths` and pushes no new dive at its time. We do not abort the
/// snapshot on individual-file failures; the cost of refusing to sync because
/// of one corrupt fixture from 2008 is much worse than skipping it.
library;

import 'format/subsurface_format.dart';
import 'format/subsurface_parser.dart';
import '../../shearwater/parser/hardware.dart' show kShearwaterVendor;
import 'remote_dive_matcher.dart';
import 'repo_layout.dart';
import 'subsurface_model.dart';
import 'sync_planner.dart' show ExistingRemoteDive;

class RemoteSnapshotData {
  RemoteSnapshotData({
    required this.existingTopLevel,
    required this.existingSites,
    required this.remoteDives,
    required this.existingMaxDiveNumber,
    required this.existingPaths,
  });

  final List<SsLine> existingTopLevel;
  final Map<String, List<SsLine>> existingSites;
  final List<ExistingRemoteDive> remoteDives;
  final int existingMaxDiveNumber;

  /// Every file of the repo, readable or not.
  final Set<String> existingPaths;
}

class RemoteSnapshot {
  /// Build a [RemoteSnapshotData] from the files of a checked-out
  /// Subsurface repo.
  ///
  /// [filesByPath]: every regular file of the repo, keyed by POSIX path
  /// relative to the repo root, value = file text, or `null` for a file
  /// that is present but could not be read. Paths outside the Subsurface
  /// layout (`.git/…`, anything else) are ignored.
  ///
  /// Tolerates parse failures and `null` texts on individual files — see
  /// the class doc — so a single bad fixture from a manually-imported
  /// 2008 dive can't block today's sync.
  static RemoteSnapshotData fromFiles(Map<String, String?> filesByPath) {
    // Sorted so that the order of the recordings, and the Dive file taken of
    // two with the same number, don't depend on the caller's map.
    final paths = filesByPath.keys.toList()..sort();

    var topLevel = const <SsLine>[];
    final sites = <String, List<SsLine>>{};
    // Dive-folder files, grouped per folder path.
    final folders =
        <String, ({DiveFolderName name, Map<String, String?> files})>{};

    for (final path in paths) {
      final text = filesByPath[path];
      final segments = path.split('/');
      if (segments.length == 1 && segments[0] == '00-Subsurface') {
        topLevel = _readTopLevel(text);
      } else if (segments.length == 2 &&
          segments[0] == '01-Divesites' &&
          segments[1].startsWith('Site-')) {
        final lines = _readSite(text);
        final hexId = segments[1].substring('Site-'.length);
        if (lines != null) sites[hexId] = lines;
      } else if (segments.length > 1) {
        final name = parseDiveFolder(segments.sublist(0, segments.length - 1));
        if (name == null) continue;
        folders
            .putIfAbsent(name.segments.join('/'), () => (name: name, files: {}))
            .files[segments.last] = text;
      }
    }

    var maxDiveNumber = 0;
    final remoteDives = <ExistingRemoteDive>[];
    for (final folder in folders.values) {
      final d = _readOneDiveFolder(folder.name, folder.files);
      if (d == null) continue;
      if (d.diveNumber > maxDiveNumber) maxDiveNumber = d.diveNumber;
      if (d.recordings.isNotEmpty) remoteDives.add(d);
    }

    return RemoteSnapshotData(
      existingTopLevel: topLevel,
      existingSites: sites,
      remoteDives: remoteDives,
      existingMaxDiveNumber: maxDiveNumber,
      existingPaths: paths.toSet(),
    );
  }

  // ── 00-Subsurface ──────────────────────────────────────────────────

  static List<SsLine> _readTopLevel(String? text) {
    if (text == null) return const [];
    try {
      return parseSubsurfaceFile(text, kind: SubsurfaceFileKind.top).lines;
    } catch (_) {
      return const [];
    }
  }

  // ── Sites ──────────────────────────────────────────────────────────

  /// Null when the file fails to parse: skip this site file; the planner
  /// will write a fresh one if CCRLog has dives at the same coordinates.
  static List<SsLine>? _readSite(String? text) {
    if (text == null) return null;
    try {
      return parseSubsurfaceFile(text, kind: SubsurfaceFileKind.site).lines;
    } catch (_) {
      return null;
    }
  }

  // ── Dive folders ───────────────────────────────────────────────────

  /// Read the Dive file and the recordings of one dive folder. Null when it
  /// has no Dive file. [files] is in sorted name order.
  static ExistingRemoteDive? _readOneDiveFolder(
    DiveFolderName folder,
    Map<String, String?> files,
  ) {
    int? diveNumber;
    String? diveFileName;
    final diveNames = <String, int>{};
    // `Divecomputer` sorts before `Divecomputer-NNN`.
    final recordings = <RemoteRecording>[];
    int? serial;
    var divecomputerLines = const <SsLine>[];
    var firstDivecomputer = true;
    var unusable = false;
    for (final entry in files.entries) {
      final name = entry.key;
      final n = diveFileNumber(name);
      if (n != null) {
        diveNames[name] = n;
        if (diveNumber == null || n > diveNumber) {
          diveNumber = n;
          diveFileName = name;
        }
      } else if (divecomputerIndex(name) != null) {
        final read = readRecording(entry.value);
        if (read == null) {
          unusable = true;
        } else {
          recordings.add(read.recording);
          if (firstDivecomputer) {
            serial = read.recording.serial;
            divecomputerLines = read.lines;
          }
        }
        firstDivecomputer = false;
      } else if (name.startsWith('Divecomputer')) {
        // A recording under a name we don't know: there, but not read.
        unusable = true;
      }
    }
    if (diveNumber == null) return null;

    final diveText = files[diveFileName];
    var diveLines = const <SsLine>[];
    if (diveText != null) {
      try {
        diveLines =
            parseSubsurfaceFile(diveText, kind: SubsurfaceFileKind.dive).lines;
      } catch (_) {
        // Leave diveLines empty; the planner declines to write such a dive.
      }
    }

    return ExistingRemoteDive(
      folderSegments: folder.segments,
      diveNumber: diveNumber,
      diveFileName: diveFileName!,
      serial: serial,
      startTime: folder.startTime,
      recordings: recordings,
      hasUnusableRecording: unusable,
      diveLines: diveLines,
      divecomputerLines: divecomputerLines,
      // As written, so `Dive-42` beside `Dive-042` shows as two files.
      diveFiles: diveNames.length < 2
          ? const []
          : (diveNames.keys.toList()
            ..sort((a, b) {
              final byNumber = diveNames[a]!.compareTo(diveNames[b]!);
              return byNumber != 0 ? byNumber : a.compareTo(b);
            })),
    );
  }

  /// One Divecomputer file's lines, with the vendor and serial to match it
  /// on. Null when there is nothing in it to read. Import uses this too, so
  /// both directions see the same recordings.
  static ({List<SsLine> lines, RemoteRecording recording})? readRecording(
      String? text) {
    final lines = _readDivecomputer(text);
    if (lines == null) return null;
    final vendor = _vendorOf(lines);
    // A Divecomputer without a usable Serial (manually added dives,
    // computers Subsurface logged no serial for) has serial 0: that
    // is how the bootstrap stores such a dive
    // (`SubsurfaceToCcrlogMapper.mapDive`, `serial ?? 0`). Left out,
    // its first push would take the new-dive branch.
    final serial = _serialFromDivecomputer(lines, vendor) ?? 0;
    return (
      lines: lines,
      recording: RemoteRecording(vendor: vendor, serial: serial),
    );
  }

  /// Null when there is nothing in the file to read: unreadable, failing to
  /// parse, or (the parser is lenient) without a single line it knows.
  static List<SsLine>? _readDivecomputer(String? text) {
    if (text == null) return null;
    try {
      final lines =
          parseSubsurfaceFile(text, kind: SubsurfaceFileKind.divecomputer)
              .lines;
      return lines.every((l) => l is RawLine) ? null : lines;
    } catch (_) {
      return null;
    }
  }

  /// Pull the integer serial out of `keyvalue "Serial" "<text>"`, read per
  /// brand: hex for Shearwater or an unknown vendor (null when invalid),
  /// decimal-first for other vendors. Returns null when the line is missing
  /// or a Shearwater value isn't valid hex.
  static int? _serialFromDivecomputer(List<SsLine> lines, String? vendor) {
    for (final line in lines) {
      if (line is KeyvaluePairLine && line.key == 'Serial') {
        final s = line.value;
        // Shearwater / unknown vendor: hex, null when invalid (unchanged).
        if (vendor == null || vendor == kShearwaterVendor) {
          return int.tryParse(s.trim(), radix: 16);
        }
        return parseSubsurfaceSerial(vendor, s);
      }
    }
    return null;
  }

  /// Vendor from the Divecomputer's `model` line, null when absent.
  static String? _vendorOf(List<SsLine> lines) {
    for (final line in lines) {
      if (line is QuotedLine && line.key == 'model') {
        return splitSubsurfaceModel(line.value)?.vendor;
      }
    }
    return null;
  }
}
