/// Resolves the bailout carry list of a dive from the gas mixes linked to
/// Bailout, Stage and Travel cylinders plus the stored carry rows (#404).
/// Pure Dart: both Dive Detail tabs call it, so they cannot disagree.
library;

import 'dart:math' show min;

import 'package:subsurface_core/data/models/dive.dart'
    show DiveGasMix, DiveTank;
import 'package:subsurface_core/shearwater/parser/constants.dart' show DiveMode;

/// [DiveMode.isCcr] for the raw mode of a dive row. A null or unknown value
/// is not CCR.
bool isCcrDiveMode(int? mode) =>
    mode != null && DiveMode.fromValue(mode).isCcr;

/// Modes that are surely open circuit: OC technical, OC recreational and
/// Avelo. Gauge, ppO2 and freedive are left out on purpose, as is null or an
/// unknown value: a rebreather diver can log in those modes, and Dive Detail
/// hides the bailout parts only where there is no loop to bail out from (#407).
bool isOpenCircuitDiveMode(int? mode) => const {1, 6, 12}.contains(mode);

enum CarryFillSource { transmitter, workingPressure, edited, manual }

enum CarryKind { linked, manual }

/// The cylinder fields the resolver needs, so it runs without a database.
class CarryCylinder {
  final String id;
  final String label;

  /// Free text from `cylinders.role`: 'bailout', 'stage', 'travel', ...
  final String role;
  final int? bailoutOrder;
  final int workingPressureBar;
  final bool isDeleted;

  const CarryCylinder({
    required this.id,
    required this.label,
    required this.role,
    this.bailoutOrder,
    required this.workingPressureBar,
    this.isDeleted = false,
  });
}

/// A `dive_bailout_carry` row.
class CarryStoredRow {
  final String id;
  final String cylinderId;
  final String gasMix;
  final int? fillPressureBar;
  final int bailoutOrder;

  /// null = row the diver added by hand; 'mix' = override of a linked row.
  final String? origin;
  final bool isDeleted;

  const CarryStoredRow({
    required this.id,
    required this.cylinderId,
    required this.gasMix,
    this.fillPressureBar,
    required this.bailoutOrder,
    this.origin,
    this.isDeleted = false,
  });
}

class ResolvedCarry {
  final String cylinderId;
  final String cylinderLabel;

  /// `O2` or `O2/He`, as `parseCarryGasMix` reads it.
  final String gasMix;

  /// Null only for a manual row on a cylinder that no longer exists.
  final int? fillBar;
  final CarryFillSource fillSource;
  final int order;
  final CarryKind kind;

  /// Id of the stored row behind this one (manual row or override), if any.
  final String? storedRowId;

  /// Linked mixes with different O2 or He point at this cylinder.
  final bool mixConflict;

  const ResolvedCarry({
    required this.cylinderId,
    required this.cylinderLabel,
    required this.gasMix,
    required this.fillBar,
    required this.fillSource,
    required this.order,
    required this.kind,
    this.storedRowId,
    this.mixConflict = false,
  });
}

const _roleRank = {'bailout': 0, 'stage': 1, 'travel': 2};

// O2 and He are rounded separately on some imports (12.5/87.5 → 13/88), and
// parseCarryGasMix rejects a sum over 100.
String _gasString(DiveGasMix m) {
  final he = min(m.heliumPercent, 100 - m.oxygenPercent);
  return he > 0 ? '${m.oxygenPercent}/$he' : '${m.oxygenPercent}';
}

int _byLabel(CarryCylinder a, CarryCylinder b) {
  final c = a.label.toLowerCase().compareTo(b.label.toLowerCase());
  return c != 0 ? c : a.id.compareTo(b.id);
}

/// [cylinderByMix] maps a gas mix index to its linked cylinder id.
/// [mappedCylinderIds] maps a transmitter slot to a cylinder id (the
/// per-computer `pressure_mappings`).
List<ResolvedCarry> resolveBailoutCarry({
  required int? diveMode,
  required List<DiveGasMix> gasMixes,
  required Map<int, String?> cylinderByMix,
  required List<CarryCylinder> cylinders,
  required List<CarryStoredRow> storedRows,
  required List<DiveTank> tanks,
  required Map<int, String> mappedCylinderIds,
}) {
  final byId = {for (final c in cylinders) c.id: c};
  final stored = <String, CarryStoredRow>{};
  for (final r in storedRows) {
    if (r.isDeleted) continue;
    final prev = stored[r.cylinderId];
    // A manual row wins over an override on the same cylinder.
    if (prev == null || (prev.origin != null && r.origin == null)) {
      stored[r.cylinderId] = r;
    }
  }

  // Lowest mix index first, so the first mix seen for a cylinder wins.
  final linkedMixes = <String, List<DiveGasMix>>{};
  if (isCcrDiveMode(diveMode)) {
    final indexes = cylinderByMix.keys.toList()..sort();
    for (final i in indexes) {
      final cylId = cylinderByMix[i];
      if (cylId == null || i < 0 || i >= gasMixes.length) continue;
      final cyl = byId[cylId];
      if (cyl == null ||
          cyl.isDeleted ||
          !_roleRank.containsKey(cyl.role.toLowerCase())) {
        continue;
      }
      linkedMixes.putIfAbsent(cylId, () => []).add(gasMixes[i]);
    }
  }

  final derived = linkedMixes.keys.map((id) => byId[id]!).toList()
    ..sort((a, b) {
      final r = _roleRank[a.role.toLowerCase()]!
          .compareTo(_roleRank[b.role.toLowerCase()]!);
      if (r != 0) return r;
      final an = a.bailoutOrder, bn = b.bailoutOrder;
      if (an != null && bn != null && an != bn) return an.compareTo(bn);
      if (an != null && bn == null) return -1;
      if (an == null && bn != null) return 1;
      return _byLabel(a, b);
    });

  int? transmitterFill(String cylinderId) {
    // The first mapped tank only: one that logged no start pressure means
    // the transmitter didn't see this fill, not that another one did.
    for (final t in tanks) {
      if (mappedCylinderIds[t.slot] != cylinderId) continue;
      final bar = t.beginPressureBar.round();
      return bar > 0 ? bar : null;
    }
    return null;
  }

  // Final sort: the row's order, then derived-before-manual in build order.
  final out = <({ResolvedCarry row, int rank})>[];
  var rank = 0;

  for (final cyl in derived) {
    final row = stored[cyl.id];
    if (row != null && row.origin == null) continue; // the manual row wins
    final mixes = linkedMixes[cyl.id]!;
    final mix = mixes.first;
    final conflict = mixes.any((m) =>
        m.oxygenPercent != mix.oxygenPercent ||
        m.heliumPercent != mix.heliumPercent);
    final tx = transmitterFill(cyl.id);
    var fill = tx ?? cyl.workingPressureBar;
    var source = tx != null
        ? CarryFillSource.transmitter
        : CarryFillSource.workingPressure;
    var order = rank + 1;
    if (row != null) {
      order = row.bailoutOrder;
      if (row.fillPressureBar != null) {
        fill = row.fillPressureBar!;
        source = CarryFillSource.edited;
      }
    }
    out.add((
      row: ResolvedCarry(
        cylinderId: cyl.id,
        cylinderLabel: cyl.label,
        gasMix: _gasString(mix),
        fillBar: fill,
        fillSource: source,
        order: order,
        kind: CarryKind.linked,
        storedRowId: row?.id,
        mixConflict: conflict,
      ),
      rank: rank++,
    ));
  }

  final manualRows = stored.values.where((r) => r.origin == null).toList()
    ..sort((a, b) => a.id.compareTo(b.id));
  for (final r in manualRows) {
    final cyl = byId[r.cylinderId];
    out.add((
      row: ResolvedCarry(
        cylinderId: r.cylinderId,
        cylinderLabel: cyl?.label ?? '',
        gasMix: r.gasMix,
        fillBar: r.fillPressureBar ?? cyl?.workingPressureBar,
        fillSource: CarryFillSource.manual,
        order: r.bailoutOrder,
        kind: CarryKind.manual,
        storedRowId: r.id,
      ),
      rank: rank++,
    ));
  }

  out.sort((a, b) {
    final o = a.row.order.compareTo(b.row.order);
    return o != 0 ? o : a.rank.compareTo(b.rank);
  });
  return [for (final e in out) e.row];
}
