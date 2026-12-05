/// Red banner for gases breathed outside the breathable ppO₂ range (#305,
/// #292): above their limit, or below the hypoxic floor. The planner had
/// no breathable gas there and fell back to this one. Shown in the Bailout
/// section (solo and team) and under the OC dive plan.
library;

import 'package:flutter/material.dart';

import '../../analysis/deco/ppo2_limits.dart' show Ppo2Warning;
import '../theme/safety_colors.dart';
import '../theme/tokens.dart';
import 'stop_ladder_table.dart' show StopLadderTable;

class Ppo2Banner extends StatelessWidget {
  const Ppo2Banner({super.key, required this.warnings, required this.hint});

  final List<Ppo2Warning> warnings;

  /// What the diver can do about it, in italics under the list.
  final String hint;

  /// The banner's heading: too high, too low, or both. It doesn't claim
  /// that no breathable gas exists: a planned level may use the wrong gas
  /// while a good one is in the plan.
  static String title(List<Ppo2Warning> warnings) {
    final low = warnings.any((w) => w.tooLow);
    final high = warnings.any((w) => !w.tooLow);
    final what = low && high
        ? 'PPO₂ out of range'
        : low
            ? 'PPO₂ too low'
            : 'PPO₂ too high';
    return '$what — a gas is breathed outside its limit';
  }

  /// "Tx10/65 at 0 m: 0.10 bar (min 0.16)".
  static String line(Ppo2Warning w) {
    final bound = w.tooLow ? 'min' : 'limit';
    return '${StopLadderTable.mixLabel(w.gas)} at '
        '${w.depthMeters.toStringAsFixed(0)} m: '
        '${w.ppo2.toStringAsFixed(2)} bar '
        '($bound ${_bar(w.limit)})';
  }

  /// 1.5 → "1.5", 0.16 → "0.16", 1.45 → "1.45".
  static String _bar(double v) {
    final s = v.toStringAsFixed(2);
    return s.endsWith('0') ? s.substring(0, s.length - 1) : s;
  }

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
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title(warnings),
            style: AppTypography.caption.copyWith(
              color: context.palette.textPrimary,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 2),
          for (final w in warnings)
            Text(
              '  • ${line(w)}',
              style: AppTypography.caption.copyWith(
                color: context.palette.textSecondary,
              ),
            ),
          const SizedBox(height: 4),
          Text(
            hint,
            style: AppTypography.caption.copyWith(
              color: context.palette.textSecondary,
              fontStyle: FontStyle.italic,
            ),
          ),
        ],
      ),
    );
  }
}
