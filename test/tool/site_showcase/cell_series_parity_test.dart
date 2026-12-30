// ignore_for_file: avoid_relative_lib_imports

import 'dart:convert';
import 'dart:typed_data';

import 'package:ccrlogger/data/db/database.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:subsurface_core/data/sample_codec/column_packer.dart';

import '../../../tool/site_showcase/lib/cell_series.dart' as tool;
import '../../_helpers/powersync_test_helper.dart';
import 'test_support.dart';

/// The website must show the numbers the app shows: the same samples through
/// the DAO and through the showcase tool give the same series.
void main() {
  // Just under the limits, next to samples exactly on them.
  const depth = [0.0, 0.5, 0.999, 1.0, 20.0, 45.3, 0.3];
  const dives = <String, List<List<double>>>{
    'typical': [
      [10.1, 11.7, 9.3, 40.0, 52.4, 61.9, 12.2],
      [5.0, 4.999, 5.001, 39.0, 50.0, 60.7, 0.0],
      [9.9, 10.3, 10.7, 41.1, 55.5, 63.3, 11.1],
    ],
    'peak-only': [
      [2.0, 3.0, 4.9, 48.0, 50.0, 60.0, 1.0],
      [0.0, 0.0, 0.0, 5.0, 0.0, 0.0, 0.0],
      [4.0, 4.0, 4.0, 4.0, 4.0, 70.1, 4.0],
    ],
    'no-reading': [
      [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0],
      [4.9, 4.9, 4.9, 4.9, 4.9, 4.9, 4.9],
      [-1.0, 0.0, 1.0, 2.0, 3.0, 4.0, 0.0],
    ],
    'surface-peak': [
      [33.3, 11.1, 10.0, 9.0, 8.0, 7.0, 6.0],
      [12.3, 12.3, 12.3, 12.3, 12.3, 12.3, 12.3],
      [5.0, 5.0, 5.0, 5.0, 5.0, 5.0, 5.0],
    ],
  };

  late AppDatabase db;
  late EquipmentDaoTestRig rig;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    rig = await openEquipmentDaoForTest(db);
  });

  tearDown(() => db.close());

  String pack(List<double> column) =>
      base64Encode(ColumnPacker.packFloat32(Float32List.fromList(column)));

  for (final slot in [1, 2, 3]) {
    test('slot $slot: the app and the website tool give the same series',
        () async {
      final toolDives = <tool.DiveSamples>[];
      var day = 1;
      for (final MapEntry(key: id, value: cells) in dives.entries) {
        final start = DateTime.utc(2026, 1, day++, 10);
        final startSeconds = start.millisecondsSinceEpoch ~/ 1000;
        await rig.ps.execute(
          'INSERT INTO dives (id, start_time) VALUES (?, ?)',
          [id, startSeconds],
        );
        await rig.ps.execute(
          'INSERT INTO dive_samples (id, sample_count, depth_blob, '
          'cell_mv0_blob, cell_mv1_blob, cell_mv2_blob) '
          'VALUES (?, ?, ?, ?, ?, ?)',
          [id, depth.length, pack(depth), for (final c in cells) pack(c)],
        );
        toolDives.add((
          diveId: id,
          date: start,
          samples: makeSampleSet(
            diveId: id,
            intervalMs: 1000,
            depth: depth,
            cell0: cells[0],
            cell1: cells[1],
            cell2: cells[2],
          ),
        ));
      }
      final cellId = await rig.dao.addCell(slot: slot);

      final app = await rig.dao.mvSeriesForCell(cellId);
      final website = tool.mvSeriesForSlot(toolDives, slot - 1);

      // Exact, not closeTo: both must run the same arithmetic.
      expect([for (final p in app.surface) (p.diveId, p.mv)],
          [for (final p in website.surface) (p.diveId, p.mv)]);
      expect([for (final p in app.peak) (p.diveId, p.mv)],
          [for (final p in website.peak) (p.diveId, p.mv)]);
      expect(app.surface, isNotEmpty);
      expect(app.peak.length, greaterThan(app.surface.length));
    });
  }
}
