import 'package:material_ui/material_ui.dart';

import '../../components/setting_row.dart';
import '../../components/value_stepper.dart';
import '../../../analysis/bailout/tank_recommender.dart';
import '../../../analysis/deco/ppo2_limits.dart'
    show
        kBottomBailoutPpo2MaxMax,
        kBottomBailoutPpo2MaxMin,
        kDecoPpo2MaxDefault,
        kDecoPpo2MaxMin;
import '../../input/number_field.dart';
import '../../notifiers/settings_notifier.dart';

/// Planning: the bailout planner's numbers. Steppers rather than sliders, so
/// a value is one tap off.
class PlanningTab extends StatelessWidget {
  const PlanningTab({super.key, required this.notifier});

  final SettingsNotifier notifier;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: notifier,
      builder: (context, _) => ListView(
        children: [
          SettingsGroup(
            title: 'Bailout breathing rate (SAC)',
            children: [
              SettingRow(
                title: 'Bottom phase',
                helper: 'Until the first gas switch or half pressure',
                control: ValueStepper(
                  keyPrefix: 'settings-sac-bottom',
                  value: notifier.bailoutSacBottom,
                  min: 10,
                  max: 60,
                  unit: 'L/min',
                  onChanged: notifier.setBailoutSacBottom,
                ),
              ),
              SettingRow(
                title: 'Deco phase',
                helper: 'From the first deco stop to the surface',
                control: ValueStepper(
                  keyPrefix: 'settings-sac-deco',
                  value: notifier.bailoutSacDeco,
                  min: 10,
                  max: 60,
                  unit: 'L/min',
                  onChanged: notifier.setBailoutSacDeco,
                ),
              ),
            ],
          ),
          SettingsGroup(
            title: 'Ascent rate',
            children: [
              SettingRow(
                title: 'To the first stop',
                control: ValueStepper(
                  keyPrefix: 'settings-ascent-fast',
                  value: notifier.bailoutAscentRateFast,
                  min: 3,
                  max: 30,
                  unit: 'm/min',
                  onChanged: notifier.setBailoutAscentRateFast,
                ),
              ),
              SettingRow(
                title: 'Between stops',
                control: ValueStepper(
                  keyPrefix: 'settings-ascent-slow',
                  value: notifier.bailoutAscentRateSlow,
                  min: 3,
                  max: 30,
                  unit: 'm/min',
                  onChanged: notifier.setBailoutAscentRateSlow,
                ),
              ),
            ],
          ),
          SettingsGroup(
            title: 'Your bailout kit',
            children: [
              SettingRow(
                title: 'Diluent is bailout-capable',
                helper:
                    'On: bail out on the diluent. Off: 2–3 L diluent, plan a bottom-mix stage',
                onTap: () =>
                    notifier.setBailoutCapableDiluent(!notifier.bailoutCapableDiluent),
                control: Switch(
                  key: const ValueKey('settings-bailout-diluent'),
                  value: notifier.bailoutCapableDiluent,
                  onChanged: notifier.setBailoutCapableDiluent,
                ),
              ),
              SettingRow(
                title: '6.8 L / 300 bar stage',
                helper: 'Use it in bailout volumes',
                onTap: () => notifier
                    .setTank68L300Available(!notifier.tank68L300Available),
                control: Switch(
                  key: const ValueKey('settings-tank-68'),
                  value: notifier.tank68L300Available,
                  onChanged: notifier.setTank68L300Available,
                ),
              ),
              SettingRow(
                title: '12 L / 300 bar stage',
                helper: 'Use it in bailout volumes',
                onTap: () => notifier
                    .setTank12L300Available(!notifier.tank12L300Available),
                control: Switch(
                  key: const ValueKey('settings-tank-12'),
                  value: notifier.tank12L300Available,
                  onChanged: notifier.setTank12L300Available,
                ),
              ),
              SettingRow(
                title: 'Max fill for aluminium cylinders',
                helper:
                    'Most AL80s are stamped 207 bar. Raise it only if yours are rated for more',
                control: SizedBox(
                  width: 96,
                  child: NumberField(
                    key: const ValueKey('settings-al-max-fill'),
                    value: notifier.aluminiumMaxFillBar,
                    decimal: false,
                    min: kAluminiumStampedBar,
                    max: kAluminiumMaxFillBar,
                    textAlign: TextAlign.end,
                    decoration: const InputDecoration(suffixText: 'bar'),
                    onChanged: (v) {
                      if (v != null) notifier.setAluminiumMaxFillBar(v.toInt());
                    },
                  ),
                ),
              ),
              SettingRow(
                title: 'Bailout reserve per cylinder',
                helper:
                    'Pressure you keep in every bailout cylinder and do not plan to breathe. 0 means no reserve',
                control: SizedBox(
                  width: 96,
                  child: NumberField(
                    key: const ValueKey('settings-bailout-reserve'),
                    value: notifier.bailoutReserveBar,
                    decimal: false,
                    min: 0,
                    max: kBailoutReserveMaxBar,
                    textAlign: TextAlign.end,
                    decoration: const InputDecoration(suffixText: 'bar'),
                    onChanged: (v) {
                      if (v != null) notifier.setBailoutReserveBar(v.toInt());
                    },
                  ),
                ),
              ),
            ],
          ),
          SettingsGroup(
            title: 'Open-circuit gas',
            children: [
              SettingRow(
                title: 'Max ppO₂ for deco gas',
                helper:
                    'Plans and bailouts switch to a deco gas no deeper than this',
                control: SizedBox(
                  width: 96,
                  child: NumberField(
                    key: const ValueKey('settings-deco-ppo2-max'),
                    value: notifier.plannerDecoPpo2Max,
                    min: kDecoPpo2MaxMin,
                    max: kDecoPpo2MaxDefault,
                    textAlign: TextAlign.end,
                    decoration: const InputDecoration(suffixText: 'bar'),
                    onChanged: (v) {
                      if (v != null) {
                        notifier.setPlannerDecoPpo2Max(v.toDouble());
                      }
                    },
                  ),
                ),
              ),
              SettingRow(
                title: 'Max ppO₂ for the bottom bailout gas',
                helper:
                    'Empty: 1.6, or 1.5 below 65 m. With a bailout-capable diluent, 1.4 for your bailout tanks',
                control: SizedBox(
                  width: 96,
                  child: NumberField(
                    key: const ValueKey('settings-bailout-bottom-ppo2-max'),
                    value: notifier.bailoutBottomPpo2Max,
                    min: kBottomBailoutPpo2MaxMin,
                    max: kBottomBailoutPpo2MaxMax,
                    textAlign: TextAlign.end,
                    decoration: const InputDecoration(
                        hintText: 'Not set', suffixText: 'bar'),
                    onChanged: (v) =>
                        notifier.setBailoutBottomPpo2Max(v?.toDouble()),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
