/// Reads the folder and file names Subsurface writes into its git repository,
/// and builds the folder name of a new dive. Names only: no repository access.
library;

/// A dive folder whose name carries a valid date and time.
final class DiveFolderName {
  /// Three segments (`yyyy`, `mm`, dive), or four inside a trip, exactly as
  /// they are on disk.
  final List<String> segments;

  /// Epoch seconds, UTC.
  final int startTime;

  const DiveFolderName(this.segments, this.startTime);
}

final _year = RegExp(r'^\d{4}$');
final _month = RegExp(r'^\d{2}$');
final _trip = RegExp(r'^(\d{2})-.+$');
// A dive that crosses a month or year inside a trip carries the missing parts.
final _dive = RegExp(r'^(?:(?:(\d{4})-)?(\d{2})-)?(\d{2})-[^-]+-'
    r'(\d{2})[=:](\d{2})[=:](\d{2})(?:~[0-9a-fA-F]+)?$');
final _diveFile = RegExp(r'^Dive(?:-(\d+))?$');
final _dcFile = RegExp(r'^Divecomputer(?:-(\d+))?$');

/// Whether a folder in a month can be a trip, going by its name.
bool isTripFolderName(String name) => _trip.hasMatch(name);

/// Folder segments (`yyyy`, `mm`, dive) for a new dive, from its start time.
///
/// The planner checks that this folder is free and the mapper names the dive's
/// files with it, so both must use this one function: a difference would write
/// a dive into a folder nobody checked (#486).
///
/// Subsurface uses the *local* calendar moment as recorded by the dive
/// computer; the Shearwater binary stores that as a unix-epoch lexeme without
/// timezone, and Anchorline stores that same value verbatim in `Dive.startTime`
/// (despite the column comment claiming UTC). We therefore decode it as UTC
/// components here so the resulting folder matches the diver's wall-clock
/// time.
List<String> diveFolderSegments(int startTimeUnixSeconds) {
  final dt = DateTime.fromMillisecondsSinceEpoch(
    startTimeUnixSeconds * 1000,
    isUtc: true,
  );
  final yyyy = dt.year.toString().padLeft(4, '0');
  final mm = dt.month.toString().padLeft(2, '0');
  final dd = dt.day.toString().padLeft(2, '0');
  final day = const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'][
      (dt.weekday - 1) % 7];
  final hh = dt.hour.toString().padLeft(2, '0');
  final mi = dt.minute.toString().padLeft(2, '0');
  final ss = dt.second.toString().padLeft(2, '0');
  return [yyyy, mm, '$dd-$day-$hh=$mi=$ss'];
}

/// Null when [segments] is not a dive folder Subsurface would load.
DiveFolderName? parseDiveFolder(List<String> segments) {
  if (segments.length != 3 && segments.length != 4) return null;
  if (!_year.hasMatch(segments[0]) || !_month.hasMatch(segments[1])) {
    return null;
  }
  final pathYear = int.parse(segments[0]);
  final pathMonth = int.parse(segments[1]);

  if (segments.length == 4) {
    final trip = _trip.firstMatch(segments[2]);
    if (trip == null || !_validDate(pathYear, pathMonth, int.parse(trip[1]!))) {
      return null;
    }
  }

  final m = _dive.firstMatch(segments.last);
  if (m == null) return null;
  final year = m[1] == null ? pathYear : int.parse(m[1]!);
  final month = m[2] == null ? pathMonth : int.parse(m[2]!);
  final day = int.parse(m[3]!);
  final h = int.parse(m[4]!), mi = int.parse(m[5]!), s = int.parse(m[6]!);
  if (!_validDate(year, month, day)) return null;
  // Second 60 is accepted: Subsurface reads it and it rolls into the next minute.
  if (h > 23 || mi > 59 || s > 60) return null;

  final start = DateTime.utc(year, month, day, h, mi, s);
  return DiveFolderName(
      List.unmodifiable(segments), start.millisecondsSinceEpoch ~/ 1000);
}

// The date alone, so a rolled-over second can't hide a bad day.
bool _validDate(int y, int m, int d) {
  final t = DateTime.utc(y, m, d);
  return t.year == y && t.month == m && t.day == d;
}

/// 'Dive-42' -> 42, 'Dive' -> 0, anything else -> null.
int? diveFileNumber(String name) => _numbered(_diveFile, name);

/// 'Divecomputer' -> 0, 'Divecomputer-001' -> 1, anything else -> null.
int? divecomputerIndex(String name) => _numbered(_dcFile, name);

/// The Divecomputer file of [names] that stands for the dive: the lowest
/// number, compared as a number, so `-2` comes before `-10`. A plain
/// `Divecomputer` counts as 0 and comes first. Two names with the same number
/// (`-01` and `-001`, or the plain name and `-0`) go by text, so the order of
/// [names] never matters. Other names are ignored; null when none is left.
///
/// Goes by name alone. When the file turns out to be unreadable the caller
/// must not take the next one: that is another computer's recording.
String? firstDivecomputerFile(Iterable<String> names) {
  String? first;
  int? firstIndex;
  for (final name in names) {
    final index = divecomputerIndex(name);
    if (index == null) continue;
    if (firstIndex == null ||
        index < firstIndex ||
        index == firstIndex && name.compareTo(first!) < 0) {
      first = name;
      firstIndex = index;
    }
  }
  return first;
}

int? _numbered(RegExp re, String name) {
  final m = re.firstMatch(name);
  if (m == null) return null;
  return m[1] == null ? 0 : int.tryParse(m[1]!);
}
