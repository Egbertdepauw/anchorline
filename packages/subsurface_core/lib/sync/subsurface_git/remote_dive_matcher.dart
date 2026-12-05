/// Which remote Subsurface dive a local dive is. Pure Dart.
library;

import '../../shearwater/parser/hardware.dart' show kShearwaterVendor;
import 'subsurface_model.dart';

/// Two start times this many seconds apart or less are the same dive.
const int kSameDiveWindowSeconds = 60;

/// The brand a stored row stands for. A NULL vendor reads as Shearwater on a
/// download and as null ("any brand") on a Subsurface copy from before phase
/// 1 (`parser_version == -1`).
String? effectiveVendor(String? dcVendor, int parserVersion) =>
    dcVendor ??
    (parserVersion == kSubsurfaceImportedParserVersion
        ? null
        : kShearwaterVendor);

final class RemoteRecording {
  final String? vendor;
  final int serial;
  const RemoteRecording({required this.vendor, required this.serial});
}

final class LocalDiveKey {
  final String id;
  final String? vendor;
  final int serial;
  final int startTime;
  final bool deleted;
  const LocalDiveKey({
    required this.id,
    required this.vendor,
    required this.serial,
    required this.startTime,
    this.deleted = false,
  });
}

sealed class RemoteMatch {
  const RemoteMatch();
}

final class NoMatch extends RemoteMatch {
  const NoMatch();
}

final class Matched extends RemoteMatch {
  final int index;
  const Matched(this.index);
}

final class Ambiguous extends RemoteMatch {
  const Ambiguous();
}

/// One result per local id, deleted locals included. [remotes] carries the
/// start time and every recording of each remote dive.
///
/// A recording fits when the local serial is one of its
/// [subsurfaceSerialForms]. With equal start times that is enough: a
/// Subsurface copy can carry another vendor name for the same computer (such
/// as `Perdix` for a Perdix 2), so the vendor can't veto it. Up to
/// [kSameDiveWindowSeconds] apart it also needs equal vendors (or none
/// locally), a recording vendor and a serial other than 0, since without
/// those the serial and the clock are too weak to call two dives one.
///
/// Wrong in one direction pushes a dive twice, in the other writes into
/// someone else's dive, so doubt gives [Ambiguous]: two or more best
/// candidates, or a remote that is the best candidate of two locals.
Map<String, RemoteMatch> matchRemoteDives({
  required List<LocalDiveKey> locals,
  required List<({int startTime, List<RemoteRecording> recordings})> remotes,
}) {
  final best = {
    for (final MapEntry(:key, :value) in _candidates(locals, remotes).entries)
      key: value.exact.isNotEmpty ? value.exact : value.near,
  };

  final claims = <int, int>{};
  for (final set in best.values) {
    for (final i in set) {
      claims[i] = (claims[i] ?? 0) + 1;
    }
  }

  return {
    for (final l in locals)
      l.id: switch (best[l.id]!) {
        final s when s.isEmpty => const NoMatch(),
        final s when s.length == 1 && claims[s.first] == 1 =>
          Matched(s.first),
        _ => const Ambiguous(),
      },
  };
}

/// The indexes of [remotes] that at least one local fits, exactly or within
/// [kSameDiveWindowSeconds], by the fit rule of [matchRemoteDives]. For
/// Import, which never takes a dive it isn't sure is new, so here two sides
/// without a serial also fit within the window when the vendors do.
///
/// An exact candidate doesn't free the ones within the window, so the answer
/// for a remote doesn't depend on the other remotes and is the same on every
/// run. The cost: a second, real dive from one computer that starts within
/// the window of a stored one counts as stored, so it is never imported.
Set<int> fittingRemotes({
  required List<LocalDiveKey> locals,
  required List<({int startTime, List<RemoteRecording> recordings})> remotes,
}) =>
    {
      for (final c in _candidates(locals, remotes).values) ...[
        ...c.exact,
        ...c.near,
        ...c.noSerial,
      ],
    };

typedef _Candidates = ({Set<int> exact, Set<int> near, Set<int> noSerial});

/// The remotes each local fits, by local id: at its own start time, within
/// the window of it, and within the window with no serial on either side.
Map<String, _Candidates> _candidates(
  List<LocalDiveKey> locals,
  List<({int startTime, List<RemoteRecording> recordings})> remotes,
) {
  // Per serial form, sorted by start time, so a local looks only at the
  // window around its own start: one computer can have thousands of dives.
  final bySerial = <int, List<(int, int, RemoteRecording)>>{};
  for (var i = 0; i < remotes.length; i++) {
    for (final r in remotes[i].recordings) {
      for (final s in subsurfaceSerialForms(r.vendor, r.serial)) {
        (bySerial[s] ??= []).add((remotes[i].startTime, i, r));
      }
    }
  }
  for (final list in bySerial.values) {
    list.sort((a, b) => a.$1.compareTo(b.$1));
  }

  final out = <String, _Candidates>{};
  for (final l in locals) {
    final exact = <int>{};
    final near = <int>{};
    final noSerial = <int>{};
    final list = bySerial[l.serial] ?? const <(int, int, RemoteRecording)>[];
    var lo = 0, hi = list.length;
    final from = l.startTime - kSameDiveWindowSeconds;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (list[mid].$1 < from) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    for (var k = lo; k < list.length; k++) {
      final (start, i, r) = list[k];
      final gap = (start - l.startTime).abs();
      if (gap > kSameDiveWindowSeconds) break;
      if (gap == 0) {
        exact.add(i);
      } else if (r.vendor != null &&
          (l.vendor == null || l.vendor == r.vendor)) {
        if (l.serial != 0 && r.serial != 0) {
          near.add(i);
        } else {
          noSerial.add(i);
        }
      }
    }
    out[l.id] = (exact: exact, near: near, noSerial: noSerial);
  }
  return out;
}
