import 'package:ccrlogger/analysis/open_blend_match.dart';
import 'package:ccrlogger/analyzer/analysis_snapshot.dart';
import 'package:ccrlogger/analyzer/protocol/analyzer_reading.dart';
import 'package:ccrlogger/data/models/gas_analysis.dart';
import 'package:ccrlogger/data/models/open_blend.dart';
import 'package:ccrlogger/data/models/equipment.dart';
import 'package:flutter_test/flutter_test.dart';

final _now = DateTime(2026, 12, 30, 12);

const _ean32 = DesiredMix(32, 0);
const _tx1845 = DesiredMix(18, 45);

OpenBlend _blend(
  String id,
  DesiredMix target, {
  GasRole role = GasRole.bailout,
  Duration ago = const Duration(hours: 1),
}) =>
    OpenBlend(
      id: id,
      target: target,
      targetPressureBar: 200,
      residual: const DesiredMix(21, 0),
      residualPressureBar: 0,
      topoff: const DesiredMix(21, 0),
      waterCapacityL: 3,
      role: role,
      blendedBy: null,
      blendedAt: _now.subtract(ago),
    );

AnalyzerReading _reading(double? o2, double? he,
        {double? tempC = 21.4, double? baroHpa = 1013}) =>
    AnalyzerReading(
        o2: o2, he: he, tempC: tempC, baroHpa: baroHpa, raw: 'test');

AnalysisSnapshot _build(
  AnalyzerReading reading, {
  MixSelection selection = const MixSelection(),
  bool stable = true,
}) =>
    buildAnalysisSnapshot(
      reading: reading,
      gas: usableGasOf(reading)!,
      stable: stable,
      analysedAt: _now,
      selection: selection,
      cylinderId: 'c1',
      analysedBy: 'EP',
      analysedFor: 'Sam',
      fillPressureBar: 210,
      modPpo2s: const [1.4, 1.6],
      notes: 'left tank',
    );

void main() {
  group('usableGasOf', () {
    test('no reading, no O2 or a sensor error is not usable', () {
      expect(usableGasOf(null), isNull);
      expect(usableGasOf(_reading(null, 0)), isNull);
      expect(usableGasOf(_reading(0, 0)), isNull);
      expect(usableGasOf(_reading(double.nan, 0)), isNull);
      expect(usableGasOf(_reading(32, double.infinity)), isNull);
    });

    test('helium that is missing or below zero counts as none', () {
      expect(usableGasOf(_reading(32, null)), (o2: 32.0, he: 0.0));
      expect(usableGasOf(_reading(32, -0.3)), (o2: 32.0, he: 0.0));
    });
  });

  group('buildAnalysisSnapshot', () {
    test('carries the reading and every form field', () {
      final a = _build(_reading(32.1, 0.2), stable: false).analysis;
      expect(a.o2Percent, 32.1);
      expect(a.hePercent, 0.2);
      expect(a.tempC, 21.4);
      expect(a.baroHpa, 1013);
      expect(a.stable, isFalse);
      expect(a.analysedAt, _now);
      expect(a.cylinderId, 'c1');
      expect(a.analysedBy, 'EP');
      expect(a.analysedFor, 'Sam');
      expect(a.fillPressureBar, 210);
      expect(a.modPpo2s, [1.4, 1.6]);
      expect(a.notes, 'left tank');
      expect(a.isResidual, isFalse);
      expect(a.needsSignoff, isFalse);
    });

    test('a temperature or pressure that is not finite is left out', () {
      final a = _build(_reading(32, 0,
              tempC: double.nan, baroHpa: double.infinity))
          .analysis;
      expect(a.tempC, isNull);
      expect(a.baroHpa, isNull);
    });

    test('with no open blend the mix is the nearest standard mix', () {
      final s = _build(_reading(32.1, 0));
      expect(s.analysis.desiredMix, _ean32);
      expect(s.blend, isNull);
      expect(s.nearest, isNull);
    });

    test('a matching open blend gives its mix and role', () {
      final s = _build(
        _reading(18.5, 44),
        selection: MixSelection(
          open: [_blend('a', _tx1845, role: GasRole.bailout)],
          cylinderRole: CylinderRole.diluent,
        ),
      );
      expect(s.blend?.id, 'a');
      expect(s.nearest, isNull);
      expect(s.analysis.desiredMix, _tx1845);
      expect(s.analysis.gasRole, GasRole.bailout,
          reason: 'the blend\'s role goes before the cylinder\'s');
    });

    test('a blend that is too far off is only named as the nearest', () {
      final s = _build(
        _reading(32, 0),
        selection: MixSelection(open: [_blend('far', const DesiredMix(50, 0))]),
      );
      expect(s.blend, isNull);
      expect(s.nearest?.blend.id, 'far');
      expect(s.analysis.desiredMix, _ean32);
    });

    test('the diver\'s mix wins and closes the oldest blend of that mix', () {
      final s = _build(
        _reading(32, 0),
        selection: MixSelection(
          mixAutomatic: false,
          diverMix: _tx1845,
          open: [
            _blend('new', _tx1845, ago: const Duration(minutes: 5)),
            _blend('old', _tx1845, ago: const Duration(hours: 2)),
          ],
        ),
      );
      expect(s.blend?.id, 'old');
      expect(s.analysis.desiredMix, _tx1845);
    });

    test('a mix cleared on purpose stays none and closes nothing', () {
      final s = _build(
        _reading(18.5, 44),
        selection: MixSelection(
          mixAutomatic: false,
          open: [_blend('a', _tx1845)],
        ),
      );
      expect(s.blend, isNull);
      expect(s.nearest, isNull);
      expect(s.analysis.desiredMix, isNull);
    });

    test('a picked blend that is not open any more counts as automatic', () {
      final s = _build(
        _reading(18.5, 44),
        selection: MixSelection(
          choice: PickedBlend(_blend('gone', const DesiredMix(50, 0))),
          open: [_blend('a', _tx1845)],
        ),
      );
      expect(s.blend?.id, 'a');
    });

    test('with None chosen no blend is closed or named', () {
      final s = _build(
        _reading(32, 0),
        selection: MixSelection(
          choice: const NoBlend(),
          open: [_blend('a', _ean32), _blend('far', const DesiredMix(50, 0))],
        ),
      );
      expect(s.blend, isNull);
      expect(s.nearest, isNull);
      expect(s.analysis.desiredMix, _ean32);
    });

    test('a residual closes nothing and has no desired mix', () {
      final s = _build(
        _reading(18.5, 44),
        selection: MixSelection(residual: true, open: [_blend('a', _tx1845)]),
      );
      expect(s.analysis.isResidual, isTrue);
      expect(s.analysis.desiredMix, isNull);
      expect(s.blend, isNull);
      expect(s.nearest, isNull);
    });
  });

  test('the role: tapped, else the blend\'s, else the cylinder\'s, else by O2',
      () {
    const tapped = MixSelection(
        tappedRole: GasRole.diluent, cylinderRole: CylinderRole.bailout);
    expect(tapped.roleFor(null, 80, blendRole: GasRole.bailout),
        GasRole.diluent);
    const cylinder = MixSelection(cylinderRole: CylinderRole.diluent);
    expect(cylinder.roleFor(null, 80, blendRole: GasRole.bailout),
        GasRole.bailout);
    expect(cylinder.roleFor(null, 80), GasRole.diluent);
    const none = MixSelection();
    expect(none.roleFor(const DesiredMix(50, 0), 18), GasRole.bailout);
    expect(none.roleFor(null, 50), GasRole.bailout);
    expect(none.roleFor(null, null), GasRole.diluent);
  });
}
