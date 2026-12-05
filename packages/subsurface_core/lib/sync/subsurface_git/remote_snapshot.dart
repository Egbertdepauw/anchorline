/// Phase D — turn the files of a cloned Subsurface repo into the
/// data structures the [SyncPlanner] consumes.
///
/// The snapshot is *only* the bits the planner needs:
///
/// - `existingTopLevel`     — parsed lines of `00-Subsurface`
/// - `existingSites`        — `{ hexId: parsed lines of Site-<hexId> }`
/// - `existingDivesBySerialAndStart` — keys `(serial, startTime)` so the
///   planner can match a CCRLog dive against an existing remote entry
///   and reuse its folder + Dive-NNN. The serial is read per brand and each
///   dive is indexed under every serial form (`subsurfaceSerialForms`), so a
///   local dive matches whichever reading it was stored with.
/// - `existingMaxDiveNumber` — highest Dive-NNN seen. The planner no
///   longer numbers from it (#384).
/// - A folder with several `Dive-NNN` files is read through its highest
///   and lists every one in `diveFiles`; the planner writes none.
///
/// Tolerance: any single file that fails to parse, or whose text is `null`
/// (present but unreadable), is treated as a read failure: the top level
/// comes back empty, a site is skipped, a `Dive-NNN` still counts by name
/// with empty lines (so the planner aborts that dive rather than
/// overwriting it), and a `Divecomputer` is still selected by name with no
/// serial and empty lines. A parsed Divecomputer with no Serial keyvalue
/// is indexed under serial 0, the serial the bootstrap gives that dive.
/// A Divecomputer that is unreadable or fails to parse, or a malformed
/// folder name, means that dive can't match a CCRLog dive; the planner
/// will allocate a fresh Dive-NNN for one. We do not abort the snapshot
/// on individual-file failures; the cost of refusing to sync because of
/// one corrupt fixture from 2008 is much worse than skipping it.
library;

import 'format/subsurface_format.dart';
import 'format/subsurface_parser.dart';
import '../../shearwater/parser/hardware.dart' show kShearwaterVendor;
import 'subsurface_model.dart';
import 'sync_planner.dart' show ExistingRemoteDive;

class RemoteSnapshotData {
  RemoteSnapshotData({
    required this.existingTopLevel,
    required this.existingSites,
    required this.existingDivesBySerialAndStart,
    required this.existingMaxDiveNumber,
    required this.existingPaths,
  });

  final List<SsLine> existingTopLevel;
  final Map<String, List<SsLine>> existingSites;
  final Map<({int serial, int startTime}), ExistingRemoteDive>
      existingDivesBySerialAndStart;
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
    // Sorted so that the `Divecomputer-NNN` fallback below is
    // deterministic whatever order the caller built the map in.
    final paths = filesByPath.keys.toList()..sort();

    var topLevel = const <SsLine>[];
    final sites = <String, List<SsLine>>{};
    // Dive-folder files, grouped per folder: `YYYY/MM/DD-Day-HH=MM=SS` ->
    // { file name -> text }.
    final folders =
        <String, ({List<String> segments, Map<String, String?> files})>{};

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
      } else if (segments.length == 4 &&
          _isFourDigit(segments[0]) &&
          _isTwoDigit(segments[1]) &&
          _isDayFolderName(segments[2])) {
        folders
            .putIfAbsent(
              segments.sublist(0, 3).join('/'),
              () => (segments: segments.sublist(0, 3), files: {}),
            )
            .files[segments[3]] = text;
      }
    }

    var maxDiveNumber = 0;
    final byKey = <({int serial, int startTime}), ExistingRemoteDive>{};
    for (final folder in folders.values) {
      final d = _readOneDiveFolder(
        folderSegments: folder.segments,
        files: folder.files,
      );
      if (d == null) continue;
      if (d.diveNumber > maxDiveNumber) maxDiveNumber = d.diveNumber;
      if (d.serial != null && d.startTime != null) {
        // Index under every serial reading so a local dive matches whichever
        // one it was stored with (see subsurfaceSerialForms).
        final vendor = _vendorOf(d.divecomputerLines);
        for (final s in subsurfaceSerialForms(vendor, d.serial!)) {
          byKey[(serial: s, startTime: d.startTime!)] = d;
        }
      }
    }

    return RemoteSnapshotData(
      existingTopLevel: topLevel,
      existingSites: sites,
      existingDivesBySerialAndStart: byKey,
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

  /// Classify `<YYYY>/<MM>/<DD>-<Day>-<HH>=<MM>=<SS>/{Dive-NNN, Divecomputer}`.
  ///
  /// Two layout-checks before reading any file's text:
  ///   1. The first three path components match the year/month/day
  ///      pattern Subsurface uses. Anything else (`.git`, `01-Divesites`,
  ///      `00-Subsurface`) is ignored.
  ///   2. The folder name's UTC parse round-trips — i.e. our reformatter
  ///      produces the same folder name. If not, the folder is from a
  ///      non-Subsurface tool or hand-edited; we can still read its
  ///      Dive-NNN to bump the max counter, but we won't add it to the
  ///      `(serial, startTime)` lookup table.
  static ExistingRemoteDive? _readOneDiveFolder({
    required List<String> folderSegments,
    required Map<String, String?> files,
  }) {
    int? diveNumber;
    String? diveText;
    final diveNames = <String, int>{};
    String? divecomputerText;
    // Tracked apart from the text: a selected file can have a null text.
    var hasDivecomputer = false;
    // [files] was filled in sorted key order, so "first" below is
    // deterministic.
    for (final entry in files.entries) {
      final name = entry.key;
      if (name.startsWith('Dive-')) {
        final n = int.tryParse(name.substring('Dive-'.length));
        if (n != null) diveNames[name] = n;
        if (n != null && (diveNumber == null || n > diveNumber)) {
          diveNumber = n;
          diveText = entry.value;
        }
      } else if (name == 'Divecomputer' || name.startsWith('Divecomputer-')) {
        // Prefer the bare `Divecomputer` if present; otherwise the
        // first `Divecomputer-NNN` in sorted order.
        if (!hasDivecomputer || name == 'Divecomputer') {
          hasDivecomputer = true;
          divecomputerText = entry.value;
        }
      }
    }
    if (diveNumber == null) return null;

    int? serial;
    var divecomputerLines = const <SsLine>[];
    if (divecomputerText != null) {
      try {
        final parsed = parseSubsurfaceFile(
          divecomputerText,
          kind: SubsurfaceFileKind.divecomputer,
        );
        // A Divecomputer without a usable Serial (manually added dives,
        // computers Subsurface logged no serial for) is keyed under
        // serial 0: that is how the bootstrap stores such a dive
        // (`SubsurfaceToCcrlogMapper.mapDive`, `serial ?? 0`). Left out
        // of the index, its first push would take the new-dive branch
        // and overwrite this folder's Divecomputer.
        serial = _serialFromDivecomputer(
                parsed.lines, _vendorOf(parsed.lines)) ??
            0;
        divecomputerLines = parsed.lines;
      } catch (_) {
        // Leave serial + lines null/empty; this dive won't match a CCRLog
        // (serial, startTime) lookup but we still count its Dive-NNN
        // towards the max counter.
      }
    }

    var diveLines = const <SsLine>[];
    if (diveText != null) {
      try {
        diveLines =
            parseSubsurfaceFile(diveText, kind: SubsurfaceFileKind.dive).lines;
      } catch (_) {
        // Leave diveLines empty; the planner will treat this as a new
        // dive rather than merging against an existing baseline.
      }
    }

    final startTime = _startTimeFromFolderName(folderSegments);

    return ExistingRemoteDive(
      folderSegments: folderSegments,
      diveNumber: diveNumber,
      serial: serial,
      startTime: startTime,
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

  /// Parse `[YYYY, MM, DD-Day-HH=MM=SS]` back to unix seconds (UTC).
  /// Returns null when any component is malformed or our reformat
  /// doesn't round-trip the input — i.e. the folder name was hand-edited
  /// or written by a non-Subsurface tool.
  static int? _startTimeFromFolderName(List<String> segments) {
    if (segments.length != 3) return null;
    final yyyy = int.tryParse(segments[0]);
    final mm = int.tryParse(segments[1]);
    if (yyyy == null || mm == null) return null;
    final dayPart = segments[2];
    // DD-Day-HH=MM=SS
    final m = RegExp(r'^(\d{2})-([A-Za-z]{3})-(\d{2})=(\d{2})=(\d{2})$')
        .firstMatch(dayPart);
    if (m == null) return null;
    final dd = int.parse(m.group(1)!);
    final hh = int.parse(m.group(3)!);
    final mi = int.parse(m.group(4)!);
    final ss = int.parse(m.group(5)!);
    final dt = DateTime.utc(yyyy, mm, dd, hh, mi, ss);
    return dt.millisecondsSinceEpoch ~/ 1000;
  }

  static bool _isFourDigit(String s) =>
      s.length == 4 && s.codeUnits.every((c) => c >= 0x30 && c <= 0x39);

  static bool _isTwoDigit(String s) =>
      s.length == 2 && s.codeUnits.every((c) => c >= 0x30 && c <= 0x39);

  static bool _isDayFolderName(String s) =>
      RegExp(r'^\d{2}-[A-Za-z]{3}-\d{2}=\d{2}=\d{2}$').hasMatch(s);
}
