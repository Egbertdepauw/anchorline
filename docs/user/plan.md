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
- **SEGMENTS**: **Add segment** and enter depth, time, gas and, in CC, setpoint. The plan ascends from your last segment. When a shallower segment follows a deeper one that put you in deco, the plan holds the stops you need on the way up, on the gas you were breathing, before the next segment starts.
- **OUTPUT**: the app computes a depth chart and the dive plan table (**DEPTH**, **T**, **RT**, **GAS**, **PPO2**, **END**, density, volume), with the ascent stops, then the totals: **CNS**, **OTU**, **ρ max**, **Run time** and **O₂** used (CC) or gas used per mix (OC). On OC, a gas breathed above 1.6 bar on a segment, above the deco limit after a switch on the ascent, or below 0.16 bar anywhere (such as a hypoxic mix from the surface) gets a red **PPO₂ too high** or **PPO₂ too low** warning under the table, naming the gas, the depth, its PPO₂ and the limit.
- **Bailout tab**: you add bailout bottles from the plan's gases under **BAILOUT BOTTLES**. The app computes the **BAILOUT PROFILE**, an ascent on those bottles from the end of your deepest segment and with your tissue loading at that point, using the breathing rates, ascent rates and deco PPO₂ limit from [Settings, Planning](/manual/settings-planning). When no bottle is breathable at a depth in that ascent, the app still plans with the nearest mix, shows a red **PPO₂ too high** or **PPO₂ too low** warning naming the gas, the depth, its PPO₂ and the limit, and the verdict is not sufficient. The limits are the deco PPO₂ limit after a switch, 1.6 bar for the bottom mix (1.5 bar deeper than 65 m), and 0.16 bar at the low end: a 10/65 trimix breathed to the surface is 0.10 bar. With **Diluent is bailout-capable** on, a bailout bottle is taken as the bottom mix only up to 1.4 bar. If you fill in **Max ppO₂ for the bottom bailout gas** (Settings, Planning), that value replaces 1.6, 1.5 and 1.4 at every depth: for your bottles, the diluent, the gas the ascent starts on and the warnings. Without a bottle that is breathable there, the app takes your diluent (CC) or gas (OC) at that point as the bottom mix when it is breathable there, and picks a standard mix when it is not. The chart shows your dive up to that point, then the bailout.
- **Overhead bailout**: in a cave, mine or wreck you can't swim up, you have to go back out the way you came in. Under **SETTINGS**, switch on **Overhead: exit the way you came in** and the bailout follows your plan back out instead of rising from the deepest point. The turn is the end of your last segment with time. The exit is your segments in reverse, at the same depths and with the stops you held between levels, and it starts with your tissue loading at the turn. The last part, from the point where the way in only went down, is a normal ascent with stops, but never faster than you came in. The app holds you at a depth on the way out when the ceiling doesn't let you go shallower yet. A deco gas is picked up where your route first went deeper than its MOD, and is not breathed before that. The bailout bottles must cover the whole exit, so expect much more gas than in open water. **Exit time ×** multiplies the time of each step of the exit, from 0.5 to 2.0. Use 1.5 when a scooter fails and you swim out, or 0.8 for a faster exit. The switch and the factor are saved with the plan.

## Why your plan may differ from MultiDeco or your Shearwater

Two planners can both be right and still print different stops for the same dive, because each makes its own choices. Compare total run times, not single stops, and check these first:

- **Segment time is time at depth.** The descent comes on top of it. In MultiDeco the first segment's time includes the descent, so enter a few minutes less there to match.
- **The first stop follows the ceiling on the way up.** The app keeps calculating while you ascend, then rounds the first stop up to the next 3 m. A planner that fixes the first stop when you leave the bottom starts deeper.
- **Stops are whole minutes.** Your computer clears a stop as soon as the ceiling allows, so on the dive itself stops can be shorter.
- **The swim between stops is its own row.** Its time counts in the run time (**RT**), not in the stop.
- **Gradient factors:** GF low applies at the first stop and rises to GF high at the surface, as on a Shearwater.
- **Last stop:** the plan holds at your last stop (6 m by default) until you can surface from there. On a Shearwater this setting only changes the time-to-surface prediction.
- **Gas switches:** every switch adds a 1-minute hold. On OC, deco gases switch at fixed depths: EAN50 at 21 m and oxygen at 6 m; a mix outside the app's table switches where its PPO₂ reaches 1.6 (1.4 with helium), rounded to a 3 m stop. A switch never goes deeper than the deepest 3 m stop where the gas is within **Max ppO₂ for deco gas** (Settings, Planning): at 1.4 bar EAN50 switches at 18 m and oxygen at 3 m, and TX 35/25 keeps its standard 36 m at the default 1.6 (1.61 bar, which tables round to 1.6; anything more than 0.01 bar over the limit is moved up a stop). A gas below 0.16 bar is not switched to while another gas is breathable there. When the gas you are on would drop below 0.16 bar between your last stop and the surface, the plan switches to a richer gas on the way up, at the last whole metre where it is still breathable. On CC the deco stays on the loop with the last level's diluent. To change diluent on the ascent, add a 0-minute segment at the switch depth after the last level; the plan switches there with a 1-minute hold.
- **Water:** 1 bar per 10 m. The **PPO2** column and the PPO₂ limits use 1 bar at the surface plus 1 bar per 10 m, so oxygen at 6 m reads 1.60.
- **Defaults:** GF 30/85, last stop 6 m, descent 18 m/min, ascent 18 m/min to the first stop and 9 m/min between stops. A Shearwater in Tec mode may be set to 30/70 or 50/70.
- **VPM-B is not available yet.** When you choose it, the app plans with ZHL-16C and GF.

If two plans still differ by more than a few minutes, dive the longer one and find the reason afterwards.

## Good to know

- Nothing is computed until the plan has a gas and a segment.
