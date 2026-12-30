import 'package:material_ui/material_ui.dart';

import '../../input/number_field.dart';
import '../../theme/tokens.dart';

InputDecoration _settingDecoration(ThemePalette palette, String? suffix) {
  final border = OutlineInputBorder(
    borderRadius: Radii.chipBr,
    borderSide: BorderSide(color: palette.surfaceBezel),
  );
  return InputDecoration(
    isDense: true,
    filled: true,
    fillColor: palette.surfaceCard,
    suffixText: suffix,
    suffixStyle:
        AppTypography.caption.copyWith(color: palette.textMuted, fontSize: 12),
    contentPadding: const EdgeInsets.symmetric(
        horizontal: Spacing.sm, vertical: Spacing.md),
    border: border,
    enabledBorder: border,
    focusedBorder: border.copyWith(
      borderSide: BorderSide(color: palette.accentPrimary),
    ),
  );
}

/// A compact text field for the right-hand side of a settings row: a fixed
/// width, a mono value and an optional unit suffix. The value is read from
/// [initialValue] once; edits go out through [onChanged]. Text only: numbers
/// use [SettingNumberField].
class SettingTextField extends StatelessWidget {
  const SettingTextField({
    super.key,
    required this.initialValue,
    required this.onChanged,
    this.suffix,
    this.width = 96,
    this.textAlign = TextAlign.end,
  });

  final String initialValue;
  final ValueChanged<String> onChanged;
  final String? suffix;
  final double width;
  final TextAlign textAlign;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return SizedBox(
      width: width,
      child: TextFormField(
        initialValue: initialValue,
        textAlign: textAlign,
        style: AppTypography.readoutSm.copyWith(color: palette.textPrimary),
        onChanged: onChanged,
        decoration: _settingDecoration(palette, suffix),
      ),
    );
  }
}

/// [SettingTextField] for a number, on top of [NumberField]: comma or dot,
/// the right keyboard, and [min] / [max] with an inline error. [onChanged]
/// only gets valid values; the setting keeps its last valid one.
class SettingNumberField extends StatelessWidget {
  const SettingNumberField({
    super.key,
    required this.value,
    required this.onChanged,
    this.suffix,
    this.width = 96,
    this.decimal = true,
    this.signed = false,
    this.min,
    this.max,
    this.fractionDigits,
  });

  final num value;
  final ValueChanged<num> onChanged;
  final String? suffix;
  final double width;
  final bool decimal;
  final bool signed;
  final num? min;
  final num? max;
  final int? fractionDigits;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    return SizedBox(
      width: width,
      child: NumberField(
        value: value,
        decimal: decimal,
        signed: signed,
        min: min,
        max: max,
        fractionDigits: fractionDigits,
        textAlign: TextAlign.end,
        style: AppTypography.readoutSm.copyWith(color: palette.textPrimary),
        decoration: _settingDecoration(palette, suffix),
        onChanged: (v) {
          if (v != null) onChanged(v);
        },
      ),
    );
  }
}
