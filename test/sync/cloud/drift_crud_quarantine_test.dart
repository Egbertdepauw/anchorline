import 'package:ccrlogger/data/db/database.dart';
import 'package:ccrlogger/sync/cloud/drift_crud_quarantine.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:powersync/powersync.dart' show CrudEntry, UpdateType;

void main() {
  late AppDatabase db;
  late DriftCrudQuarantine quarantine;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    quarantine = DriftCrudQuarantine(db);
  });

  tearDown(() => db.close());

  test('records a permanently-rejected op and counts it', () async {
    expect(await quarantine.count(), 0);

    await quarantine.record(
      CrudEntry(7, UpdateType.put, 'dive_samples', 'dive-1', null, {'b': 1}),
      Exception('413 oversized'),
    );

    expect(await quarantine.count(), 1);
    final row = await db.select(db.syncQuarantine).getSingle();
    expect(row.opClientId, 7);
    expect(row.opType, 'put');
    expect(row.targetTable, 'dive_samples');
    expect(row.rowId, 'dive-1');
    expect(row.opData, contains('"b":1'));
    expect(row.error, contains('413'));
  });

  test('count reflects multiple quarantined ops', () async {
    await quarantine.record(
      CrudEntry(1, UpdateType.put, 'dive_samples', 'd1', null, {'b': 1}),
      Exception('e1'),
    );
    await quarantine.record(
      CrudEntry(2, UpdateType.delete, 'dives', 'd2', null, null),
      Exception('e2'),
    );
    expect(await quarantine.count(), 2);

    // A delete op carries no payload.
    final del = await (db.select(db.syncQuarantine)
          ..where((t) => t.rowId.equals('d2')))
        .getSingle();
    expect(del.opData, isNull);
  });

  test('recording the same op twice keeps one row (#343)', () async {
    final op =
        CrudEntry(9, UpdateType.put, 'dive_samples', 'dive-9', null, {'b': 1});
    await quarantine.record(op, Exception('first'));
    await quarantine.record(op, Exception('second'));

    expect(await quarantine.count(), 1);
    final row = await db.select(db.syncQuarantine).getSingle();
    expect(row.error, contains('first'), reason: 'the first record is kept');
  });

  test('list returns the entries in op order', () async {
    await quarantine.record(
        CrudEntry(5, UpdateType.put, 'cylinders', 'c5', null, {'a': 1}),
        Exception('e5'));
    await quarantine.record(
        CrudEntry(2, UpdateType.delete, 'cylinders', 'c2', null, null),
        Exception('e2'));

    final entries = await quarantine.list();
    expect(entries.map((e) => e.opClientId), [2, 5]);
  });

  test('delete removes one entry', () async {
    await quarantine.record(
        CrudEntry(1, UpdateType.put, 'cylinders', 'c1', null, {'a': 1}),
        Exception('e1'));
    await quarantine.record(
        CrudEntry(2, UpdateType.put, 'cylinders', 'c2', null, {'a': 1}),
        Exception('e2'));
    final first = (await quarantine.list()).first;

    await quarantine.delete(first.id);

    expect((await quarantine.list()).map((e) => e.opClientId), [2]);
  });

  test('record stores the account the op belongs to', () async {
    await quarantine.record(
        CrudEntry(1, UpdateType.put, 'cylinders', 'c1', null, {'a': 1}),
        Exception('e'),
        ownerId: 'uid-a');
    await quarantine.record(
        CrudEntry(2, UpdateType.put, 'cylinders', 'c2', null, {'a': 1}),
        Exception('e'));

    final entries = await quarantine.list();
    expect(entries.map((e) => e.ownerId), ['uid-a', null]);
  });

  test('updateError replaces the error in place', () async {
    await quarantine.record(
        CrudEntry(1, UpdateType.put, 'cylinders', 'c1', null, {'a': 1}),
        Exception('first'),
        ownerId: 'uid-a');
    final before = (await quarantine.list()).single;

    await quarantine.updateError(before.id, 'second');

    final after = (await quarantine.list()).single;
    expect(after.error, 'second');
    expect(after.id, before.id);
    expect(after.quarantinedAt, before.quarantinedAt);
    expect(after.opData, before.opData);
    expect(after.ownerId, 'uid-a', reason: 'the owner never changes');
  });
}
