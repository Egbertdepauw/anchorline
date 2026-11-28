# Plan

Where: **Plan** tab in the bottom bar.

![The empty planner: name field, Save, open and new plan buttons, Plan and Bailout tabs, and the Settings, Gases, Segments and Output sections](images/plan-1.png)

![The planner with one gas, Air 21/0, and one 40 m, 25 min segment at setpoint 1.3](images/plan-2.png)

![The output: a depth chart and the dive plan table with totals](images/plan-3.png)

## What it's for

A gas and deco calculator: you describe gases and segments, the app computes the ascent and the numbers around it. It is not diving advice.

## On this screen

- **Name this plan…**, **Save**, the folder button and the new-plan button: name and save a plan, reopen one, or start a blank one.
- **Plan** and **Bailout** tabs: the plan and its bailout.
- **SETTINGS**: a collapsed summary such as "CC · 30/85 · 1.3 / 0.7 / 1.4 · 6 m". Tap it to set mode (**CC** or **OC**), algorithm (**ZHL-16C** or **VPM-B**), GF low and high, setpoints and last stop.
- **GASES**: **Add gas** and enter the mix. The app computes each gas's MOD, END and PPO₂.
- **SEGMENTS**: **Add segment** and enter depth, time, gas and, in CC, setpoint.
- **OUTPUT**: the app computes a depth chart and the dive plan table (**DEPTH**, **T**, **RT**, **GAS**, **PPO2**, **END**, density, volume), with the ascent stops, then the totals: **CNS**, **OTU**, **ρ max**, **TTS** and **O₂** used (CC) or gas used per mix (OC).
- **Bailout tab**: you add bailout bottles from the plan's gases under **BAILOUT BOTTLES**. The app computes the **BAILOUT PROFILE**, an ascent on those bottles from your deepest segment, using the breathing rates and ascent rates from [Settings, Planning](/manual/settings-planning). When no bottle is breathable at a depth in that ascent, the app still plans with the nearest mix and shows a red **PPO₂ too high** warning naming the gas, the depth, its PPO₂ and the limit (1.6 bar on the ascent, 1.5 bar for the bottom mix deeper than 65 m).

## Good to know

- Nothing is computed until the plan has a gas and a segment.
