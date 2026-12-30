import 'package:material_ui/material_ui.dart';

import '../../../analyzer/transport/analyzer_transport_options.dart'
    show analyzerBridgeAvailable;
import '../../../labels/label_print_service.dart';
import '../../components/setting_row.dart';
import '../../input/number_field.dart';
import '../../input/parse_decimal.dart';
import '../../notifiers/settings_notifier.dart';
import '../../theme/tokens.dart';
import '../../widgets/analyzer_bridge_settings_section.dart';
import '../../widgets/label_printer_settings_section.dart';
import 'settings_fields.dart';

/// Gas: blending, the analyzer and the label printer, in the order of the Gas
/// destination's tabs.
class GasSettingsTab extends StatelessWidget {
  const GasSettingsTab({
    super.key,
    required this.notifier,
    this.labelPrinting,
  });

  final SettingsNotifier notifier;
  final LabelPrintService? labelPrinting;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: notifier,
      builder: (context, _) => ListView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        children: [
          SettingsGroup(
            title: 'Blending prices',
            children: [
              SettingRow(
                title: 'Oxygen',
                control: SettingNumberField(
                  key: const ValueKey('settings-blend-o2-cost'),
                  value: notifier.blendOxygenCostPerLitre,
                  fractionDigits: 3,
                  suffix: '/ L',
                  onChanged: (v) =>
                      notifier.setBlendOxygenCostPerLitre(v.toDouble()),
                ),
              ),
              SettingRow(
                title: 'Helium',
                control: SettingNumberField(
                  key: const ValueKey('settings-blend-he-cost'),
                  value: notifier.blendHeliumCostPerLitre,
                  fractionDigits: 3,
                  suffix: '/ L',
                  onChanged: (v) =>
                      notifier.setBlendHeliumCostPerLitre(v.toDouble()),
                ),
              ),
              SettingRow(
                title: 'Top-off fill fee',
                helper: 'Air or nitrox, per fill',
                control: SettingNumberField(
                  key: const ValueKey('settings-blend-air-fee'),
                  value: notifier.blendAirFlatFee,
                  fractionDigits: 2,
                  onChanged: (v) => notifier.setBlendAirFlatFee(v.toDouble()),
                ),
              ),
            ],
          ),
          SettingsGroup(
            title: 'Blend tab starts with',
            children: [
              SettingRow(
                title: 'Top-off gas',
                control: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SettingNumberField(
                      key: const ValueKey('settings-blend-topoff-o2'),
                      value: notifier.blendTopoffOxygenPercent,
                      suffix: '%',
                      width: 72,
                      decimal: false,
                      onChanged: (v) => notifier.setBlendTopoff(
                          v.toInt(), notifier.blendTopoffHeliumPercent),
                    ),
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: Spacing.xs),
                      child: Text('/'),
                    ),
                    SettingNumberField(
                      key: const ValueKey('settings-blend-topoff-he'),
                      value: notifier.blendTopoffHeliumPercent,
                      suffix: '%',
                      width: 72,
                      decimal: false,
                      onChanged: (v) => notifier.setBlendTopoff(
                          notifier.blendTopoffOxygenPercent, v.toInt()),
                    ),
                  ],
                ),
              ),
              SettingRow(
                title: 'Fill order',
                // Capped and expanded, so the label ellipsizes rather than
                // overflowing on a narrow phone or at large text.
                control: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 170),
                  child: DropdownButton<String>(
                    key: const ValueKey('settings-blend-sequence'),
                    value: notifier.blendFillSequence,
                    isDense: true,
                    isExpanded: true,
                    items: const [
                      DropdownMenuItem(
                        value: 'heThenO2ThenTopoff',
                        child: _OrderLabel('He → O₂ → top-off'),
                      ),
                      DropdownMenuItem(
                        value: 'o2ThenHeThenTopoff',
                        child: _OrderLabel('O₂ → He → top-off'),
                      ),
                      DropdownMenuItem(
                        value: 'o2ThenTopoffThenHe',
                        child: _OrderLabel('O₂ → top-off → He'),
                      ),
                    ],
                    onChanged: (v) {
                      if (v != null) notifier.setBlendFillSequence(v);
                    },
                  ),
                ),
              ),
              SettingRow(
                title: 'Real-gas maths (Z)',
                helper: 'Off: ideal gas',
                onTap: () =>
                    notifier.setBlendUseRealGas(!notifier.blendUseRealGas),
                control: Switch(
                  key: const ValueKey('settings-blend-real-gas'),
                  value: notifier.blendUseRealGas,
                  onChanged: notifier.setBlendUseRealGas,
                ),
              ),
              SettingRow(
                title: 'Fill / settled temp',
                control: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SettingNumberField(
                      key: const ValueKey('settings-blend-fill-temp'),
                      value: notifier.blendFillTempC,
                      fractionDigits: 0,
                      suffix: '°C',
                      width: 76,
                      signed: true,
                      min: -20,
                      max: 80,
                      onChanged: (v) => notifier.setBlendFillTempC(v.toDouble()),
                    ),
                    const SizedBox(width: Spacing.sm),
                    SettingNumberField(
                      key: const ValueKey('settings-blend-settled-temp'),
                      value: notifier.blendSettledTempC,
                      fractionDigits: 0,
                      suffix: '°C',
                      width: 76,
                      signed: true,
                      min: -20,
                      max: 80,
                      onChanged: (v) =>
                          notifier.setBlendSettledTempC(v.toDouble()),
                    ),
                  ],
                ),
              ),
              SettingRow(
                title: 'Settle time (min)',
                control: SettingNumberField(
                  key: const ValueKey('settings-blend-settle-minutes'),
                  value: notifier.blendSettleMinutes,
                  width: 76,
                  decimal: false,
                  max: 1440,
                  onChanged: (v) => notifier.setBlendSettleMinutes(v.toInt()),
                ),
              ),
              SettingRow(
                title: 'Diluent cylinder up to (L)',
                control: SettingNumberField(
                  key: const ValueKey('settings-blend-diluent-max-l'),
                  value: notifier.blendDiluentMaxL,
                  suffix: 'L',
                  width: 76,
                  onChanged: (v) => notifier.setBlendDiluentMaxL(v.toDouble()),
                ),
              ),
            ],
          ),
          SettingsGroup(
            title: 'Analyzer',
            children: [
              SettingBlock(
                title: 'MOD rows at ppO₂',
                child: _ModChips(notifier: notifier),
              ),
              SettingRow(
                title: 'Fill pressure starts at',
                control: SettingNumberField(
                  key: const ValueKey('settings-fill-pressure-start'),
                  value: notifier.analyzerFillPressureStartBar,
                  suffix: 'bar',
                  width: 104,
                  onChanged: (v) =>
                      notifier.setAnalyzerFillPressureStartBar(v.toDouble()),
                ),
              ),
            ],
          ),
          if (labelPrinting != null)
            SettingsGroup(
              title: 'Label printer',
              children: [
                LabelPrinterSettingsSection(
                  settings: notifier,
                  printing: labelPrinting!,
                ),
              ],
            ),
          if (analyzerBridgeAvailable)
            SettingsGroup(
              title: 'Analyzer bridge',
              children: [
                AnalyzerBridgeSettingsSection(settings: notifier),
              ],
            ),
        ],
      ),
    );
  }
}

class _OrderLabel extends StatelessWidget {
  const _OrderLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) =>
      Text(text, maxLines: 1, overflow: TextOverflow.ellipsis);
}

/// The MOD ppO₂ limits as chips with a ✕ each (none on the last one left),
/// and a "+ Add" chip that opens a dialog.
class _ModChips extends StatelessWidget {
  const _ModChips({required this.notifier});

  final SettingsNotifier notifier;

  @override
  Widget build(BuildContext context) {
    final palette = context.palette;
    final limits = notifier.analyzerModPpo2s;
    return Wrap(
      spacing: Spacing.sm,
      runSpacing: Spacing.sm,
      children: [
        for (final p in limits)
          Container(
            key: ValueKey('settings-mod-ppo2-$p'),
            constraints: const BoxConstraints(minHeight: 36),
            padding: EdgeInsets.only(
                left: Spacing.md, right: limits.length > 1 ? 0 : Spacing.md),
            decoration: BoxDecoration(
              color: palette.surfaceRaised,
              borderRadius: Radii.chipBr,
              border: Border.all(color: palette.surfaceBezel),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('$p',
                    style: AppTypography.readoutMd
                        .copyWith(color: palette.textPrimary, fontSize: 13)),
                if (limits.length > 1)
                  InkResponse(
                    key: ValueKey('settings-mod-ppo2-$p-remove'),
                    // Read the list at tap time, not from this build: two
                    // quick taps must both land.
                    onTap: () => notifier.setAnalyzerModPpo2s(
                        notifier.analyzerModPpo2s.where((l) => l != p)),
                    radius: 22,
                    // 44 pt hit area; the chip stays 36 pt high and the
                    // target overhangs it vertically.
                    child: SizedBox(
                      width: 44,
                      height: 44,
                      child: Icon(Icons.close,
                          size: 14, color: palette.textMuted),
                    ),
                  ),
              ],
            ),
          ),
        InkWell(
          key: const ValueKey('settings-mod-ppo2-add'),
          onTap: () => _add(context),
          borderRadius: Radii.chipBr,
          child: Container(
            constraints: const BoxConstraints(minHeight: 36),
            padding: const EdgeInsets.symmetric(horizontal: Spacing.md),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: palette.surfaceRaised,
              borderRadius: Radii.chipBr,
              border: Border.all(color: palette.surfaceBezel),
            ),
            child: Text('+ Add',
                style: AppTypography.body.copyWith(
                    color: palette.accentPrimary,
                    fontWeight: FontWeight.w600)),
          ),
        ),
      ],
    );
  }

  Future<void> _add(BuildContext context) async {
    final value = await showDialog<double>(
      context: context,
      builder: (_) => const _AddModDialog(),
    );
    if (value != null) {
      await notifier
          .setAnalyzerModPpo2s([...notifier.analyzerModPpo2s, value]);
    }
  }
}

class _AddModDialog extends StatefulWidget {
  const _AddModDialog();

  @override
  State<_AddModDialog> createState() => _AddModDialogState();
}

class _AddModDialogState extends State<_AddModDialog> {
  final _ctrl = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _submit() {
    final v = parseDecimal(_ctrl.text);
    const min = SettingsNotifier.analyzerModPpo2Min;
    const max = SettingsNotifier.analyzerModPpo2Max;
    final rounded = v == null ? null : (v * 100).round() / 100;
    if (rounded == null || rounded < min || rounded > max) {
      setState(() => _error =
          'Enter a ppO₂ from ${min.toStringAsFixed(1)} to ${max.toStringAsFixed(1)}');
      return;
    }
    Navigator.of(context).pop(rounded);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Add MOD limit'),
      content: NumberField(
        key: const ValueKey('settings-mod-ppo2-input'),
        controller: _ctrl,
        autofocus: true,
        decoration: InputDecoration(
          labelText: 'ppO₂ (bar)',
          hintText: '1.6',
          errorText: _error,
        ),
        onSubmitted: _submit,
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('settings-mod-ppo2-add-confirm'),
          onPressed: _submit,
          child: const Text('Add'),
        ),
      ],
    );
  }
}
