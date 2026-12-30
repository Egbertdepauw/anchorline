/// What a manual save writes: the live reading and the state of the "Save
/// analysis" form, turned into the analysis for the log and the open blend
/// it closes ([buildAnalysisSnapshot]).
///
/// [MixSelection] holds the rules in between: which blend, desired mix and
/// role go with a reading. The form shows them live and the snapshot saves
/// them, so what is saved is what was on the screen.
///
/// Pure Dart, no state of its own.
library;

import '../analysis/open_blend_match.dart';
// The method [MixSelection.nearestUnmatched] shadows the function.
import '../analysis/open_blend_match.dart' as match;
import '../analysis/standard_mix_pick.dart';
import '../data/models/gas_analysis.dart';
import '../data/models/open_blend.dart';
import 'protocol/analyzer_reading.dart';

/// O2 and He in percent, both usable for a log entry.
typedef UsableGas = ({double o2, double he});

/// O2/He of [reading] usable for a log entry, or null (no data / sensor
/// error).
UsableGas? usableGasOf(AnalyzerReading? reading) {
  final o2 = reading?.o2;
  final he = reading?.he ?? 0;
  if (o2 == null || !o2.isFinite || o2 <= 0 || !he.isFinite) return null;
  return (o2: o2, he: he < 0 ? 0.0 : he);
}

/// The diver's choices about the mix, the blend and the role, with the open
/// blends they apply to.
class MixSelection {
  const MixSelection({
    this.open = const [],
    this.mixAutomatic = true,
    this.diverMix,
    this.choice = const AutoBlend(),
    this.residual = false,
    this.tappedRole,
    this.cylinderRole,
  });

  /// The open blends, oldest first.
  final List<OpenBlend> open;

  /// The desired mix follows the reading; [diverMix] counts only when off.
  final bool mixAutomatic;

  /// The diver's pick while [mixAutomatic] is off; null is "no mix".
  final DesiredMix? diverMix;

  /// The diver's choice of the blend a save closes, as they made it.
  final BlendChoice choice;

  /// "Residual analysis" is on.
  final bool residual;

  /// The role the diver tapped, or null to follow the rule.
  final GasRole? tappedRole;

  /// The Equipment role of the picked cylinder.
  final String? cylinderRole;

  /// [choice], with a picked blend that is not open any more (closed or
  /// dismissed elsewhere) counted as automatic.
  BlendChoice get liveChoice {
    final c = choice;
    if (c is PickedBlend && !open.any((b) => b.id == c.blend.id)) {
      return const AutoBlend();
    }
    return c;
  }

  /// The blend a save of [gas] closes, or null: [blendForAnalysis] for the
  /// diver's choice and the mix they tapped. A diver who cleared the mix on
  /// purpose gets no automatic match.
  OpenBlend? blendFor(UsableGas gas) {
    final choice = liveChoice;
    if (!mixAutomatic && diverMix == null && choice is AutoBlend) {
      return null;
    }
    return blendForAnalysis(
      o2Percent: gas.o2,
      hePercent: gas.he,
      choice: choice,
      chosenMix: mixAutomatic ? null : diverMix,
      residual: residual,
      open: open,
    );
  }

  /// The nearest open blend when none matches [gas] and it grades red or
  /// hard. Not when the diver chose a blend, none, or a mix themselves.
  RankedBlend? nearestUnmatched(UsableGas gas) {
    if (residual || !mixAutomatic || liveChoice is! AutoBlend) return null;
    if (blendFor(gas) != null) return null;
    return match.nearestUnmatched(
        o2Percent: gas.o2, hePercent: gas.he, open: open);
  }

  /// The automatic pick for [gas]: the target of the open blend that
  /// matches it, or the nearest standard mix, within orange, or null.
  MixPick? pickFor(UsableGas? gas) => gas == null
      ? null
      : pickDesiredMix(
          o2Percent: gas.o2,
          hePercent: gas.he,
          // With "None" chosen the pick is a standard mix, so the verdict
          // and the row agree that no open blend is involved.
          blendTarget:
              choice is NoBlend ? null : _autoBlendFor(gas)?.target,
        );

  /// The blend the app matches to [gas] by itself.
  OpenBlend? _autoBlendFor(UsableGas gas) => blendForAnalysis(
        o2Percent: gas.o2,
        hePercent: gas.he,
        choice: const AutoBlend(),
        residual: false,
        open: open,
      );

  /// The role for [mix] on a reading with [readingO2] % O2: the tapped role,
  /// else the blend's, else the picked cylinder's, else by the O2 of the
  /// mix, or of the reading when there is no mix (none at all is Diluent).
  GasRole roleFor(
    DesiredMix? mix,
    double? readingO2, {
    GasRole? blendRole,
  }) =>
      resolveGasRole(
        tapped: tappedRole,
        blendRole: blendRole,
        cylinderRole: cylinderRole,
        o2PercentForRule: mix?.o2Percent.toDouble() ?? readingO2 ?? 0,
      );
}

/// What one save writes and says, fixed when the save starts.
class AnalysisSnapshot {
  const AnalysisSnapshot({
    required this.analysis,
    required this.blend,
    required this.nearest,
  });

  /// The analysis for the log, and for its label.
  final NewGasAnalysis analysis;

  /// The open blend the save closes, or null.
  final OpenBlend? blend;

  /// The open blend that is near but doesn't match, for the SnackBar; only
  /// when [blend] is null.
  final RankedBlend? nearest;
}

/// The analysis of [gas], the usable gas of [reading], with the form's
/// fields as they are now.
///
/// The desired mix and the role are worked out here for [gas], not taken
/// from what the form shows, so a pick made for another line can't end up on
/// this one.
AnalysisSnapshot buildAnalysisSnapshot({
  required AnalyzerReading reading,
  required UsableGas gas,
  required bool stable,
  required DateTime analysedAt,
  required MixSelection selection,
  required String? cylinderId,
  required String analysedBy,
  required String? analysedFor,
  required double? fillPressureBar,
  required List<double> modPpo2s,
  required String notes,
}) {
  final blend = selection.blendFor(gas);
  final desired = selection.residual
      ? null
      : blend?.target ??
          (selection.mixAutomatic
              ? selection.pickFor(gas)?.mix
              : selection.diverMix);
  return AnalysisSnapshot(
    blend: blend,
    nearest: blend == null ? selection.nearestUnmatched(gas) : null,
    analysis: NewGasAnalysis(
      cylinderId: cylinderId,
      analysedBy: analysedBy,
      analysedFor: analysedFor,
      analysedAt: analysedAt,
      o2Percent: gas.o2,
      hePercent: gas.he,
      fillPressureBar: fillPressureBar,
      tempC: _finiteOrNull(reading.tempC),
      baroHpa: _finiteOrNull(reading.baroHpa),
      modPpo2s: modPpo2s,
      stable: stable,
      notes: notes,
      desiredMix: desired,
      gasRole: selection.roleFor(desired, gas.o2, blendRole: blend?.role),
      isResidual: selection.residual,
    ),
  );
}

double? _finiteOrNull(double? v) => v != null && v.isFinite ? v : null;
