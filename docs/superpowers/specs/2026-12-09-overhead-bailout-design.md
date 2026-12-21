# Overhead bailout: exit the way you came in

**Date:** 2026-12-09
**Status:** Approved by the maintainer, 2026-12-09 (in chat, after the per-site
default replaced the tag default)
**Issue:** #417. The maintainer, who dives CCR in caves, asked for it and made the
choices marked *(maintainer)* below.

## 1. What exists today

- **The bailout check assumes open water.** On Dive Detail
  (`lib/ui/screens/dive_detail_screen.dart`, `_buildBailoutSection`) the
  bailout point is `bailoutTriggerIndex()` (`lib/analysis/bailout/bailout_inputs.dart`):
  the latest sample within 5 m of the maximum depth. The tissue state at that
  sample comes from the deco replay. `planBailout()`
  (`lib/analysis/bailout/bailout_planner.dart:71`) then plans a straight
  open-circuit ascent from the trigger depth to the surface, with stops on the
  3 m grid, and sizes the gas from it.
- **The planner** builds a plan from `DivePlanSegment`s (depth, minutes, gas;
  `lib/data/models/dive_plan.dart:51`) and runs the same `planBailout()` from
  the end of the bottom segments (`lib/analysis/planner/plan_runner.dart:259`).
  Plan settings live in `DivePlanSettings` (`dive_plan.dart:127`), stored as
  JSON on the plan row.
- **Merged dives.** A cave with a dry room (an air bell or "dry sump") logs as
  two or more dives, because the computer surfaces. The diver merges them
  (principle 5). The merged profile has surface gaps between the segments,
  replayed on air since #399.
- **Sites.** A dive's site is free text in `dive_annotations.site_name`.
  Tags are free text too, so nothing tells a diver to type "cave": a tag
  can't drive the switch.

## 2. Decisions

### 2.1 What an overhead bailout is

In a cave, mine or wreck penetration the diver can't go up. A bailout has to
follow the route already dived back out, at the depths of that route. The exit
is the profile from the start of the dive to the farthest point (the turn),
mirrored. The bailout point is that turn, the counterpart of the deepest point
in open water *(maintainer)*.

### 2.2 The switch

- **One switch per dive**, "Overhead: exit the way you came in". It is not a
  global setting, because not all dives are overhead and not all are open water
  *(maintainer)*. It sits in the dive's Bailout section, with a short line on
  where the turn was found.
- **Stored in `dive_annotations.overhead`** (integer, nullable; 1 = on,
  0 = off, NULL = never set). It is user data on the dive (principle 1),
  written against `annotationsDiveId` (principle 5) and synced (principle 7).
- **The switch is the only way to mark a dive overhead.** No tag, no
  guess from the profile: an out-and-back shore dive along a reef has the same
  mirrored shape as a cave dive *(maintainer)*.
- **Default when never set: remembered per site** *(maintainer)*. Take the
  most recent earlier dive whose site name is the same (trimmed, ignoring
  case) and whose switch was set. That dive's value is the default. With no
  such dive, or no site name, the switch is off. The diver can switch it
  either way, and that choice is stored on this dive. Divers return to the
  same caves, so the switch is set once per cave.
- **Only on CCR dives**, as the whole bailout section is (`isCcrDiveMode`).
- **In the planner** it is a plan setting, `DivePlanSettings.overhead`
  (default false), with `exitTimeFactor` next to it (2.5).

### 2.3 Finding the turn (logged dives)

The turn is found automatically *(maintainer)*. Depth and time are all there
is: a computer logs no distance. A diver who goes back out the same way passes
the same depths in reverse order. The turn is therefore the moment where the
profile after it best matches the profile before it, reversed.

- Resample the dive to a 30 s grid. On a merged dive, use the merged timeline,
  with surface gaps at 0 m.
- For every candidate moment T (excluding the first and last 2 minutes), compare
  the reversed profile up to T with the profile from T to the end, using
  dynamic time warping on depth. DTW lets the exit run faster or slower than
  the way in: deco, training, a diver who can't equalise. Take the T with the
  lowest mean depth difference.
- **When the turn falls in a surface gap, or a gap starts within 3 minutes
  after it** (the diver turned in the dry room), use the last underwater
  moment before that gap. That is where a bailout on the way out would start.
  DTW can land a little before the end of the segment, so the 3 minutes
  matter.
- Cost: O(n³) over n grid points. A 170-minute dive is 340 points, about
  7 million steps. That runs once per dive, in an isolate if it needs one.

Checked against the maintainer's five cave dives from October 2026, with the
turn times he gave. The prototype is in Python; the Dart build must reproduce
these numbers in its tests:

| Dive | Real turn | Found | Deepest point |
|---|---|---|---|
| Ressel, 18/10 | 37:20 | 37:00 | 37:00 |
| Landenouse | 60:00 | 60:00 | 78:00 |
| Ressel, 20/10 (to 52 m) | 54:00 | 52:30 | 54:00 |
| Cabouy (3 segments, dry sump) | 76:00 | 76:00 | 153:30 |
| Fontaine Saint Georges (2 segments, dry room) | 35:40 (in the dry room) | 32:30 → end of segment 1 at 33:30, after the gap rule | 5:30 |

The deepest point is the wrong answer on three of the five, so the open-water
trigger can't be reused.

The tissue state at the turn comes from the existing deco replay, the same way
as `triggerSampleIdx` today.

### 2.4 The exit route

- **The route** is the logged profile from the start of the dive to the turn,
  reversed. Each step takes as long as it did on the way in *(maintainer:
  "same time as the way in")*. Surface gaps (dry rooms) stay in the route and
  are breathed on air at the surface, so no cylinder gas is used there, as in
  #399.
- **Ascent rate.** A reversed step that rises faster than the bailout ascent
  rate (the existing fast and slow settings, by depth as today) is slowed to
  that rate.
- **Deco inside the overhead.** Before each step to a shallower depth, the
  ceiling (GF from the dive, as today) must allow that depth. If it doesn't,
  the diver holds at the current depth until it does. This is deco in the
  cave before a shallow section or a sump. Holds sit at route depths, not on
  the 3 m grid.
- **The final ascent.** The last part of the reversed route that only rises
  (the original descent from the surface) is planned as today's open-water
  ascent from its deepest point: stops on the 3 m grid, the last-stop setting,
  and the same gas-switch rules. It takes at least as long as the way in did
  over the same depths, plus the stops: a passage that only slopes down on
  the way in is part of it, however long it is. (Corrected 2026-12-21, #426:
  the build gave that part the ascent rate, so a 30 minute passage at 20.0 to
  20.3 m became a 2 minute ascent.)
- **Gas use** is SAC × time × ambient pressure, per step. The bottom SAC is
  used up to the first deco gas or the first stop of the final ascent,
  whichever comes first; the deco SAC after it. That is the open-water
  bailout's rule (deco SAC from the first stop), so the final ascent matches
  it. Holds inside the overhead on the bottom gas stay on the bottom SAC.
  (Corrected after the build: the first version said "up to the first deco
  gas, as today", which isn't what today's bailout does.)

### 2.5 Gases on the way out *(maintainer)*

- The diver breathes the bottom bailout gas until the stage drop point of a
  deco gas.
- A deco gas with MOD M (from the deco ppO₂ limit: 21 m for EAN50 at 1.6) is
  dropped on the way in where the route first went deeper than M. On the way
  out it is picked up there, and from that point it is breathed whenever the
  depth allows, by the usual switch rules.
- A deco gas whose MOD the route never exceeded is carried the whole way. It
  is available from the bailout point, wherever the depth allows.
- No deco gas is used before its pickup point, even where the depth would
  allow it. The diver doesn't have it.
- Stages are picked up on the exit route, so that route is the only place the
  pickup matters. The final open-water ascent breathes whatever has been
  picked up by then.

### 2.6 The planner

- **The route in** is the plan's segments up to the end of the last bottom
  segment, with the plan's descent rate and the stops held between levels.
  The turn is the end of that segment.
  Nothing has to be detected.
- **The exit** is that route reversed, with each step's time multiplied by
  **`exitTimeFactor`** (default 1.0, range 0.5–2.0, in steps of 0.1). Use 1.5
  when a scooter fails and the diver swims out, 0.8 for a faster exit
  *(maintainer)*. Then the same rules as 2.4 and 2.5 apply.
- The switch and the factor sit in the planner's settings panel, next to the
  bailout settings, and are saved with the plan.

### 2.7 What the diver sees

- **Bailout section, switch on:**
  - A line "Overhead exit from the turn at 54 min, 52 m · route 54 min".
  - A line per stage pickup: "EAN50 picked up at 21 m, 18 min into the exit".
  - The same verdict, per-gas litres and tank picks as today.
  - The stops list shows in-cave holds, marked "in the overhead".
- **Profile chart:** a small marker at the turn, only when the switch is on.
- **Team tab:** each diver's own ascent (#298) follows the same route.
- **When the profile doesn't show the turn**, the exit starts from an estimate,
  and the section says so *(maintainer, 2026-12-21, #426 and #433)*:
  - When moments over more than 15 % of the time in and out mirror the dive
    equally well (within 0.1 m), as in a flat passage, the estimate is the
    middle of that stretch. Deco doesn't count towards the 15 %. On the five
    dives in 2.3 those moments span 5 to 9 %.
  - When no moment mirrors the dive within 3 m on average, it is the halfway
    point of the dive.
  - A turn that is found is never put before the middle of those moments
    either: the first of them would leave out part of a flat passage.
- **A dive under 6 minutes** falls back to the open-water check, with a note.

## 3. Tests

- **Turn detection.** Depth-only fixtures of the five dives in 2.3:
  - the depth arrays and the sample interval only, with no site, date or
    serial;
  - each must find the turn within 3 minutes of the real one, and Fontaine
    Saint Georges must snap to the end of its first segment.
  - Plus synthetic cases: a symmetric out-and-back, an exit with a long deco
    hold, and a dry room in the middle.
- **Exit route:**
  - Reversed steps keep their time.
  - A fast reversed rise is slowed to the ascent rate.
  - A sump shallower than the ceiling makes a hold before it.
  - The final rising part uses 3 m stops.
  - Gas and tissue loading in that part count at the depths of the route
    itself, not at the average depth of a leg between stops (#433).
- **Gases:**
  - EAN50 is not breathed before its pickup point, even shallower than 21 m.
  - It is breathed after the pickup.
  - A gas whose MOD the route never exceeded is available from the start of
    the exit.
- **Planner:** `exitTimeFactor` 1.5 makes every route step 1.5 times longer,
  and the gas needed goes up.
- **Storage:**
  - The switch round-trips through the DAO.
  - On a merged dive it is written against `annotationsDiveId`.
  - The site default applies only while the switch is NULL. It takes the
    most recent earlier dive at the same site with a set switch. It ignores
    later dives, other sites, and dives whose switch is NULL.
- **Switch off:** every existing bailout test stays unchanged.

## 4. Manual

- `docs/user/dive-details.md`: the Bailout bullet gains the overhead switch,
  the turn and the stage pickups.
- The planner settings page: the switch and the exit-time factor.
- Screenshots of the Bailout section with the switch on.

## 5. Build, one PR per step

1. **Migration 0030 and storage.** Add `dive_annotations.overhead`, with an
   explicit grant (principle 7). Add it to the PowerSync schema and the
   Drift mirror if there is one. Update the DAO and the annotations notifier.
   Add the planner settings fields. The maintainer deploys 0030 before the
   build that reads it ships. Older builds ignore the column.
2. **Turn detection**, pure Dart in `lib/analysis/bailout/overhead_turn.dart`,
   with the fixtures.
3. **The route planner:** the exit route, holds, stage pickups and the final
   ascent, in `lib/analysis/bailout/overhead_exit.dart`. `planBailout()` takes
   an optional route and keeps its open-water path unchanged without one.
4. **Dive Detail:** the switch, the lines in 2.7, the turn marker and the
   team tab.
5. **Planner:** the switch and the factor in the settings panel.
6. **Manual.**

## 6. Out of scope

- **A per-dive correction of the turn** (dragging it on the profile).
  Detection is within 3 minutes on all five checked dives, and the
  maintainer doesn't need a correction *(maintainer)*.
- **Different exit routes** (a traverse, or a cave with two entrances). The
  exit is always the way in.
- **Gas left at stage drops by other team members,** and planned gas sharing
  in the overhead beyond #298's split.
- **Line distance, navigation and survey data.**
- **Thirds and other overhead gas-management rules** for the diluent and
  oxygen on the rebreather itself. The reserve setting from #298 covers the
  bailout cylinders.
