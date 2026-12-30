import 'package:material_ui/material_ui.dart';

import '../../analysis/cell_health.dart';
import '../theme/safety_colors.dart';
import '../theme/tokens.dart';

class CellHealthStrip extends StatelessWidget {
  final CellHealth health;
  final int slot;

  const CellHealthStrip({
    super.key,
    required this.health,
    required this.slot,
  });

  @override
  Widget build(BuildContext context) {
    final hasAge = health.ageMonths != null;
    final hasMv = health.mvStatus != CellMvStatus.insufficientData;
    if (!hasAge && !hasMv) return const SizedBox.shrink();

    final theme = Theme.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (hasAge) _ageBar(theme),
        if (hasAge) const SizedBox(height: 8),
        Row(children: [_mvPill(theme, context.palette)]),
      ],
    );
  }

  Widget _ageBar(ThemeData theme) {
    final months = health.ageMonths!;
    final fraction = (months / kCellAgeLimitMonths).clamp(0.0, 1.0);
    final Color color;
    if (months < kCellAgeWarningMonths) {
      color = SafetyColors.success;
    } else if (months < kCellAgeLimitMonths) {
      color = SafetyColors.warning;
    } else {
      color = SafetyColors.danger;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(3),
          child: LinearProgressIndicator(
            value: fraction,
            minHeight: 6,
            backgroundColor: theme.colorScheme.onSurface.withValues(alpha: 0.1),
            valueColor: AlwaysStoppedAnimation<Color>(color),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          '${months.toStringAsFixed(1)} mo / $kCellAgeLimitMonths mo  ·  ${health.diveCount} dives',
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.onSurface.withValues(alpha: 0.7),
          ),
        ),
      ],
    );
  }

  Widget _mvPill(ThemeData theme, ThemePalette palette) {
    final (emoji, label, color) = switch (health.mvStatus) {
      CellMvStatus.healthy => ('🟢', 'Healthy', SafetyColors.success),
      CellMvStatus.watch => ('🟡', 'Watch', SafetyColors.warning),
      CellMvStatus.replace => ('🔴', 'Replace', SafetyColors.danger),
      CellMvStatus.insufficientData =>
        ('⚪', 'Insufficient data', palette.textMuted),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Text(
        '$emoji  $label',
        style: theme.textTheme.labelMedium,
      ),
    );
  }
}
