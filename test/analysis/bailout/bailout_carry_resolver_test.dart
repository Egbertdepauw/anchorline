import 'package:ccrlogger/analysis/bailout/bailout_carry_resolver.dart';
import 'package:ccrlogger/analysis/bailout/bailout_inputs.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:subsurface_core/data/models/dive.dart'
    show DiveGasMix, DiveTank;
import 'package:subsurface_core/shearwater/parser/parsed_dive.dart'
    show TankUsage;

DiveGasMix mix(int o2, int he, {bool dil = false}) =>
    DiveGasMix(oxygenPercent: o2, heliumPercent: he, isDiluent: dil);

CarryCylinder cyl(
  String id, {
  String role = 'bailout',
  int? order,
  int wp = 200,
  String? label,
  bool deleted = false,
}) =>
    CarryCylinder(
      id: id,
      label: label ?? id,
      role: role,
      bailoutOrder: order,
      workingPressureBar: wp,
      isDeleted: deleted,
    );

DiveTank tank(int slot, double begin) => DiveTank(
      slot: slot,
      usage: TankUsage.sidemount,
      name: '',
      serial: 0,
      beginPressureBar: begin,
      endPressureBar: 0,
      pressureMaxBar: 0,
      pressureReserveBar: 0,
    );

CarryStoredRow stored(
  String cylinderId, {
  String gas = '21',
  int? fill,
  int order = 1,
  String? origin,
  bool deleted = false,
}) =>
    CarryStoredRow(
      id: 'd:$cylinderId',
      cylinderId: cylinderId,
      gasMix: gas,
      fillPressureBar: fill,
      bailoutOrder: order,
      origin: origin,
      isDeleted: deleted,
    );

List<ResolvedCarry> resolve({
  int? mode = 0,
  List<DiveGasMix> mixes = const [],
  Map<int, String?> links = const {},
  List<CarryCylinder> cylinders = const [],
  List<CarryStoredRow> rows = const [],
  List<DiveTank> tanks = const [],
  Map<int, String> mapped = const {},
}) =>
    resolveBailoutCarry(
      diveMode: mode,
      gasMixes: mixes,
      cylinderByMix: links,
      cylinders: cylinders,
      storedRows: rows,
      tanks: tanks,
      mappedCylinderIds: mapped,
    );

void main() {
  test('isCcrDiveMode', () {
    for (final m in [0, 4, 5]) {
      expect(isCcrDiveMode(m), isTrue);
    }
    // Every other logged mode, null and values no mode has.
    for (final m in [1, 2, 3, 6, 7, 12, -1, 99, null]) {
      expect(isCcrDiveMode(m), isFalse);
    }
  });

  test('isOpenCircuitDiveMode hides only modes that are surely open circuit',
      () {
    for (final m in [1, 6, 12]) {
      expect(isOpenCircuitDiveMode(m), isTrue);
    }
    // CCR modes, gauge, ppO2, freedive, null and an unknown value stay shown.
    for (final m in [0, 4, 5, 2, 3, 7, 99, null]) {
      expect(isOpenCircuitDiveMode(m), isFalse);
    }
  });

  group('derivation', () {
    for (final role in ['bailout', 'stage', 'travel']) {
      test('$role link derives a row', () {
        final r = resolve(
          mixes: [mix(50, 0)],
          links: {0: 'c'},
          cylinders: [cyl('c', role: role)],
        );
        expect(r, hasLength(1));
        expect(r.single.cylinderId, 'c');
        expect(r.single.kind, CarryKind.linked);
        expect(r.single.gasMix, '50');
        expect(r.single.storedRowId, isNull);
        expect(r.single.mixConflict, isFalse);
      });
    }

    for (final role in ['backgas', 'diluent', 'oxygen', 'offboard']) {
      test('$role link derives nothing', () {
        expect(
          resolve(
            mixes: [mix(21, 35)],
            links: {0: 'c'},
            cylinders: [cyl('c', role: role)],
          ),
          isEmpty,
        );
      });
    }

    test('an OC dive derives nothing but keeps stored rows', () {
      final r = resolve(
        mode: 1,
        mixes: [mix(50, 0)],
        links: {0: 'c'},
        cylinders: [cyl('c'), cyl('m')],
        rows: [stored('m', gas: '32')],
      );
      expect(r.map((e) => e.cylinderId), ['m']);
    });

    test('a null dive mode is not CCR', () {
      expect(
        resolve(
            mode: null,
            mixes: [mix(50, 0)],
            links: {0: 'c'},
            cylinders: [cyl('c')]),
        isEmpty,
      );
    });

    test('a deleted or missing cylinder, a null link, a bad index give none',
        () {
      expect(
        resolve(
          mixes: [mix(50, 0)],
          links: {0: 'gone', 1: null, 7: 'c', 2: 'del'},
          cylinders: [cyl('c'), cyl('del', deleted: true)],
        ),
        isEmpty,
      );
    });

    test('gas format is O2 or O2/He and parses back', () {
      final r = resolve(
        mixes: [mix(21, 35), mix(100, 0)],
        links: {0: 'a', 1: 'b'},
        cylinders: [cyl('a', order: 1), cyl('b', order: 2)],
      );
      expect(r[0].gasMix, '21/35');
      expect(r[1].gasMix, '100');
      expect(parseCarryGasMix(r[0].gasMix)!.heliumPercent, 35);
      expect(parseCarryGasMix(r[1].gasMix)!.oxygenPercent, 100);
    });

    test('a CC-table mix counts like a BO-table mix', () {
      final r = resolve(
        mixes: [mix(21, 35, dil: true)],
        links: {0: 'c'},
        cylinders: [cyl('c')],
      );
      expect(r, hasLength(1));
    });

    test('same gas in a CC and a BO slot gives one row', () {
      final r = resolve(
        mixes: [mix(21, 35, dil: true), mix(21, 35)],
        links: {0: 'c', 1: 'c'},
        cylinders: [cyl('c')],
      );
      expect(r, hasLength(1));
      expect(r.single.mixConflict, isFalse);
    });

    test('same gas in two BO slots gives one row', () {
      final r = resolve(
        mixes: [mix(50, 0), mix(50, 0)],
        links: {0: 'c', 1: 'c'},
        cylinders: [cyl('c')],
      );
      expect(r, hasLength(1));
      expect(r.single.mixConflict, isFalse);
    });

    test('a rounded mix over 100 % still parses', () {
      final r = resolve(
        mixes: [mix(13, 88)],
        links: {0: 'c'},
        cylinders: [cyl('c')],
      );
      expect(r.single.gasMix, '13/87');
      expect(parseCarryGasMix(r.single.gasMix), isNotNull);
    });

    test('differing mixes: lowest index wins and mixConflict is set', () {
      final r = resolve(
        mixes: [mix(50, 0), mix(21, 35)],
        links: {1: 'c', 0: 'c'},
        cylinders: [cyl('c')],
      );
      expect(r, hasLength(1));
      expect(r.single.gasMix, '50');
      expect(r.single.mixConflict, isTrue);
    });
  });

  group('fill', () {
    test('mapped tank begin pressure, rounded, marked transmitter', () {
      final r = resolve(
        mixes: [mix(50, 0)],
        links: {0: 'c'},
        cylinders: [cyl('c', wp: 232)],
        tanks: [tank(2, 187.6)],
        mapped: {2: 'c'},
      );
      expect(r.single.fillBar, 188);
      expect(r.single.fillSource, CarryFillSource.transmitter);
    });

    test('no mapping falls back to working pressure', () {
      final r = resolve(
        mixes: [mix(50, 0)],
        links: {0: 'c'},
        cylinders: [cyl('c', wp: 232)],
        tanks: [tank(2, 187)],
        mapped: {2: 'other'},
      );
      expect(r.single.fillBar, 232);
      expect(r.single.fillSource, CarryFillSource.workingPressure);
    });

    test('a begin pressure of 0 falls back to working pressure', () {
      final r = resolve(
        mixes: [mix(50, 0)],
        links: {0: 'c'},
        cylinders: [cyl('c', wp: 232)],
        tanks: [tank(2, 0)],
        mapped: {2: 'c'},
      );
      expect(r.single.fillBar, 232);
      expect(r.single.fillSource, CarryFillSource.workingPressure);
    });

    test('only the first mapped tank counts', () {
      final r = resolve(
        mixes: [mix(50, 0)],
        links: {0: 'c'},
        cylinders: [cyl('c', wp: 232)],
        tanks: [tank(1, 0), tank(2, 150), tank(3, 100)],
        mapped: {1: 'c', 2: 'c', 3: 'c'},
      );
      expect(r.single.fillBar, 232);
      expect(r.single.fillSource, CarryFillSource.workingPressure);
    });
  });

  group('stored rows (D5)', () {
    final base = (
      mixes: [mix(50, 0)],
      links: <int, String?>{0: 'c'},
      cylinders: [cyl('c', wp: 232)],
    );

    test('an override applies fill and order, the gas stays from the mix', () {
      final r = resolve(
        mixes: base.mixes,
        links: base.links,
        cylinders: base.cylinders,
        rows: [stored('c', gas: '21', fill: 150, order: 4, origin: 'mix')],
      );
      expect(r.single.gasMix, '50');
      expect(r.single.fillBar, 150);
      expect(r.single.fillSource, CarryFillSource.edited);
      expect(r.single.order, 4);
      expect(r.single.kind, CarryKind.linked);
      expect(r.single.storedRowId, 'd:c');
    });

    test('an override with a null fill keeps the derived fill', () {
      final r = resolve(
        mixes: base.mixes,
        links: base.links,
        cylinders: base.cylinders,
        tanks: [tank(0, 180)],
        mapped: {0: 'c'},
        rows: [stored('c', order: 3, origin: 'mix')],
      );
      expect(r.single.fillBar, 180);
      expect(r.single.fillSource, CarryFillSource.transmitter);
      expect(r.single.order, 3);
    });

    test('a dormant override is ignored', () {
      expect(
        resolve(
          cylinders: base.cylinders,
          rows: [stored('c', fill: 150, origin: 'mix')],
        ),
        isEmpty,
      );
      // Role changed away from bailout.
      expect(
        resolve(
          mixes: base.mixes,
          links: base.links,
          cylinders: [cyl('c', role: 'diluent')],
          rows: [stored('c', fill: 150, origin: 'mix')],
        ),
        isEmpty,
      );
    });

    test('a manual row shadows the linked one', () {
      final r = resolve(
        mixes: base.mixes,
        links: base.links,
        cylinders: base.cylinders,
        rows: [stored('c', gas: '32', fill: 180, order: 2)],
      );
      expect(r, hasLength(1));
      expect(r.single.kind, CarryKind.manual);
      expect(r.single.gasMix, '32');
      expect(r.single.fillBar, 180);
      expect(r.single.fillSource, CarryFillSource.manual);
      expect(r.single.order, 2);
      expect(r.single.storedRowId, 'd:c');
    });

    test('a manual row with no fill shows the working pressure as manual', () {
      final r = resolve(
        cylinders: base.cylinders,
        rows: [stored('c', gas: '32')],
      );
      expect(r.single.fillBar, 232);
      expect(r.single.fillSource, CarryFillSource.manual);
    });

    test('a soft-deleted manual row is ignored and the linked row shows', () {
      final r = resolve(
        mixes: base.mixes,
        links: base.links,
        cylinders: base.cylinders,
        rows: [stored('c', gas: '32', deleted: true)],
      );
      expect(r.single.kind, CarryKind.linked);
      expect(r.single.gasMix, '50');
    });

    test('a soft-deleted override is ignored', () {
      final r = resolve(
        mixes: base.mixes,
        links: base.links,
        cylinders: base.cylinders,
        rows: [stored('c', fill: 100, origin: 'mix', deleted: true)],
      );
      expect(r.single.fillBar, 232);
      expect(r.single.fillSource, CarryFillSource.workingPressure);
    });

    test('a manual row whose cylinder no longer derives still shows', () {
      final r = resolve(
        cylinders: [cyl('c', role: 'diluent')],
        rows: [stored('c', gas: '32', fill: 100)],
      );
      expect(r.single.kind, CarryKind.manual);
      expect(r.single.gasMix, '32');
    });

    test('a manual row for an unknown cylinder shows with no fill', () {
      final r = resolve(rows: [stored('x')]);
      expect(r.single.fillBar, isNull);
      expect(r.single.cylinderLabel, '');
    });
  });

  group('ordering', () {
    test('Bailout by number, then Stage by number, then Travel', () {
      final r = resolve(
        mixes: [mix(21, 0), mix(32, 0), mix(50, 0), mix(80, 0), mix(100, 0)],
        links: {0: 'tr', 1: 's2', 2: 'b2', 3: 's1', 4: 'b1'},
        cylinders: [
          cyl('tr', role: 'travel'),
          cyl('s2', role: 'stage', order: 2),
          cyl('b2', order: 2),
          cyl('s1', role: 'stage', order: 1),
          cyl('b1', order: 1),
        ],
      );
      expect(r.map((e) => e.cylinderId), ['b1', 'b2', 's1', 's2', 'tr']);
      expect(r.map((e) => e.order), [1, 2, 3, 4, 5]);
    });

    test('ties and missing numbers go by label', () {
      final r = resolve(
        mixes: [mix(21, 0), mix(32, 0), mix(50, 0)],
        links: {0: 'z', 1: 'a', 2: 'n'},
        cylinders: [
          cyl('z', label: 'Zeta', order: 1),
          cyl('a', label: 'Alpha'),
          cyl('n', label: 'Beta'),
        ],
      );
      expect(r.map((e) => e.cylinderLabel), ['Zeta', 'Alpha', 'Beta']);
    });

    test('equal numbers tie-break by label', () {
      final r = resolve(
        mixes: [mix(21, 0), mix(32, 0)],
        links: {0: 'z', 1: 'a'},
        cylinders: [
          cyl('z', label: 'Zeta', order: 1),
          cyl('a', label: 'alpha', order: 1),
        ],
      );
      expect(r.map((e) => e.cylinderLabel), ['alpha', 'Zeta']);
    });

    test('an override order and a manual row sort by their order', () {
      final r = resolve(
        mixes: [mix(50, 0), mix(32, 0)],
        links: {0: 'a', 1: 'b'},
        cylinders: [cyl('a', order: 1), cyl('b', order: 2), cyl('m')],
        rows: [
          stored('a', order: 5, origin: 'mix'),
          stored('m', gas: '21', order: 3),
        ],
      );
      expect(r.map((e) => e.cylinderId), ['b', 'm', 'a']);
    });
  });
}
