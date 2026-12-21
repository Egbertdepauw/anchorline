# Dive details

Where: **Dives**, tap a dive, **Details** tab.

![Dive detail with the profile, PPO2 and setpoint traces and the maximum depth, runtime and average depth row](images/dive-details-1.png)
![The same tab scrolled, with the GF99 and Ceiling traces and the readout tiles](images/dive-details-2.png)

## What it's for

The post-dive view of one dive: the profile and the numbers behind it. Swipe or use the arrows beside the title to move between dives; the tab row switches between Details, Information, Media and Equipment.

## On this screen

- **Possible duplicate**: at the top, a notice reading **This dive may be the same as N other dives in your log.** It appears when an import found other dives that look like this one, and lists each with its date and time. Tap one to open it. Deleted dives are not listed.
- **Header**: site, date, buddies, your star rating and the mode badge with the computer model. **MAX DEPTH**, **RUNTIME** and **AVG DEPTH** are below.
- **Profile**: depth against time. The crosshair, when you touch the chart, reads out the values at that moment. The expand button opens the chart full screen.
- **Algorithm**: switches the displayed deco calculation between ZHL-16C and VPM-B. The app's VPM-B is an approximation built on the ZHL-16C tissues: its ceiling is where the most loaded tissue would use up a fixed share of its M-value gradient, 75% at the default conservatism (100% at level 0, down to 50% at level 4), so it clears once SurfGF drops below that share. GF99 and SurfGF stay the plain Bühlmann values under both algorithms, as a Shearwater shows them in VPM-B mode too.
- **Trace buttons**: **PPO2**, **Setpoint**, **Cells**, **Deco**, **Tanks**, **Gas**, **Density**, **END**, **GF99**, **Ceiling** and **Temp** show or hide each overlay. Samples come from the computer; GF99, ceiling, density and END are calculated by the app.
- **GF99**: the gradient factor at the current depth, as a Shearwater shows it: how close the most loaded tissue is to its M-value at that moment, 100% being the M-value. The line and the crosshair value are red while that tissue is taking up gas, shown as **ON** (where a Shearwater shows "On"), and green while it gives gas off, shown as **OFF**. Below the faint 0% line the tissue is under the surrounding pressure: always while it takes up gas, and late in a long oxygen stop, where the crosshair reads for example OFF -20%. It rises above 0% on the ascent. The crosshair shows it next to **SurfGF**, the gradient factor you would have if you surfaced at that moment; SurfGF is far above 100% at the bottom of any deco dive, and that is expected.
- **Readout tiles**: **PPO2**, **CNS**, **OTU**, **Temp**, **V-speed**, **Gas**, **Tanks**, **Stack**, **Density**, **END**, **SurfGF**, **GF**, **Deco** and **TTS**. **GF** is the highest GF99 of the dive and **SurfGF** the value when you surfaced. Tiles turn green, orange or red for density, END and the GF values; a GF tile turns orange above the dive's GF high (or the planner's GF high when the computer didn't record one) and red above 100%.
- **Stops**: the yellow block is the stop your computer showed, as it logged it. Where the app's own ceiling already allowed a 3 m stop while the computer still showed 6 m or deeper, the block keeps its colour down to 3 m and turns lighter below that. A Shearwater with its last stop set to 6 m keeps you at 6 m until the deco a 3 m stop would have taken is done too.
- **Below the tiles**: **Cell data**, **Tissue saturation**, then the editable **Divemaster**, **Buddies**, **Tags** and **Notes**.
- **Bailout**: at the bottom of a CCR dive, the bailout ascent from your deepest level and whether the gas you carried covers it. With buddies on the dive it has **Solo** and **Team** tabs. **Team** suggests a carry for each diver. Everyone carries a full bottom stage, sized from that diver's own ascent on the gases they carry, because each diver must be able to leave the bottom alone. Deco gas is shared, as teammates hand gas over on the way up: each gas is sized for the diver who needs the most of it, and the divers who carry it take an equal part. A diver without oxygen stays on EAN50 longer, so EAN50 is sized for that diver. If a diver's own gases cannot clear the deco, or breathe a gas outside its ppO₂ limits, the tab says so for that diver. The **Overhead: exit the way you came in** switch is for a cave, a mine or a wreck, where you cannot go straight up. With it on, the bailout starts at the turn of the dive, the farthest point, which the app finds from the profile, and follows the route you dived back out, at the same depths and in the same time. The section shows where the turn is and marks it on the profile. Deco that the route forces is taken in the overhead, and a stretch on the surface (a dry room) is breathed on air. A bailout gas is picked up where you dropped it: the section lists each stage with its depth and how far into the exit you reach it, and the plan does not use a gas before that. Save the dive to keep the switch. A dive with no switch set takes the value of your most recent earlier dive at the same site name, so you set it once per cave. In a passage that stays at one depth the profile does not show where you turned. The app then says so and starts the exit halfway through the dive. If you turned later than that, you need more gas than it shows. A dive under 6 minutes gets the open-water check instead.

## Good to know

- **Open-circuit dives**: there is no loop to bail out from, so an open-circuit dive shows no **Bailout** section.
- Tiles that do not apply, such as PPO2 or Deco on an open-circuit dive, are hidden or shown as a dash.
- The **Save** button in the top bar saves your edits; the app asks before you leave with unsaved changes.
