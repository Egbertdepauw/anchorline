import 'package:drift/drift.dart' show Value;

import '../../data/db/database.dart';
import '../../data/db/equipment_dao.dart';
import 'watched_list_notifier.dart';

class DiveComputersNotifier extends WatchedListNotifier<DiveComputer> {
  final EquipmentDao _dao;

  DiveComputersNotifier(this._dao)
      : super(_dao.watchDiveComputers(), announcesLoading: true);

  List<DiveComputer> get computers => items;

  @override
  Future<List<DiveComputer>> fetch() => _dao.listDiveComputers();

  Future<void> setNickname(String id, String? nickname) async {
    await _dao.setComputerNickname(id, nickname);
    await load();
  }

  List<PressureMapping> _mappings = [];
  List<PressureMapping> get mappings => List.unmodifiable(_mappings);

  Future<void> loadMappings(String diveComputerId) async {
    if (isDisposed) return;
    final list = await _dao.listPressureMappings(diveComputerId);
    if (isDisposed) return;
    _mappings = list;
    notifyListeners();
  }

  Future<void> setMapping(
    String diveComputerId,
    int channelIndex,
    String? cylinderId,
  ) async {
    await _dao.setPressureMapping(
      diveComputerId: diveComputerId,
      channelIndex: channelIndex,
      cylinderId: cylinderId,
    );
    await loadMappings(diveComputerId);
  }
}

class CellsNotifier extends WatchedListNotifier<OxygenCell> {
  final EquipmentDao _dao;

  CellsNotifier(this._dao)
      : super(_dao.watchOxygenCells(), announcesLoading: true);

  List<OxygenCell> get cells => items;

  @override
  Future<List<OxygenCell>> fetch() => _dao.listCells();

  Future<String> addCell({
    required int slot,
    String? label,
    DateTime? installedDate,
    String? notes,
  }) async {
    final id = await _dao.addCell(
      slot: slot,
      label: label,
      installedDate: installedDate,
      notes: notes,
    );
    await load();
    return id;
  }

  Future<void> updateCell(
    String id, {
    int? slot,
    String? label,
    Value<DateTime?>? installedDate,
    String? notes,
  }) async {
    await _dao.updateCell(
      id,
      slot: slot,
      label: label,
      installedDate: installedDate,
      notes: notes,
    );
    await load();
  }

  Future<void> retire(String id) async {
    await _dao.retireCell(id, retiredAt: DateTime.now());
    await load();
  }

  Future<bool> deleteIfUnused(String id) async {
    final ok = await _dao.deleteCellIfUnused(id);
    await load();
    return ok;
  }
}

/// A scrubber pack with the time its dives add up to.
typedef ScrubberPackUse = ({ScrubberSession session, int usedMinutes});

class ScrubberSessionsNotifier extends WatchedListNotifier<ScrubberPackUse> {
  final EquipmentDao _dao;

  ScrubberSessionsNotifier(this._dao) : super(_dao.watchScrubberSessions());

  List<ScrubberPackUse> get packs => items;

  @override
  Future<List<ScrubberPackUse>> fetch() async => [
        for (final s in await _dao.listScrubberSessions())
          (
            session: s,
            usedMinutes: await _dao.accumulatedMinutesForSession(s.id),
          ),
      ];

  Future<String> addPack({
    required DateTime startedDate,
    String? mediaType,
    String? notes,
  }) async {
    final id = await _dao.addScrubberSession(
      startedDate: startedDate,
      mediaType: mediaType,
      notes: notes,
    );
    await load();
    return id;
  }

  Future<void> updatePack(
    String id, {
    DateTime? startedDate,
    String? mediaType,
    String? notes,
  }) async {
    await _dao.updateScrubberSession(
      id,
      startedDate: startedDate,
      mediaType: mediaType,
      notes: notes,
    );
    await load();
  }

  Future<void> closePack(String id, {required DateTime endedAt}) async {
    await _dao.closeScrubberSession(id, endedAt: endedAt);
    await load();
  }

  Future<void> deletePack(String id) async {
    await _dao.deleteScrubberSession(id);
    await load();
  }
}

class CylindersNotifier extends WatchedListNotifier<Cylinder> {
  final EquipmentDao _dao;

  CylindersNotifier(this._dao) : super(_dao.watchCylinders());

  List<Cylinder> get cylinders => items;

  @override
  Future<List<Cylinder>> fetch() => _dao.listCylinders();

  Future<String> add({
    required String label,
    required String role,
    int? bailoutOrder,
    required double volumeLiters,
    required int workingPressureBar,
    String? notes,
  }) async {
    final id = await _dao.addCylinder(
      label: label,
      role: role,
      bailoutOrder: bailoutOrder,
      volumeLiters: volumeLiters,
      workingPressureBar: workingPressureBar,
      notes: notes,
    );
    await load();
    return id;
  }

  Future<void> update(
    String id, {
    String? label,
    String? role,
    int? bailoutOrder,
    double? volumeLiters,
    int? workingPressureBar,
    String? notes,
  }) async {
    await _dao.updateCylinder(
      id,
      label: label,
      role: role,
      bailoutOrder: bailoutOrder,
      volumeLiters: volumeLiters,
      workingPressureBar: workingPressureBar,
      notes: notes,
    );
    await load();
  }

  Future<void> softDelete(String id) async {
    await _dao.softDeleteCylinder(id);
    await load();
  }

  Future<void> seedStandard() async {
    await _dao.seedStandardCcrCylinders();
    await load();
  }
}
