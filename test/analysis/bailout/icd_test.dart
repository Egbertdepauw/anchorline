import 'package:ccrlogger/analysis/bailout/ascent_simulator.dart';
import 'package:ccrlogger/analysis/bailout/icd.dart';
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;
import 'package:flutter_test/flutter_test.dart';

const _tx1070 = DiveGasMix(oxygenPercent: 10, heliumPercent: 70, isDiluent: true);
const _tx2135 =
    DiveGasMix(oxygenPercent: 21, heliumPercent: 35, isDiluent: false);
const _tx3525 =
    DiveGasMix(oxygenPercent: 35, heliumPercent: 25, isDiluent: false);
const _ean50 =
    DiveGasMix(oxygenPercent: 50, heliumPercent: 0, isDiluent: false);
const _tx1845 =
    DiveGasMix(oxygenPercent: 18, heliumPercent: 45, isDiluent: false);
const _tx2150 =
    DiveGasMix(oxygenPercent: 21, heliumPercent: 50, isDiluent: false);
const _tx2120 =
    DiveGasMix(oxygenPercent: 21, heliumPercent: 20, isDiluent: false);
const _ean71 =
    DiveGasMix(oxygenPercent: 71, heliumPercent: 0, isDiluent: false);
const _o2 = DiveGasMix(oxygenPercent: 100, heliumPercent: 0, isDiluent: false);

AscentStop _stop(DiveGasMix gas, double depth) => AscentStop(
      depthStartMeters: depth,
      depthEndMeters: depth,
      duration: const Duration(minutes: 1),
      gas: gas,
      volumeLitresConsumed: 0,
    );

void main() {
  test('no switches → no risks', () {
    expect(detectIcdRisks([_stop(_tx2135, 30)]), isEmpty);
  });

  // The rule of fifths (#294): when He drops, N₂ may rise by at most a
  // fifth of the He drop. N₂ = 100 − O₂ − He.

  test('21/35 → 35/25: N₂ falls (44 → 40) → no risk', () {
    expect(detectIcdRisks([_stop(_tx2135, 36), _stop(_tx3525, 36)]), isEmpty);
  });

  test('18/45 → 21/35: N₂ +7 against a limit of 2, small He drop = marginal',
      () {
    final risks = detectIcdRisks([_stop(_tx1845, 40), _stop(_tx2135, 40)]);
    expect(risks.single.severity, IcdSeverity.marginal);
    expect(risks.single.deltaN2, 7);
    expect(risks.single.deltaHe, -10);
  });

  test('10/70 → EAN50 (skip intermediates): severe', () {
    // ΔN₂ = +30 against a limit of 14, |ΔHe| = 70 ≥ 20.
    final risks = detectIcdRisks([_stop(_tx1070, 21), _stop(_ean50, 21)]);
    expect(risks.single.severity, IcdSeverity.severe);
    expect(risks.single.deltaO2, 40);
    expect(risks.single.deltaHe, -70);
    expect(risks.single.deltaN2, 30);
  });

  test('21/35 → EAN50: N₂ +6 within the limit of 7 → no risk', () {
    expect(detectIcdRisks([_stop(_tx2135, 21), _stop(_ean50, 21)]), isEmpty);
  });

  test('Tx21/50 → Tx21/20: same O₂, N₂ +30 → severe', () {
    final risks = detectIcdRisks([_stop(_tx2150, 30), _stop(_tx2120, 30)]);
    expect(risks.single.severity, IcdSeverity.severe);
  });

  test('Tx21/50 → 71/0: He swapped for O₂ only, N₂ unchanged → no risk', () {
    expect(detectIcdRisks([_stop(_tx2150, 9), _stop(_ean71, 9)]), isEmpty);
  });

  test('EAN50 → O₂: no He movement → no ICD risk', () {
    final risks = detectIcdRisks([_stop(_ean50, 6), _stop(_o2, 6)]);
    expect(risks, isEmpty);
  });

  test('multi-stage ascent flags only the switches that break the rule', () {
    // 10/70 → 21/35 → 35/25 → EAN50 → O2
    final risks = detectIcdRisks([
      _stop(_tx1070, 57),
      _stop(_tx2135, 57),
      _stop(_tx3525, 36),
      _stop(_ean50, 21),
      _stop(_o2, 6),
    ]);
    expect(risks.length, 2);
    // 10/70 → 21/35: ΔN₂ +24 > 7, |ΔHe| 35 → severe
    expect(risks[0].toGas, _tx2135);
    expect(risks[0].severity, IcdSeverity.severe);
    // 35/25 → EAN50: ΔN₂ +10 > 5, |ΔHe| 25 → severe
    expect(risks[1].toGas, _ean50);
    expect(risks[1].severity, IcdSeverity.severe);
  });
}
