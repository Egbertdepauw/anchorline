import 'package:ccrlogger/data/db/dive_columns.dart';
import 'package:ccrlogger/sync/cloud/powersync_schema.dart';
import 'package:flutter_test/flutter_test.dart';

/// Schema columns an import deliberately doesn't write, per table. A column
/// belongs here only when something other than the import owns it (a field the
/// user fills in, for example); say which next to it. Anything else goes in
/// `lib/data/db/dive_columns.dart`.
///
/// Empty today: an import names every column, also the ones that start as
/// NULL (`subsurface_uploaded_at`, `deleted_at`) and the sync metadata.
const _notWrittenOnImport = <String, Set<String>>{
  'dives': {},
  'dive_samples': {},
};

void main() {
  /// The column names a new row of each table is inserted with.
  final written = {
    'dives': diveRow(
      id: '',
      ownerId: null,
      content: {for (final c in diveColumns) c.name: null},
      parserVersion: 0,
      importedAtSeconds: 0,
      subsurfaceUploadedAt: null,
      deletedAt: null,
      matchCandidatesJson: null,
    ).keys.toSet(),
    'dive_samples': samplesRow(
      diveId: '',
      ownerId: null,
      content: {for (final c in sampleColumns) c.name: null},
      parserVersion: null,
      dcFamily: null,
      nowMs: 0,
    ).keys.toSet(),
  };

  for (final MapEntry(key: table, value: columns) in written.entries) {
    test('every $table column of the PowerSync schema has a source', () {
      final declared = {
        // PowerSync adds the id column itself.
        'id',
        for (final c in appSchema.tables.firstWhere((t) => t.name == table).columns)
          c.name,
      };
      final exempt = _notWrittenOnImport[table]!;

      expect(declared.difference(columns).difference(exempt), isEmpty,
          reason: 'declared for $table but stored as NULL by every writer: add '
              'it to dive_columns.dart or to _notWrittenOnImport');
      expect(columns.difference(declared), isEmpty,
          reason: 'written to $table but not in the PowerSync schema');
      expect(exempt.difference(declared.difference(columns)), isEmpty,
          reason: 'stale entry in _notWrittenOnImport');
    });
  }

  test('no column is defined twice', () {
    for (final names in [
      [for (final c in diveColumns) c.name],
      [for (final c in sampleColumns) c.name],
    ]) {
      expect(names.toSet(), hasLength(names.length));
    }
  });
}
