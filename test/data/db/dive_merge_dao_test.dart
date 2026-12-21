import 'dart:convert';

import 'package:ccrlogger/data/db/database.dart';
import 'package:ccrlogger/data/db/dive_merge_dao.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;

import '../../_helpers/powersync_test_helper.dart';

void main() {
  late AppDatabase db;
  late DiveMergeDao dao;
  late DiveMergeDaoTestRig rig;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    rig = await openDiveMergeDaoForTest(db);
    dao = rig.dao;
  });

  tearDown(() async => db.close());

  test('generateMergeGroupId is order-independent and stable', () {
    expect(generateMergeGroupId(['a', 'b']), generateMergeGroupId(['b', 'a']));
    expect(generateMergeGroupId(['a', 'b']), hasLength(32));
    expect(generateMergeGroupId(['a', 'b']) != generateMergeGroupId(['a', 'c']),
        isTrue);
  });

  test('mergeDives links dives under one group; getActiveLinks returns them',
      () async {
    final groupId = await dao.mergeDives(['d1', 'd2', 'd3']);
    final links = await dao.getActiveLinks();
    expect(links, hasLength(3));
    expect(links.every((l) => l.groupId == groupId), isTrue);
    expect(links.map((l) => l.diveId).toSet(), {'d1', 'd2', 'd3'});
  });

  test('unmerge soft-deletes all links in the group', () async {
    final groupId = await dao.mergeDives(['d1', 'd2']);
    await dao.unmerge(groupId);
    expect(await dao.getActiveLinks(), isEmpty);
  });

  test('re-merging a previously-unmerged dive reactivates its link', () async {
    final g1 = await dao.mergeDives(['d1', 'd2']);
    await dao.unmerge(g1);
    final g2 = await dao.mergeDives(['d1', 'd2']);
    final links = await dao.getActiveLinks();
    expect(links, hasLength(2));
    expect(links.every((l) => l.groupId == g2), isTrue);
  });

  Future<int?> ownerCount(String diveId) async {
    final row = await rig.ps.getOptional(
      'SELECT owner_id FROM dive_merge_links WHERE id = ?',
      [diveId],
    );
    return row?['owner_id'] == 'test-user' ? 1 : 0;
  }

  test('owner_id is stamped on insert and on reactivate', () async {
    await dao.mergeDives(['d1', 'd2']);
    expect(await ownerCount('d1'), 1);

    // Unmerge then re-merge must keep owner_id stamped (RLS upload safety).
    await dao.unmerge(generateMergeGroupId(['d1', 'd2']));
    await dao.mergeDives(['d1', 'd2']);
    expect(await ownerCount('d1'), 1);
  });

  test('re-merging keeps an existing owner and claims an ownerless link',
      () async {
    Future<String?> ownerOf(String id) async => (await rig.ps.get(
        'SELECT owner_id FROM dive_merge_links WHERE id = ?',
        [id]))['owner_id'] as String?;
    final group = generateMergeGroupId(['d1', 'd2']);
    await dao.mergeDives(['d1', 'd2']);
    await dao.unmerge(group);
    await rig.ps.execute(
        'UPDATE dive_merge_links SET owner_id = ? WHERE id = ?',
        ['uid-a', 'd1']);
    await rig.ps
        .execute('UPDATE dive_merge_links SET owner_id = NULL WHERE id = ?', ['d2']);

    rig.session.setUserId('uid-b');
    await dao.mergeDives(['d1', 'd2']);
    expect(await ownerOf('d1'), 'uid-a');
    expect(await ownerOf('d2'), 'uid-b');

    await dao.unmerge(group);
    rig.session.clear();
    await dao.mergeDives(['d1', 'd2']);
    expect(await ownerOf('d1'), 'uid-a');
  });

  group('cylinder links follow their gas (#434)', () {
    const air = {'o2': 21, 'he': 0}, ean50 = {'o2': 50, 'he': 0};
    const o2 = {'o2': 100, 'he': 0};

    Future<void> dive(String id, int start, List<Map<String, int>> mixes) =>
        rig.ps.execute(
          'INSERT INTO dives (id, start_time, gas_mixes_json) VALUES (?, ?, ?)',
          [
            id,
            start,
            jsonEncode([
              for (final m in mixes)
                DiveGasMix(
                  oxygenPercent: m['o2']!,
                  heliumPercent: m['he']!,
                  isDiluent: false,
                ).toJson(),
            ]),
          ],
        );
    Future<void> link(String diveId, int index, String? cylinder) =>
        rig.ps.execute(
          'INSERT INTO dive_cylinders (id, dive_id, gas_mix_index, '
          'cylinder_id, version) VALUES (?, ?, ?, ?, 1)',
          ['$diveId:$index', diveId, index, cylinder],
        );
    Future<Map<int, String?>> links(String diveId) async => {
          for (final r in await rig.ps.getAll(
              'SELECT gas_mix_index, cylinder_id FROM dive_cylinders '
              'WHERE dive_id = ? AND deleted_at IS NULL',
              [diveId]))
            r['gas_mix_index'] as int: r['cylinder_id'] as String?,
        };

    test('a merge that folds a duplicate mix moves the links after it',
        () async {
      await dive('d1', 100, [air, air, ean50]);
      await dive('d2', 200, [air, o2]);
      await link('d1', 1, 'airCyl');
      await link('d1', 2, 'eanCyl');
      await link('d2', 1, 'o2Cyl');
      // Selection order must not matter: d1 is the earliest.
      final g = await dao.mergeDives(['d2', 'd1']);
      expect(await links('d1'), {0: 'airCyl', 1: 'eanCyl'});
      expect(await links('d2'), {1: 'o2Cyl'});

      await dao.unmerge(g);
      expect(await links('d1'), {0: 'airCyl', 2: 'eanCyl'});
      expect(await links('d2'), {1: 'o2Cyl'});
    });

    test('two slots of one mix on the same cylinder become one', () async {
      await dive('d1', 100, [air, air, ean50]);
      await dive('d2', 200, [air]);
      await link('d1', 0, 'airCyl');
      await link('d1', 1, 'airCyl');
      await link('d1', 2, 'eanCyl');
      await dao.mergeDives(['d1', 'd2']);
      expect(await links('d1'), {0: 'airCyl', 1: 'eanCyl'});
    });

    test('an empty slot does not push out the linked one', () async {
      await dive('d1', 100, [air, air, ean50]);
      await dive('d2', 200, [air]);
      await link('d1', 0, null);
      await link('d1', 1, 'airCyl');
      await dao.mergeDives(['d1', 'd2']);
      expect(await links('d1'), {0: 'airCyl'});
    });

    test('two cylinders on one folded mix: the second is kept as unassigned',
        () async {
      await dive('d1', 100, [air, air]);
      await dive('d2', 200, [air]);
      await link('d1', 0, 'a');
      await link('d1', 1, 'b');
      await dao.mergeDives(['d1', 'd2']);
      expect(await links('d1'), {0: 'a', -1: 'b'});
    });

    test('without duplicates nothing moves, and links made while merged stay',
        () async {
      await dive('d1', 100, [air, ean50]);
      await dive('d2', 200, [air, o2]);
      await link('d1', 1, 'eanCyl');
      final g = await dao.mergeDives(['d1', 'd2']);
      await link('d1', 2, 'o2Cyl'); // O2 is index 2 of the merged list
      await dao.unmerge(g);
      expect(await links('d1'), {1: 'eanCyl', 2: 'o2Cyl'});
      await dao.mergeDives(['d1', 'd2']);
      expect(await links('d1'), {1: 'eanCyl', 2: 'o2Cyl'});
    });
  });
}
