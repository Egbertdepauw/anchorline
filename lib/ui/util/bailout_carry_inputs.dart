/// Turns the app's rows (Drift `Cylinder`s, `dive_bailout_carry` rows, the
/// dive's tanks and the per-computer pressure mappings) into the inputs of
/// `resolveBailoutCarry` (#404). Dive Detail's Equipment tab and its bailout
/// check both go through [resolveDiveCarry], so they cannot disagree.
library;

import 'package:subsurface_core/data/models/dive.dart'
    show DiveGasMix, DiveTank;

import '../../analysis/bailout/bailout_carry_resolver.dart';
import '../../data/db/database.dart';
import '../../data/db/equipment_dao.dart';

/// What [loadDiveCarryRows] reads from the database.
class DiveCarryRows {
  /// Live cylinders plus any soft-deleted ones a stored row still points at.
  final List<Cylinder> cylinders;

  /// Live `dive_bailout_carry` rows (manual rows and overrides).
  final List<DiveBailoutCarryData> stored;

  const DiveCarryRows({this.cylinders = const [], this.stored = const []});
}

/// Reads the carry rows of [diveId] (pass `annotationsDiveId`, principle 5).
Future<DiveCarryRows> loadDiveCarryRows(
    EquipmentDao dao, String diveId) async {
  final cylinders = await dao.listCylinders();
  final joined = await dao.listBailoutCarryWithCylinders(diveId);
  final known = {for (final c in cylinders) c.id};
  return DiveCarryRows(
    cylinders: [
      ...cylinders,
      // A manual row on a since-deleted cylinder still shows, as before.
      for (final j in joined)
        if (known.add(j.cylinder.id)) j.cylinder,
    ],
    stored: [for (final j in joined) j.carry],
  );
}

/// Resolved carry rows plus the cylinder behind each, for volumes and labels.
class DiveCarry {
  final List<ResolvedCarry> rows;
  final Map<String, Cylinder> cylinderById;

  const DiveCarry(this.rows, this.cylinderById);
}

/// [cylinderByMix] should be the live `DiveAnnotationsNotifier.cylinderByMix`
/// (unsaved dropdown edits included). [mappedCylinders] is the
/// `pressure_mappings` link of the dive's computer, by transmitter slot.
DiveCarry resolveDiveCarry({
  required int? diveMode,
  required List<DiveGasMix> gasMixes,
  required Map<int, String?> cylinderByMix,
  required DiveCarryRows data,
  required List<DiveTank> tanks,
  required Map<int, Cylinder> mappedCylinders,
}) {
  final rows = resolveBailoutCarry(
    diveMode: diveMode,
    gasMixes: gasMixes,
    cylinderByMix: cylinderByMix,
    cylinders: [
      for (final c in data.cylinders)
        CarryCylinder(
          id: c.id,
          label: c.label,
          role: c.role,
          bailoutOrder: c.bailoutOrder,
          workingPressureBar: c.workingPressureBar,
          isDeleted: c.deletedAt != null,
        ),
    ],
    storedRows: [
      for (final r in data.stored)
        CarryStoredRow(
          id: r.id,
          cylinderId: r.cylinderId,
          gasMix: r.gasMix,
          fillPressureBar: r.fillPressureBar,
          bailoutOrder: r.bailoutOrder,
          origin: r.origin,
          isDeleted: r.deletedAt != null,
        ),
    ],
    tanks: tanks,
    mappedCylinderIds: {
      for (final e in mappedCylinders.entries) e.key: e.value.id,
    },
  );
  return DiveCarry(rows, {for (final c in data.cylinders) c.id: c});
}
