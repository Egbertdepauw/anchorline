/// Notifier for the dive detail screen.
///
/// Manages sample loading and crosshair position.
/// Trace visibility is owned by [SettingsNotifier].
library;

import 'package:flutter/foundation.dart';
import '../../data/db/database.dart';
import '../../data/db/dive_dao.dart';
import '../../data/db/equipment_dao.dart';
import '../../data/dive_clock.dart';
import 'package:subsurface_core/data/models/sample_set.dart';
import 'package:subsurface_core/shearwater/parser/hardware.dart'
    show kShearwaterVendor;

/// ChangeNotifier backing the dive detail screen.
///
/// Provides:
/// - Lazy sample loading from [DiveDao].
/// - Crosshair index for the profile chart scrubber.
class DiveDetailNotifier extends ChangeNotifier {
  final Dive dive;
  final DiveDao _dao;
  final EquipmentDao? _equipmentDao;

  SampleSet? _samples;
  Map<int, OxygenCell> _activeCells = const {};
  Map<int, Cylinder> _mappedCylinders = const {};
  int? _crosshairIndex;
  bool _loading = false;
  bool _disposed = false;

  /// The loaded sample data, or `null` if [loadSamples] has not completed.
  SampleSet? get samples => _samples;

  /// Slot-keyed map of cells that were active at [dive.startTime].
  Map<int, OxygenCell> get activeCells => _activeCells;

  /// Channel-keyed cylinders mapped via [PressureMappings] for this dive's
  /// dive computer. Empty when no mappings exist.
  Map<int, Cylinder> get mappedCylinders => _mappedCylinders;

  /// Current crosshair sample index, or `null` when no crosshair is active.
  int? get crosshairIndex => _crosshairIndex;

  /// `true` while [loadSamples] is in flight.
  bool get loading => _loading;

  final SampleSet? _preloadedSamples;

  DiveDetailNotifier({
    required this.dive,
    required DiveDao dao,
    EquipmentDao? equipmentDao,
    SampleSet? preloadedSamples,
  })  : _dao = dao,
        _equipmentDao = equipmentDao,
        _preloadedSamples = preloadedSamples;

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  /// Load samples from the database and notify listeners.
  Future<void> loadSamples() async {
    if (_disposed) return;
    _loading = true;
    notifyListeners();
    try {
      final samples = _preloadedSamples ?? await _dao.getSamples(dive.id);
      if (_disposed) return;
      // Kept even when the equipment reads below fail: the profile can be
      // shown without them.
      _samples = samples;
      if (_equipmentDao != null) {
        final activeCells = await _equipmentDao.activeCellsAt(
          diveStartAsLocal(dive.startTime),
        );
        if (_disposed) return;
        final mappedCylinders = await _loadMappedCylinders(
            _equipmentDao, dive.dcVendor ?? kShearwaterVendor, dive.dcSerial);
        if (_disposed) return;
        _activeCells = activeCells;
        _mappedCylinders = mappedCylinders;
      }
    } catch (_) {
      // Leaving the screen can close the database under a pending read. The
      // result is discarded then anyway; a failure while live is rethrown.
      if (_disposed) return;
      rethrow;
    } finally {
      if (!_disposed) {
        _loading = false;
        notifyListeners();
      }
    }
  }

  static Future<Map<int, Cylinder>> _loadMappedCylinders(
      EquipmentDao dao, String dcVendor, int dcSerial) async {
    final dc = await dao.getDiveComputer(vendor: dcVendor, serial: dcSerial);
    if (dc == null) return const {};
    final mappings = await dao.listPressureMappings(dc.id);
    final out = <int, Cylinder>{};
    for (final m in mappings) {
      final cylId = m.cylinderId;
      if (cylId == null) continue;
      final c = await dao.getCylinder(cylId);
      if (c == null || c.deletedAt != null) continue;
      out[m.channelIndex] = c;
    }
    return out;
  }

  /// Set the crosshair to [index] and notify listeners.
  void setCrosshairIndex(int index) {
    _crosshairIndex = index;
    notifyListeners();
  }

  /// Clear the crosshair and notify listeners.
  void clearCrosshair() {
    _crosshairIndex = null;
    notifyListeners();
  }
}
