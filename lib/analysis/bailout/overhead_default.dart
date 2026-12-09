/// The overhead switch's per-site default (#417, spec 2.2). Pure Dart.
library;

/// One earlier dive whose overhead switch was set, as the DAO reads it.
typedef OverheadCandidate = ({
  String? siteName,
  int startTime, // Unix seconds, dives.start_time of the annotated dive
  bool overhead,
});

/// A site name as compared across dives: trimmed, case-insensitive. Null for
/// a missing or blank name, which never matches anything.
String? normalizedSiteKey(String? siteName) {
  final k = siteName?.trim().toLowerCase();
  return (k == null || k.isEmpty) ? null : k;
}

/// The overhead switch in force for a dive.
///
/// A stored value ([stored] non-null) always wins. Otherwise the value of the
/// most recent dive in [candidates] that started before [startTime] and has
/// the same site; otherwise false. [candidates] may hold any dives; later
/// ones and other sites are ignored here, so the caller needn't filter them.
bool resolveOverhead({
  required bool? stored,
  required String? siteName,
  required int startTime,
  required Iterable<OverheadCandidate> candidates,
}) {
  if (stored != null) return stored;
  final key = normalizedSiteKey(siteName);
  if (key == null) return false;
  OverheadCandidate? best;
  for (final c in candidates) {
    if (c.startTime >= startTime) continue;
    if (normalizedSiteKey(c.siteName) != key) continue;
    if (best == null || c.startTime > best.startTime) best = c;
  }
  return best?.overhead ?? false;
}
