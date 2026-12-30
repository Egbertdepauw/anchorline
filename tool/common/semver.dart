/// The one `X.Y.Z` parser of the tools. `dart:` libraries only, and imported
/// by relative path, so `dart tool/...` keeps working from any directory.
library;

/// What a version looks like: exactly `X.Y.Z`, digits only.
final RegExp versionPattern = RegExp(r'^(\d+)\.(\d+)\.(\d+)$');

/// A version `major.minor.patch`.
class SemVer implements Comparable<SemVer> {
  const SemVer(this.major, this.minor, this.patch);

  final int major;
  final int minor;
  final int patch;

  /// Returns null for anything that isn't exactly `X.Y.Z`, or has a component
  /// too large for an int.
  static SemVer? tryParse(String text) {
    final m = versionPattern.firstMatch(text);
    if (m == null) return null;
    final major = int.tryParse(m.group(1)!);
    final minor = int.tryParse(m.group(2)!);
    final patch = int.tryParse(m.group(3)!);
    if (major == null || minor == null || patch == null) return null;
    return SemVer(major, minor, patch);
  }

  /// Parses a release tag such as `v1.2.0`. Returns null for anything that
  /// isn't exactly `vX.Y.Z` (`v1.4`, `v2.0.0-beta`, `release-1`, ...).
  static SemVer? parseTag(String tag) =>
      tag.startsWith('v') ? tryParse(tag.substring(1)) : null;

  /// The version without the leading `v`, e.g. `1.2.0`.
  String get name => '$major.$minor.$patch';

  /// Numeric comparison per component, so 1.10.0 is higher than 1.9.0.
  @override
  int compareTo(SemVer other) {
    if (major != other.major) return major.compareTo(other.major);
    if (minor != other.minor) return minor.compareTo(other.minor);
    return patch.compareTo(other.patch);
  }

  @override
  bool operator ==(Object other) =>
      other is SemVer &&
      other.major == major &&
      other.minor == minor &&
      other.patch == patch;

  @override
  int get hashCode => Object.hash(major, minor, patch);

  @override
  String toString() => name;
}
