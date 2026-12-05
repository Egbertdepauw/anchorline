# Bailout carry from the gas mixes linked to bailout cylinders

**Date:** 2026-12-05
**Status:** Draft — awaiting maintainer approval
**Issue:** #404. The approach (rows come from linked mixes, the diver edits only
fill and order, **+ Add cylinder** stays, stored rows stay) is the maintainer's
choice in the issue. This spec settles the open design points.

## 1. What exists today

- **Gas-mix links.** `dive_cylinders`, one row per `(dive_id, gas_mix_index)`
  with a nullable `cylinder_id` (`lib/data/db/tables.dart:327`). The dropdown
  on Dive Detail → Equipment (`lib/ui/widgets/dive_cylinders_section.dart:85`)
  writes `DiveAnnotationsNotifier.cylinderByMix`
  (`lib/ui/notifiers/dive_annotations_notifier.dart:200`). The links are stored
  only when the annotations are saved (`:234`), against `annotationsDiveId`
  (`:75`). On a merged dive the indexes point into the merged gas list
  (`lib/analysis/merge/merged_sample_builder.dart:210`).
- **Cylinder role.** `cylinders.role` is free text. `CylinderRole.bailout` is
  `'bailout'` (`lib/data/models/equipment.dart:12`, roles from PR #281).
  `cylinders.bailout_order` holds the Bailout number.
- **Tank pressure.** `dives.tanks_json` holds one `DiveTank` per transmitter
  slot with `beginPressureBar` (`packages/subsurface_core/lib/data/models/dive.dart:140`).
  A slot reaches a cylinder only through `pressure_mappings`, per dive
  computer and not per dive (`lib/ui/notifiers/dive_detail_notifier.dart:75`,
  `lib/ui/util/tank_labels.dart:19`). A merged dive keeps the first member's
  `tanks_json` (`merged_sample_builder.dart:211`).
- **Carry rows.** `dive_bailout_carry` (`tables.dart:346`, migration `0011`,
  PK `(owner_id, id)` since `0027`), id `<diveId>:<cylinderId>`, so one row per
  cylinder per dive. `gas_mix` is `NOT NULL`, `fill_pressure_bar` is null for
  "working pressure", `bailout_order` is `NOT NULL`. DAO:
  `lib/data/db/equipment_dao.dart:1025-1159`. Written against
  `annotationsDiveId` (`lib/ui/screens/dive_detail_screen.dart:906`). Synced on
  both streams, gated on `dc_family` (`infra/powersync-sync-streams.yaml:37,53`).
- **Bailout check.** `_buildBailoutSection` reads the carry rows
  (`dive_detail_screen.dart:1136-1150`) and turns them into
  `userBailoutTanks` / `userTankVolumesL` (`:1244-1255`). `planBailout` sorts
  the gases for the ascent itself
  (`lib/analysis/bailout/bailout_planner.dart:108`), so the carry order is
  display only.

## 2. Decisions

**D1. Derive at read time; don't store derived rows.** A carry row for a
linked bailout cylinder is computed from `cylinderByMix`, the gas list, the
cylinder and the tank data each time it is shown. Storing it would make
`dive_bailout_carry` a second copy of the link and the role. Every link edit,
and every role change on Equipment → Cylinders (which touches every dive that
cylinder was ever linked on), would then need a matching carry write, and two
devices could disagree. Derived, unlinking a mix or changing a role removes the
row with no write at all. Principle 7 holds: everything derived from is already
synced.

**D2. One pure resolver, used by both tabs.** New
`lib/analysis/bailout/bailout_carry_resolver.dart` (no Flutter):
`resolveBailoutCarry(gasMixes, cylinderByMix, cylinders, storedRows, tanks,
mappedCylinders)` returns `ResolvedCarry` rows: cylinder, gas, fill, where the
fill comes from (`startPressure`, `workingPressure`, `edited`, `manual`),
order, kind (`linked` or `manual`), the stored row id if any, and a
`mixConflict` flag. The Equipment tab and the bailout check both call it with
`_annotationsNotifier.cylinderByMix`, so a dropdown change shows in both tabs
before Save, and the check always matches the list.

**D3. Derivation rules.**
- A mix index whose linked cylinder exists, isn't deleted and has role
  `bailout` gives a candidate. Other roles (Stage, Travel, Offboard) give none.
  The mix's `isDiluent` flag is ignored; the cylinder's role decides.
- **One row per cylinder.** Candidates are grouped by cylinder id. The same mix
  linked twice (duplicated computer gas slots) gives one row. If two linked
  mixes differ in O2 or He, the lowest mix index wins and the row sets
  `mixConflict`, which shows "Two different mixes are linked to this cylinder".
  Two bottles of the same mix with one programmed slot: the second goes in
  through **+ Add cylinder**.
- **Gas** is written as `O2` or `O2/He`, the format `parseCarryGasMix` reads
  (`lib/analysis/bailout/bailout_inputs.dart:34`).
- **Fill:** the `beginPressureBar` of the first `DiveTank` whose slot maps to
  this cylinder in `mappedCylinders`, rounded, when it is above 0. Otherwise
  the cylinder's `working_pressure_bar`.
- **Default order:** the cylinder's Bailout number (`cylinders.bailout_order`),
  then by label. Cylinders without a number go last.

**D4. An edited fill or order is an override row in `dive_bailout_carry`.**
Same id `<diveId>:<cylinderId>`, plus a new column `origin text`: `NULL` is a
manual row (every row stored today, and **+ Add cylinder**), `'mix'` is an
override of a linked row. On an override, `fill_pressure_bar` (null = use the
derived fill) and `bailout_order` replace the derived values. Its `gas_mix` is
never read by this build: the gas always comes from the linked mix. It is still
written with the current mix, so 1.2.x builds, which don't know `origin`, show
a sensible row. This reuses the table's sync, cascade delete
(`lib/data/db/dive_dao.dart:577`), orphan purge and `dc_family` gating, and
keeps `annotationsDiveId` (principle 5) because the section already passes it.
A separate override table would need all of that again.

New DAO method `upsertBailoutCarryOverride(diveId, cylinderId, gasMix,
{fillPressureBar, clearFill, bailoutOrder})`: SELECT-first like
`addBailoutCarry` (`equipment_dao.dart:1068`), sets `origin = 'mix'` and
`deleted_at = NULL`, bumps `version`. **Reset to derived** in the fill dialog
sets `fill_pressure_bar` to null; `updateBailoutCarry` can't do that today
because it skips null arguments (`:1121`).

**D5. Combining stored and linked rows for one cylinder.**
- A live manual row (`origin` null, `deleted_at` null) wins as it is: gas, fill
  and order from the row. Stored rows are never rewritten (issue). It keeps
  its gas edit and **Remove**; removing it uncovers the linked row.
- An override row applies only while the cylinder still derives. When the mix
  is unlinked or the role changes, the override is ignored but kept, so
  linking again brings the edit back. Nothing is deleted on unlink.
- A soft-deleted manual row is ignored, and the linked row shows.
- A manual row whose cylinder no longer derives shows as today.
- **+ Add cylinder** leaves out every cylinder already in the list, linked or
  manual. Today it can silently overwrite a row through the shared id.

**D6. The UI** (`lib/ui/widgets/dive_bailout_carry_section.dart`). Linked rows
show the gas without a tap target, no **Remove**, and a hint under the fill
("start pressure", "working pressure", "edited"). To remove one, unlink the mix
above. All rows reorder by drag (`ReorderableListView`, shrink-wrapped, with a
drag handle). A drop writes 1..n in one `writeTransaction`: an override upsert
for linked rows, `updateBailoutCarry` for manual rows, and only for rows whose
order changed. Section empty-state text: "No bailout cylinders. Link a gas mix
to a Bailout cylinder above, or add one."

**D7. Migration, sync streams, older builds.**
- Migration `0029_bailout_carry_origin.sql` (below). The streams are
  `SELECT *`, so `infra/powersync-sync-streams.yaml` needs no change and no
  redeploy. `lib/sync/cloud/powersync_schema.dart:82` gains
  `Column.text('origin')`.
- **0029 must be live before any build that writes `origin` ships.** An upload
  with an unknown column fails with `PGRST204`, which the connector retries
  forever (`lib/sync/cloud/ccrlogger_backend_connector.dart:597`), and the
  upload queue stalls. Check with the 42501/42703 REST probe from
  ARCHITECTURE.md.
- 1.2.x builds show no carry rows for dives with only linked rows (their check
  falls back to standard gases), and show override rows, dormant ones too, as
  manual rows. Acceptable for one release train; release notes get a line.

```sql
-- 0029: dive_bailout_carry.origin (#404). NULL = a row the diver added by hand
-- (every row before this migration). 'mix' = the diver's fill or order edit on
-- a row the app derives from a gas mix linked to a Bailout cylinder; its
-- gas_mix is only a copy for older builds.
ALTER TABLE public.dive_bailout_carry ADD COLUMN IF NOT EXISTS origin text;

-- Explicit Data API grant (issue #76), restated for the table this touches.
grant select, insert, update, delete on table public.dive_bailout_carry to authenticated, service_role;

NOTIFY pgrst, 'reload schema';
```

**Maintainer step:** paste this into the Supabase SQL editor before PR 2's
build goes out, and run the column probe. Agents don't deploy it.

## 3. Tests

- `test/analysis/bailout/bailout_carry_resolver_test.dart` (new): bailout-role
  link derives a row and other roles don't; a duplicated mix gives one row;
  differing mixes take the lowest index and set `mixConflict`; fill from a
  mapped tank's start pressure, from working pressure when there is no mapping
  or the begin pressure is 0; an override's fill and order apply with the gas
  from the mix; a dormant override is ignored; a manual row shadows the linked
  one; a soft-deleted manual row doesn't; default and mixed ordering.
- `test/data/db/equipment_dao_test.dart`: the override upsert inserts, revives
  a soft-deleted row and turns it into an override; Reset sets the fill to
  null; `origin` round-trips. `test/sync/cloud/powersync_schema_test.dart`
  covers the new column.
- `test/ui/widgets/dive_bailout_carry_section_test.dart`: linked rows have no
  Remove and no gas tap; a fill edit writes an override; a drag writes the
  order; **+ Add cylinder** leaves out cylinders already listed.
- Dive detail widget test: the bailout check uses linked rows, against
  `annotationsDiveId` on a merged dive.
- `supabase/lint_migrations.sh` passes on 0029.

## 4. Manual

`docs/user/dive-equipment.md`, the **Bailout carry** bullet: rows come from
gas mixes linked to Bailout cylinders, fill from the start pressure or the
working pressure, tap the fill to change it, drag to reorder, unlink to remove,
**Add cylinder** for a bottle the computer doesn't know. Retake
`docs/user/images/dive-equipment-1.png` on a dive with a linked EAN50 bailout.
`docs/user/cylinders.md` gets one line: a Bailout cylinder linked to a mix
shows up under Bailout carry.

## 5. Build, one PR per step

1. **Resolver** (D2, D3, D5 rules): the pure function and its tests. No UI, no
   schema.
2. **Schema and DAO** (D4, D7): migration 0029, `powersync_schema.dart`, the
   override upsert and Reset, DAO tests. Waits for 0029 to be live before its
   build ships.
3. **Equipment tab** (D6): the section uses the resolver, linked rows, fill
   edits, drag order, the Add picker filter, widget tests.
4. **Bailout check**: `_buildBailoutSection` builds its inputs from the
   resolver (`dive_detail_screen.dart:1136-1255`), plus the widget test.
5. **Manual** (section 4) and the release-notes line for 1.2.x builds.

## 6. Out of scope

- Turning existing manual rows into linked ones (the diver removes the manual
  row and the linked one appears).
- Per-dive transmitter mappings: `pressure_mappings` stays per computer.
- The planner's bailout bottles (`lib/analysis/planner/plan_runner.dart:245`).
