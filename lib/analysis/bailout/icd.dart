/// Isobaric Counterdiffusion (ICD) detection for OC bailout gas switches.
///
/// When a diver switches from a helium-rich mix to a helium-poor (or
/// nitrogen-rich) mix, helium diffuses out of tissues faster than
/// nitrogen diffuses in, causing transient inner-ear supersaturation
/// that can trigger vestibular DCS (Doolette & Mitchell's inner-ear
/// modelling). Steve Burton's rule of fifths: at a switch where helium drops, the nitrogen fraction may
/// rise by at most one fifth of the helium drop, ΔN₂ ≤ |ΔHe| / 5, with
/// N₂ = 100 − O₂ − He. A switch that replaces helium with oxygen
/// keeps N₂ level and carries no risk under this rule (#294).
///
/// Severity classification (the bands are this app's heuristic, not
/// part of the rule):
///   - none      : within the rule, OR helium isn't dropping.
///   - marginal  : breaks the rule AND |ΔHe| < 20 percentage points.
///   - severe    : breaks the rule AND |ΔHe| ≥ 20 percentage points.
library;

import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;
import 'ascent_simulator.dart' show AscentStop;

enum IcdSeverity { none, marginal, severe }

class IcdRisk {
  final DiveGasMix fromGas;
  final DiveGasMix toGas;

  /// Depth (m) at which the switch occurs.
  final double switchDepthMeters;
  final IcdSeverity severity;

  /// Percentage-point change in O₂ (e.g. +29 means 21% → 50%).
  final int deltaO2;

  /// Percentage-point change in He (negative when He drops).
  final int deltaHe;

  /// Percentage-point change in N₂; what the rule of fifths limits.
  int get deltaN2 => -deltaO2 - deltaHe;

  const IcdRisk({
    required this.fromGas,
    required this.toGas,
    required this.switchDepthMeters,
    required this.severity,
    required this.deltaO2,
    required this.deltaHe,
  });
}

/// Severity of switching directly from [from] to [to]. Useful for
/// row-by-row UI tinting where the caller already has the gas pair.
IcdSeverity icdSeverityBetween(DiveGasMix from, DiveGasMix to) {
  return _severityFor(
    deltaO2: to.oxygenPercent - from.oxygenPercent,
    deltaHe: to.heliumPercent - from.heliumPercent,
  );
}

/// Walks [stops] in ascent order and returns one [IcdRisk] per
/// flagged gas switch. Switches with [IcdSeverity.none] are omitted.
List<IcdRisk> detectIcdRisks(List<AscentStop> stops) {
  final out = <IcdRisk>[];
  DiveGasMix? prev;
  for (final stop in stops) {
    final gas = stop.gas;
    if (prev != null && gas != prev) {
      final deltaO2 = gas.oxygenPercent - prev.oxygenPercent;
      final deltaHe = gas.heliumPercent - prev.heliumPercent;
      final severity = _severityFor(deltaO2: deltaO2, deltaHe: deltaHe);
      if (severity != IcdSeverity.none) {
        out.add(IcdRisk(
          fromGas: prev,
          toGas: gas,
          switchDepthMeters: stop.depthStartMeters,
          severity: severity,
          deltaO2: deltaO2,
          deltaHe: deltaHe,
        ));
      }
    }
    prev = gas;
  }
  return out;
}

IcdSeverity _severityFor({required int deltaO2, required int deltaHe}) {
  if (deltaHe >= 0) return IcdSeverity.none;
  final deltaN2 = -deltaO2 - deltaHe;
  // ΔN₂ ≤ |ΔHe| / 5, in integers.
  if (5 * deltaN2 <= -deltaHe) return IcdSeverity.none;
  return -deltaHe >= 20 ? IcdSeverity.severe : IcdSeverity.marginal;
}
