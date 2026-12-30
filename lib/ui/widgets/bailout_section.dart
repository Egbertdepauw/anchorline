/// BailoutSection — renders the output of the bailout planner.
///
/// Takes a [BailoutResult] and renders:
///   1. Section header
///   2. Scenario banner (blue for A / user tanks, amber for B / standard gases)
///   3. 3-tile summary row (total time · total volume · available or stages)
///   4. Per-stop ascent table
///   5. Verdict banner (green / amber / red by sufficiency)
library;

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../analysis/bailout/bailout_result.dart';
import '../../analysis/bailout/tank_recommender.dart' show aluminiumFillNote;
import '../../analysis/bailout/icd.dart'
    show IcdRisk, IcdSeverity, detectIcdRisks;
import '../../analysis/bailout/team_bailout.dart'
    show TeamCarry, TeamGasStage;
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;
import '../../analysis/deco/deco_planner.dart' show standardSwitchDepth;
import '../../analysis/deco/ppo2_limits.dart'
    show kDecoPpo2MaxDefault, ppo2SwitchDepth;
import '../../analysis/gas_naming.dart' show gasMixName;
import '../components/section_header.dart';
import '../theme/safety_colors.dart';
import '../theme/tokens.dart';
import 'ppo2_banner.dart';
import 'stop_ladder_table.dart';
import '../util/format.dart';

class BailoutSection extends StatelessWidget {
  final BailoutResult? result; // null while loading
  final double triggerDepthMeters;
  final int sacBottom;
  final int sacDeco;
  final bool bailoutCapableDiluent;

  /// Dive runtime accumulated before the bailout trigger (i.e. depth/time
  /// from descent + bottom phase up to the deepest sample). The stop table
  /// adds bailout-leg durations on top of this so the RUNTIME column shows
  /// total elapsed dive time, not just elapsed-since-trigger.
  final Duration bottomTimeBeforeTrigger;

  /// Team-bailout per-diver carry suggestion. Empty when the dive has no
  /// buddies (team size 1) — the solo verdict already IS the carry.
  final List<TeamCarry> teamCarry;

  /// Highest ppO₂ a deco gas may be switched to. Sets the switch depth of
  /// the intermediate gas the Team tab suggests (#435).
  final double decoPpo2Max;

  /// Labels of cylinders linked to two different mixes. Their gas isn't in
  /// [result], and the section says so (#434).
  final List<String> mixConflictCylinders;

  /// The overhead switch (#417): null hides it (not a CCR dive), else its
  /// value in force. [onOverheadChanged] stores the diver's choice.
  final bool? overhead;
  final ValueChanged<bool>? onOverheadChanged;

  /// The switch is on but the profile has no turn: the check below is the
  /// open-water one, and says so.
  final bool overheadNoTurn;

  /// The profile doesn't show the turn, so the exit starts at an estimated
  /// point of the dive (#426).
  final bool overheadTurnIsEstimate;

  const BailoutSection({
    super.key,
    required this.result,
    required this.triggerDepthMeters,
    required this.sacBottom,
    required this.sacDeco,
    required this.bailoutCapableDiluent,
    this.bottomTimeBeforeTrigger = Duration.zero,
    this.teamCarry = const [],
    this.decoPpo2Max = kDecoPpo2MaxDefault,
    this.mixConflictCylinders = const [],
    this.overhead,
    this.onOverheadChanged,
    this.overheadNoTurn = false,
    this.overheadTurnIsEstimate = false,
  });

  // ── Colour helpers ──────────────────────────────────────────────────

  Color get _scenarioAccent => result?.scenario == BailoutScenario.tanksDefined
      ? SafetyColors.info
      : SafetyColors.warning;

  Color get _verdictAccent {
    return switch (result?.verdict) {
      BailoutVerdict.sufficient => SafetyColors.success,
      BailoutVerdict.partialShortfall => SafetyColors.warning,
      BailoutVerdict.insufficient => SafetyColors.danger,
      null => SafetyColors.warning,
    };
  }

  // ── Scenario banner copy ────────────────────────────────────────────

  String _scenarioBanner() {
    final depth = triggerDepthMeters.toStringAsFixed(0);
    if (result?.scenario == BailoutScenario.standardGases) {
      return 'Standard gases — no user bailout tanks defined. '
          'Worst-case bailout from $depth m · bottom SAC $sacBottom L/min · '
          'deco SAC $sacDeco L/min.';
    }
    return 'User-defined bailout tanks. '
        'Worst-case bailout from $depth m · bottom SAC $sacBottom L/min · '
        'deco SAC $sacDeco L/min.';
  }

  // ── Volume accounting ───────────────────────────────────────────────

  double _totalVolumeL() {
    if (result == null) return 0;
    return result!.perGas.values.fold(0.0, (sum, u) => sum + u.requiredL);
  }

  double? _totalAvailableL() {
    if (result == null) return null;
    if (result!.scenario != BailoutScenario.tanksDefined) return null;
    double total = 0;
    for (final u in result!.perGas.values) {
      if (u.availableL == null) return null;
      total += u.availableL!;
    }
    return total;
  }

  int? _stagesNeeded() {
    if (result == null) return null;
    if (result!.scenario != BailoutScenario.standardGases) return null;
    // Sum tanks across all gases (a single gas that overflows one tank
    // contributes multiple stages — the user carries N cylinders of
    // the same gas to cover the required volume).
    return result!.perGas.values
        .where((u) => u.recommendedTank != null)
        .fold<int>(0, (sum, u) => sum + u.recommendedTank!.count);
  }

  // ── Summary tile label/value for the third column ──────────────────

  (String, String) _thirdTile() {
    if (result?.scenario == BailoutScenario.standardGases) {
      final n = _stagesNeeded();
      return ('Stages needed', n == null ? '—' : '$n');
    }
    final avail = _totalAvailableL();
    return ('Available', avail == null ? '—' : '${avail.round()} L');
  }

  // ── Build ───────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final r = result;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SectionHeader('Bailout'),
        const Text(
          'Bailout — worst case from max depth',
          style: AppTypography.caption,
        ),
        const SizedBox(height: Spacing.xs),
        if (overhead != null)
          SwitchListTile(
            key: const Key('overhead-switch'),
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: const Text('Overhead: exit the way you came in'),
            value: overhead!,
            onChanged: onOverheadChanged,
          ),
        if (r == null) ...[
          const SizedBox(height: Spacing.lg),
          const Center(child: CircularProgressIndicator()),
          const SizedBox(height: Spacing.lg),
        ] else ...[
          // ── Scenario banner (always above any tabs) ─────────────────
          _Banner(
            accent: _scenarioAccent,
            child: Text(
              _scenarioBanner(),
              style: AppTypography.caption.copyWith(
                color: context.palette.textSecondary,
              ),
            ),
          ),
          for (final label in mixConflictCylinders)
            _Banner(
              accent: SafetyColors.warning,
              child: Text(
                '$label is linked to two different mixes, so its gas is not '
                'counted. Correct the gas mixes on the Equipment tab.',
                style: AppTypography.caption.copyWith(
                  color: context.palette.textPrimary,
                ),
              ),
            ),
          if (overheadNoTurn) ...[
            Text(
              'No turn found in this profile, so this is the open-water '
              'check from the deepest point.',
              style: AppTypography.caption.copyWith(
                color: context.palette.textSecondary,
              ),
            ),
          ] else if (r.routeDuration != null) ..._overheadLines(context, r),
          const SizedBox(height: Spacing.sm),

          if (teamCarry.isEmpty)
            _buildSoloContent(context, r, scheme)
          else
            _buildTabbedContent(context, r, scheme),
        ],
      ],
    );
  }

  // ── Overhead lines ─────────────────────────────────────────────────────

  /// Where the exit starts, and where each stage is picked up.
  List<Widget> _overheadLines(BuildContext context, BailoutResult r) {
    final style = AppTypography.caption.copyWith(
      color: context.palette.textPrimary,
    );
    final turnMin = bottomTimeBeforeTrigger.inMinutes;
    final routeMin = r.routeDuration!.inMinutes;
    return [
      Text(
        '${overheadTurnIsEstimate ? 'Overhead exit from an estimated turn at' : 'Overhead exit from the turn at'} '
        '$turnMin min, '
        '${triggerDepthMeters.toStringAsFixed(0)} m · route $routeMin min',
        style: style,
      ),
      if (overheadTurnIsEstimate)
        _Banner(
          accent: SafetyColors.warning,
          child: Text(
            'This profile does not show where you turned, so the exit starts '
            'from the middle of the time where you may have turned. If you '
            'turned later, you need more gas than this.',
            style: style,
          ),
        ),
      for (final p in r.stagePickups)
        Text(
          '${gasMixName(p.gas.oxygenPercent, p.gas.heliumPercent)} picked up '
          'at ${p.depthMeters.toStringAsFixed(0)} m, '
          '${p.minutesIntoExit.round()} min into the exit',
          style: style,
        ),
    ];
  }

  // ── Tabbed wrapper ─────────────────────────────────────────────────────

  Widget _buildTabbedContent(
      BuildContext context, BailoutResult r, ColorScheme scheme) {
    return DefaultTabController(
      length: 2,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const TabBar(
            tabs: [Tab(text: 'Solo'), Tab(text: 'Team')],
            isScrollable: false,
          ),
          const SizedBox(height: Spacing.sm),
          // No fixed TabBarView height — instead select via the inherited
          // controller so each tab body sizes to its content. The bailout
          // stop table can be ~25 rows on a deep dive; a Team view is only
          // a handful of lines. Letting each tab size to its content keeps
          // the parent ListView's scroll height honest.
          Builder(builder: (context) {
            final controller = DefaultTabController.of(context);
            return AnimatedBuilder(
              animation: controller,
              builder: (_, _) {
                return controller.index == 0
                    ? _buildSoloContent(context, r, scheme)
                    : _buildTeamContent(context, r);
              },
            );
          }),
        ],
      ),
    );
  }

  // ── Solo content (the worst-case ascent + table + verdict) ────────────

  Widget _buildSoloContent(
      BuildContext context, BailoutResult r, ColorScheme scheme) {
    final icdRisks = detectIcdRisks(r.stops);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Summary row
        IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: _SummaryTile(
                  label: 'Total time',
                  value: formatWholeMinutes(r.totalTime),
                  scheme: scheme,
                ),
              ),
              const SizedBox(width: Spacing.sm),
              Expanded(
                child: _SummaryTile(
                  label: 'Total vol',
                  value: '${_totalVolumeL().round()} L',
                  scheme: scheme,
                ),
              ),
              const SizedBox(width: Spacing.sm),
              Expanded(
                child: _SummaryTile(
                  label: _thirdTile().$1,
                  value: _thirdTile().$2,
                  scheme: scheme,
                ),
              ),
            ],
          ),
        ),
        // Per-stop table
        if (r.stops.isNotEmpty) ...[
          const SizedBox(height: Spacing.md),
          StopLadderTable(
            stops: r.stops,
            scheme: scheme,
            startingRuntime: bottomTimeBeforeTrigger,
          ),
        ],
        // PPO₂ and ICD warnings (above verdict so they're seen before the
        // green/amber verdict colour conditions the diver's read of the plan).
        if (r.unsolvedStopDepthMeters != null) ...[
          const SizedBox(height: Spacing.sm),
          _UnsolvedBanner(depthMeters: r.unsolvedStopDepthMeters!),
        ],
        if (r.ppo2Warnings.isNotEmpty) ...[
          const SizedBox(height: Spacing.sm),
          Ppo2Banner(
            warnings: r.ppo2Warnings,
            hint: 'Add a bailout gas that is breathable at that depth.',
          ),
        ],
        if (icdRisks.isNotEmpty) ...[
          const SizedBox(height: Spacing.sm),
          _IcdBanner(risks: icdRisks),
        ],
        // Verdict banner
        const SizedBox(height: Spacing.sm),
        _Banner(
          accent: _verdictAccent,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final line in r.verdictDetails)
                Text(
                  line,
                  style: AppTypography.caption.copyWith(
                    color: context.palette.textPrimary,
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  // ── Team content (per-diver carry) ────────────────────────────────────

  Widget _buildTeamContent(BuildContext context, BailoutResult r) {
    final icdRisks = detectIcdRisks(r.stops);
    // A diver's own gases can force a switch the solo plan doesn't have.
    // Severe ones always show, marginal ones only when the solo banner
    // above doesn't already list the same switch.
    bool inSolo(IcdRisk x) => icdRisks.any(
        (y) => y.fromGas == x.fromGas && y.toGas == x.toGas);
    final diverRisks = {
      for (final d in teamCarry)
        d.diverIndex: [
          for (final x in d.icdRisks)
            if (x.severity == IcdSeverity.severe || !inSolo(x)) x,
        ],
    };
    final severeRisks = [
      for (final x in icdRisks)
        if (x.severity == IcdSeverity.severe) x,
      for (final list in diverRisks.values)
        for (final x in list)
          if (x.severity == IcdSeverity.severe) x,
    ];
    final hasSevere = severeRisks.isNotEmpty;

    // Suggest a missing standard intermediate for the first severe
    // switch: one whose helium lies between the two flagged mixes, so it
    // splits the helium drop instead of adding to it. TX 21/35 first
    // (deepest standard intermediate), then TX 35/25. It only helps when
    // the diver can be on it before the flagged switch, which a low deco
    // ppO₂ limit can rule out (#435).
    final teamGases = <DiveGasMix>{};
    for (final d in teamCarry) {
      for (final s in d.stages) {
        teamGases.add(s.gas);
      }
    }
    bool hasMix(int o2, int he) =>
        teamGases.any((g) => g.oxygenPercent == o2 && g.heliumPercent == he);
    String? suggestion;
    if (hasSevere) {
      final severe = severeRisks.first;
      bool between(int he) =>
          he < severe.fromGas.heliumPercent && he > severe.toGas.heliumPercent;
      for (final (o2, he) in const [(21, 35), (35, 25)]) {
        final mix = DiveGasMix(
            oxygenPercent: o2, heliumPercent: he, isDiluent: false);
        final depth = math.min(
            standardSwitchDepth(mix), ppo2SwitchDepth(mix, decoPpo2Max));
        if (!between(he) ||
            hasMix(o2, he) ||
            depth <= severe.switchDepthMeters) {
          continue;
        }
        suggestion =
            'TX $o2/$he (${depth.toStringAsFixed(0)} m switch depth)';
        break;
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Banner(
          accent: SafetyColors.info,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Team of ${teamCarry.length} — suggested per-diver carry',
                style: AppTypography.caption.copyWith(
                  color: context.palette.textSecondary,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                'Each diver carries a full bottom stage, sized from their own '
                'ascent. Deco gas is shared: each carrier of a gas takes an '
                'equal part of the most any of them needs.',
                style: AppTypography.caption.copyWith(
                  color: context.palette.textSecondary,
                ),
              ),
              const SizedBox(height: 4),
              for (final diver in teamCarry) ...[
                Text(
                  'Diver ${diver.diverIndex}',
                  style: AppTypography.caption.copyWith(
                    color: context.palette.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                for (final s in diver.stages)
                  Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _formatStage(s),
                          style: AppTypography.caption.copyWith(
                            color: context.palette.textPrimary,
                          ),
                        ),
                        if (s.tank != null && aluminiumFillNote(s.tank!) != null)
                          Text(
                            '  ${aluminiumFillNote(s.tank!)}',
                            style: AppTypography.caption.copyWith(
                              color: context.palette.textSecondary,
                            ),
                          ),
                      ],
                    ),
                  ),
                const SizedBox(height: 4),
              ],
            ],
          ),
        ),
        if (r.unsolvedStopDepthMeters != null) ...[
          const SizedBox(height: Spacing.sm),
          _UnsolvedBanner(depthMeters: r.unsolvedStopDepthMeters!),
        ],
        if (r.ppo2Warnings.isNotEmpty) ...[
          const SizedBox(height: Spacing.sm),
          Ppo2Banner(
            warnings: r.ppo2Warnings,
            hint: 'Add a bailout gas that is breathable at that depth.',
          ),
        ],
        // Each diver's own ascent, on their own gases only.
        for (final diver in teamCarry) ...[
          if (diver.unsolvedStopDepthMeters != null) ...[
            const SizedBox(height: Spacing.sm),
            _UnsolvedBanner(
              depthMeters: diver.unsolvedStopDepthMeters!,
              who: 'Diver ${diver.diverIndex}',
            ),
          ],
          if (diver.ppo2Warnings.isNotEmpty) ...[
            const SizedBox(height: Spacing.sm),
            Ppo2Banner(
              warnings: diver.ppo2Warnings,
              hint: 'Diver ${diver.diverIndex}, on their own gases. '
                  'Add a bailout gas that is breathable at that depth.',
            ),
          ],
          if (diverRisks[diver.diverIndex]!.isNotEmpty) ...[
            const SizedBox(height: Spacing.sm),
            _IcdBanner(
              risks: diverRisks[diver.diverIndex]!,
              who: 'Diver ${diver.diverIndex}',
            ),
          ],
        ],
        if (icdRisks.isNotEmpty) ...[
          const SizedBox(height: Spacing.sm),
          _IcdBanner(risks: icdRisks),
        ],
        if (suggestion != null) ...[
          const SizedBox(height: Spacing.sm),
          _Banner(
            accent: SafetyColors.warning,
            child: Text(
              'Suggestion: add $suggestion to one diver\'s carry to '
              'shrink the helium gradient at the bottom-mix switch.',
              style: AppTypography.caption.copyWith(
                color: context.palette.textPrimary,
              ),
            ),
          ),
        ],
      ],
    );
  }

  /// "  TMX 9/68 — 900 L → AL40 @ 158 bar"
  static String _formatStage(TeamGasStage stage) {
    final mix = formatDiveGasMix(stage.gas);
    final vol = stage.perStageVolumeL.round();
    final tank = stage.tank;
    if (tank == null) return '  $mix — $vol L';
    final count = tank.count > 1 ? '${tank.count}× ' : '';
    return '  $mix — $vol L → $count${tank.tank.name} @ '
        '${tank.minFillPressureBar} bar';
  }
}

/// Red banner for a stop the bailout gases can't clear (#293), in both
/// the Solo and Team views: the volumes above it don't make a plan.
class _UnsolvedBanner extends StatelessWidget {
  const _UnsolvedBanner({required this.depthMeters, this.who});

  final double depthMeters;

  /// Names the diver whose own gases fail, in the Team view.
  final String? who;

  @override
  Widget build(BuildContext context) {
    const accent = SafetyColors.danger;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: Spacing.xs),
      padding: const EdgeInsets.all(Spacing.sm + 2),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.12),
        borderRadius: Radii.cardBr,
        border: const Border(left: BorderSide(color: accent, width: 3)),
      ),
      child: Text(
        '${who == null ? '' : '$who: '}Deco does not clear: the stop at ${depthMeters.toStringAsFixed(0)} m '
        'still blocks the ascent after 10 h on these gases. Add a gas that '
        'can complete the deco.',
        style: AppTypography.caption.copyWith(
          color: context.palette.textPrimary,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

/// ICD risk banner — amber for marginal, red for severe. Lists each flagged
/// switch with its from/to gases, switch depth, and the rule it broke.
class _IcdBanner extends StatelessWidget {
  const _IcdBanner({required this.risks, this.who});

  final List<IcdRisk> risks;

  /// Names the diver whose own ascent has the switch, in the Team view.
  final String? who;

  @override
  Widget build(BuildContext context) {
    final anySevere = risks.any((r) => r.severity == IcdSeverity.severe);
    final accent = anySevere
        ? SafetyColors.danger
        : SafetyColors.warning;
    final header = anySevere
        ? 'ICD risk — severe gas switch(es) detected'
        : 'ICD risk — switch breaks the rule of fifths';
    final title = who == null ? header : '$who: $header';
    return Container(
      margin: const EdgeInsets.symmetric(vertical: Spacing.xs),
      padding: const EdgeInsets.all(Spacing.sm + 2),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.12),
        borderRadius: Radii.cardBr,
        border: Border(left: BorderSide(color: accent, width: 3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: AppTypography.caption.copyWith(
              color: context.palette.textPrimary,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 2),
          for (final risk in risks)
            Text(
              _formatRisk(risk),
              style: AppTypography.caption.copyWith(
                color: context.palette.textSecondary,
              ),
            ),
          const SizedBox(height: 4),
          Text(
            'Rule of fifths: ΔN₂ should not exceed |ΔHe|/5. Inserting an '
            'intermediate trimix reduces the helium gradient at each switch.',
            style: AppTypography.caption.copyWith(
              color: context.palette.textSecondary,
              fontStyle: FontStyle.italic,
            ),
          ),
        ],
      ),
    );
  }

  static String _formatRisk(IcdRisk r) {
    final from = formatDiveGasMix(r.fromGas);
    final to = formatDiveGasMix(r.toGas);
    final depth = r.switchDepthMeters.toStringAsFixed(0);
    final severity = r.severity == IcdSeverity.severe ? 'severe' : 'marginal';
    final dN2 = r.deltaN2 >= 0 ? '+${r.deltaN2}' : '${r.deltaN2}';
    return '  • $from → $to at $depth m '
        '(ΔN₂ $dN2 / ΔHe ${r.deltaHe} — $severity)';
  }
}

// ── Private sub-widgets ─────────────────────────────────────────────────────

/// Left-accented banner used for scenario + verdict strips.
class _Banner extends StatelessWidget {
  const _Banner({required this.accent, required this.child});

  final Color accent;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.symmetric(vertical: Spacing.xs),
      padding: const EdgeInsets.all(Spacing.sm + 2),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.12),
        borderRadius: Radii.cardBr,
        border: Border(
          left: BorderSide(color: accent, width: 3),
        ),
      ),
      child: child,
    );
  }
}

/// Single labelled stat tile used inside the 3-column summary row.
class _SummaryTile extends StatelessWidget {
  const _SummaryTile({
    required this.label,
    required this.value,
    required this.scheme,
  });

  final String label;
  final String value;
  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: Spacing.sm,
        vertical: Spacing.xs,
      ),
      decoration: BoxDecoration(
        color: context.palette.surfaceRaised,
        borderRadius: Radii.cardBr,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label.toUpperCase(),
            style: AppTypography.label.copyWith(
              color: scheme.outlineVariant,
              fontSize: 10,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            value,
            style: AppTypography.readoutSm.copyWith(
              color: context.palette.textPrimary,
            ),
          ),
        ],
      ),
    );
  }
}

