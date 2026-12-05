# Equipment service: due dates for rebreathers and cylinders

Date: 2026-11-29. Status: draft, for Egbert's approval. Issue: #317.
It builds on the rebreather entity in
`docs/superpowers/specs/2026-11-29-rebreathers-design.md` (#315) and
ships in the same release (9.3). Codex reviewed it on 2026-11-29, and its
findings are folded in.

## 1. The problem

A CCR diver keeps track of several service dates, mostly on paper or in a
shop's system.

**Rebreather:**

- the manufacturer's yearly service;
- a larger service every few years, for example every 3 years.

**Cylinders:**

- **Periodic requalification.** This is the pressure test, with an
  internal and external inspection. The Netherlands requires it every 5
  years for the cylinders the maintainer fills. Other countries, and some
  cylinder alloys, have other intervals, and some add a visual inspection
  in between.
- **Oxygen service.** Shops ask for it yearly on cylinders that hold pure
  O₂ or are filled by partial-pressure blending: the O₂ cylinder, and often
  the diluent and deco cylinders.

Anchorline knows each cylinder and, after #315, each unit. It knows none
of these dates. A missed date means a fill refused at the shop, or oxygen
going into a cylinder that is no longer O₂-clean.

## 2. Goals, non-goals, anti-goals

Goals:

- Each rebreather and cylinder carries service items. Each item has an
  interval and a history of when it was done.
- The app shows when each item is next due, which are overdue, and which
  have no date yet.
- Defaults are starting points. The app claims no country's law, and every
  interval can be edited. The real expiry date from a stamp or certificate
  can be entered directly.
- History syncs (principle 7). Two devices logging a service offline never
  lose one.

Non-goals:

- No push notifications in this step (open question 1). Due items show
  inside the app.
- No certificate photos on a record yet (open question 4).
- No legal advice. The manual tells the user to check their own country's
  rules and the manufacturer's.

Anti-goals:

- A service logged on one device disappears after a sync.
- The app shows **OK** for an item nobody has entered a date for.
- A cylinder shows as O₂-clean after a test or opening that may have
  undone it (5.2). When in doubt, the app says **Needs verification**,
  never **OK**.
- Two devices show different statuses for the same history.

## 3. Service items and records

There are two new synced tables. An item says what must be done and how
often. A record says when it was done. The due date is derived, never
stored.

### 3.1 `service_items`

| column | type | meaning |
|---|---|---|
| `id` | text | deterministic for built-in kinds (3.4), random for custom ones |
| `owner_id` | uuid | `references auth.users(id) on delete cascade` |
| `target_type` | text, not null | `'rebreather'` or `'cylinder'` |
| `target_id` | text, not null | soft reference to the unit or the cylinder |
| `kind` | text, not null | see 3.2 |
| `name` | text | custom items only; built-in kinds take their name from the app |
| `interval_months` | integer, not null | 1 to 240 |
| `notes` | text | |
| sync columns | | `created_at`, `updated_at`, `deleted_at`, `version`, `sync_status` |

Primary key `(owner_id, id)`.

### 3.2 Kinds

| kind | target | default interval | opens the cylinder (5.2) | created |
|---|---|---|---|---|
| `unit_annual` | rebreather | 12 months | | with the unit |
| `unit_major` | rebreather | 36 months | | with the unit; the name follows the interval ("3-yearly service") |
| `cylinder_requalification` | cylinder | 60 months | yes | with the cylinder |
| `cylinder_visual` | cylinder | 30 months | yes | by hand on the cylinder |
| `cylinder_oxygen` | cylinder | 12 months | | when the cylinder needs oxygen service (5.1) |
| `custom` | either | user's | user's choice | by hand: valve service, solenoid, counterlung, … |

An unknown kind from a newer build shows under its `name`, or as
"Service". It is kept as it is and treated as not opening the cylinder.

### 3.3 `service_records`

| column | type | meaning |
|---|---|---|
| `id` | text | random |
| `owner_id` | uuid | as above |
| `service_item_id` | text, not null | soft reference |
| `done_on` | text, not null | civil date: `'2026-03-14'` or `'2026-03'` (stamp, month only) |
| `valid_until` | text | civil date or month from the stamp or certificate; overrides the computed due date |
| `opened` | integer, not null default 0 | 1 = the cylinder or valve was opened (5.2) |
| `group_id` | text | shared by the records written by one form submission (4, 5.2) |
| `done_by` | text | shop, technician or "self" |
| `notes` | text | |
| sync columns | | |

Primary key `(owner_id, id)`.

**Civil dates, not instants.** `done_on` is text, so a service done on 1
March in Amsterdam is still 1 March on a device in another time zone. A
bigint instant would move it to the previous day, or even the previous
month.

**Records are only added or soft-deleted.** Only their notes are edited in
place. Two devices adding records offline give two rows, and both
survive. A single "last date" column on the item would lose one of them.

**Linked records.** One form submission can write several records, for
example a major service that also counts as the yearly one. Those records
share a `group_id`. Deleting one offers to delete the group.

Each row uploads on its own. If only part of a group has arrived, the
status errs safe (5.2).

### 3.4 Built-in items: ids and seeding

A built-in item gets the id `svc_<target id>_<kind>`.

**Seeding** creates missing built-in items. It runs whenever the
cylinder or unit list changes, including after a sync download. It does
not run once at first start: equipment can arrive later from sync, or be
added on an older build.

It only runs after the first full download of the session, PowerSync's
`hasSynced`, so it doesn't create rows the server already has.

**Insert if absent.** Seeding writes a PUT. For `service_items` the
connector uploads that PUT as an insert that ignores an existing
`(owner_id, id)` (`on conflict do nothing`), not as an upsert.

A stale seed from a second device then can't overwrite an edited
interval, and can't clear `deleted_at` on a removed item. Edits to an
item go up as PATCH, as today.

**Deleted stays deleted.** A soft-deleted built-in item was removed on
purpose, so seeding leaves it. **Add again** on the target's screen
undeletes that same row, and its records come back with it.

**Orphans are hidden.** An item or record whose target, or whose item,
is missing or soft-deleted is not shown. It doesn't count towards any
status.

### 3.5 Due date and status

These are computed in a pure-Dart function,
`lib/analysis/service_due.dart`. "Today" is passed in as a civil date in
the device's local time zone. The calendar arithmetic:

- **Month record:** add `interval_months` to its year and month. The item
  is due on the **last day** of the resulting month. A stamp of `2021-05`
  with 60 months is due on 31 May 2026.
- **Day record:** add the months, then clamp the day to the length of the
  month. 31 Jan + 1 month gives 28 or 29 Feb, and 29 Feb + 12 months gives
  28 Feb.
- **`valid_until`, when set,** is the due date. A month value means the
  last day of that month.
- **The due day itself is inclusive.** The item becomes Overdue on the
  day after.

**Which record counts.** The latest record by `done_on` counts, ignoring
records dated after today. The form refuses a future date. A future date
that arrives by sync, from a clock error or an older build, is shown with
"date in the future" and skipped.

If a month record and a day record fall in the same month, the day record
counts as the later one.

Status per item:

| status | when |
|---|---|
| **Overdue** | today is after the due date |
| **Needs verification** | oxygen items only (5.2) |
| **Unknown** | no record yet; the screen asks "When was this last done?" |
| **Due soon** | due within 60 calendar days |
| **OK** | otherwise |

The 60-day window is fixed in this step, so every device shows the same
status (see 6).

A unit or cylinder takes the status of its worst item, in this order:
Overdue, Needs verification, Unknown, Due soon, OK. A target with no
items shows no service chip.

## 4. Rebreathers

- A new unit gets `unit_annual` and `unit_major`, seeded as in 3.4.
- **Major service:** the form for it ticks "Also counts as the yearly
  service" by default. That writes two records with one `group_id`. The
  user can untick it.
- **Custom items** cover parts with their own life: solenoid, counterlung,
  hoses, HUD battery.
- **Cells and scrubber packs** keep their own screens. Their life is in
  dives and minutes, not months.

## 5. Cylinders

### 5.1 "Needs oxygen service"

New column: `cylinders.needs_o2_service integer` (nullable).

- **1:** the cylinder gets a `cylinder_oxygen` item.
- **0:** explicitly off.
- **null:** never set, on rows from older builds. It reads as on for the
  **Oxygen** role and off for the others.

The switch on the cylinder screen reads "Needs oxygen service". Its help
line says: "On for oxygen cylinders, and for any cylinder filled by
partial-pressure blending or with mixes high in oxygen."

The fill method is not the question. A pure O₂ cylinder needs oxygen
service even if it is never blended, and partial-pressure blending puts
pure O₂ through the valve of a cylinder whatever the final mix.

Turning the switch off soft-deletes the oxygen item. Its records stay, so
turning it on again restores the history.

### 5.2 Opening the cylinder ends O₂-clean

Several things can undo O₂-clean:

- the requalification and the visual inspection, which open the cylinder;
- valve service;
- anything the user marks "cylinder or valve opened".

All of these set `opened = 1` on their record. The kind table in 3.2
gives the default, and the form shows it as a tick.

When an `opened` record is logged on a cylinder that needs oxygen
service, the form asks: "O₂-cleaned again afterwards?"

- **Yes:** an oxygen record is written with the same `group_id` and date.
- **No:** only the opening is recorded.

The oxygen item is **Needs verification** when the latest `opened`
record:

- is later than the latest oxygen record; or
- falls on the same date or in the same month as it, and the two don't
  share a `group_id`, so the order of the two events is unknown.

A shop that keeps a cylinder O₂-clean through a test is logged with
**Yes**, and the item stays verified.

If the opening's group partner hasn't synced yet, the item shows Needs
verification until it arrives. That is the safe direction.

An `opened` record counts even when its own item has been deleted. The
cylinder was opened all the same.

The app reminds; it does not certify. A cylinder's fitness for oxygen
also depends on the valve and on what has gone through it since its
service. The manual says so.

### 5.3 Where it shows

- **Cylinder list:** a chip per cylinder for Overdue, Needs verification
  and Due soon.
- **Cylinder detail:** a **Service** section with each item, its due date
  and history, and **Log service**.
- **Gas analysis** (Blend tab):
  - The cylinder picker today returns id, label and role
    (`gas_analyses_dao.dart`). It gets a live lookup of the picked
    cylinder's oxygen status.
  - When the cylinder needs oxygen service and the item is Overdue, Needs
    verification or Unknown, a warning shows. For example: "This cylinder's
    oxygen service is overdue (due 1 Mar)", or "… has no oxygen service
    date".
  - If the switch is on but the item is missing or deleted, the warning
    reads as Unknown.
  - It warns and never blocks.
- **Open blends** have no cylinder (`0025`), so they get no warning in
  this step (open question 2).
- **The cylinder label** can carry "Next test 05/2026 (reminder)". It is
  off by default (open question 3).

### 5.4 The cylinder model

Cylinders live in PowerSync. The DAO maps them onto the Drift-generated
`Cylinder` class (`equipment_dao.dart`), so a PowerSync column alone isn't
enough. The change also needs:

- `needsO2Service` on the Drift `Cylinders` table, so the class carries
  it. That is a Drift schema bump to 24, an `addColumn` on a table that
  holds no live rows;
- the mapper;
- the parameter on `addCylinder` and `updateCylinder`, each writing only
  when it is given, so that an edit doesn't reset the flag.

## 6. Settings

There are no new settings in this step. Defaults are fixed in the app,
and each item's interval can be edited on its item screen. That interval
syncs.

App settings are device-local today (`settings_notifier.dart`,
SharedPreferences). Account-wide defaults, or a configurable warning
window, would need synced settings, which the app doesn't have. That is
open question 5.

The manual gives the defaults as starting points. The 5 years matches the
Dutch requirement the maintainer works with. The user checks their own
country, their cylinder's markings and their manufacturer.

## 7. Existing equipment

Seeding (3.4) gives existing cylinders a requalification item. Cylinders
that need oxygen service also get an oxygen item: those with the Oxygen
role when the flag is null, or with the flag set to 1. Existing units get
their two unit items.

No records are created, so every item starts as **Unknown**. The
Equipment tab shows "Enter your last service dates" until they are
entered or the notice is dismissed.

## 8. UI summary

- **Equipment landing:** a line on the Rebreathers and Cylinders cards,
  for example "1 overdue · 2 due soon". It is left out when everything is
  OK.
- **Unit and cylinder detail:** the **Service** section.
- **Log service:**
  - the date: a day, or a month and year for a stamp;
  - optional "valid until" from the stamp or certificate;
  - "cylinder or valve opened";
  - done by, and notes;
  - the companion ticks from 4 and 5.2.
- **Item detail:** the interval, the history and delete. **Add again**
  restores a deleted built-in item.

## 9. Sync and the migration

### 9.1 `supabase/migrations/0030_equipment_service.sql`

It comes after `0029` from the rebreather spec and must pass
`lint_migrations.sh`.

- **Tables:** `service_items` and `service_records`. Each has:
  - `owner_id … references auth.users(id) on delete cascade`;
  - `primary key (owner_id, id)`;
  - RLS;
  - `revoke all`, then the `grant` to `authenticated, service_role`;
  - the guarded publication line.
- **Index:** on `service_items (owner_id, target_type, target_id)`.
- **Column:** `cylinders.needs_o2_service integer` (nullable, no default:
  null is meaningful, 5.1).
- `notify pgrst, 'reload schema'`.

### 9.2 In the app

- **Schema:** `powersync_schema.dart` gets the two tables and the column.
- **Sync streams:** `infra/powersync-sync-streams.yaml` gets a `user_data`
  line per table.
- **Reset and backfill:** `cloud_data_wiper.dart` and
  `owner_id_backfiller.dart` list both tables.
- **Connector:** the insert-if-absent upload for `service_items` PUTs
  (3.4).
- **Soft delete only,** as in the rebreather spec. Queued `DELETE` ops
  stay off the deterministic ids.

### 9.3 Release order, and older builds

1. Deploy `0029`, `0030` and the streams.
2. Check them live with the REST check in `ARCHITECTURE.md`.
3. Then ship one build with both #315 and #317.

Shipping both together means no build knows the rebreather tables but not
the service tables. Such a build's Reset Everything would leave service
rows behind, attached to a unit id that setup could later create again.

Older builds don't see the new tables. Editing a cylinder there sends a
PATCH without `needs_o2_service`, so the flag survives. Their Reset
Everything leaves service rows. Those rows hide as orphans, because
their targets are gone (3.4).

## 10. Testing

**`service_due` (pure):**

- month and day records;
- the clamp (31 Jan, 29 Feb);
- the inclusive due day;
- `valid_until`;
- a future record that is skipped;
- the same-month mixed precision case;
- the worst-item order, and a target with no items.

**O₂ rule:**

- an `opened` record after, on the same day as, or in the same month as
  the oxygen record, with and without a shared `group_id`;
- a partner record that hasn't arrived;
- an opening on a deleted item;
- a flag that is on with no item.

**DAO:**

- seeding is idempotent and runs after a sync download;
- a deleted item isn't revived, and **Add again** restores its history;
- records from two devices both stay;
- group writes;
- the switch off and on again;
- the null flag on an Oxygen cylinder.

**Connector:** a seeding PUT for an existing server row is ignored, and
doesn't clear `deleted_at` or change the interval.

**Sync:**

- the schema and stream tests;
- the wiper and backfiller lists;
- `lint_migrations.sh`;
- on a test account, two devices logging offline.

**Widgets:** the Service section, the Log service form with month-year
picker, the chips, and the gas-analysis warning.

**In the app:** log a requalification on the O₂ cylinder, answer No, and
check that the oxygen item shows Needs verification.

## 11. User manual

- **New page:** `docs/user/equipment-service.md`.
- **Changed pages:** `cylinders.md`, `rebreathers.md` (new with #315),
  `equipment.md` and the Blend page.

## 12. Open questions

1. **Reminders outside the app.** A local notification before the due
   date needs a notifications package, and the project keeps dependencies
   few. Proposed: in-app only for now.
2. **A cylinder on open blends.** Should **Blend** let you pick the
   cylinder, so the oxygen warning works there too? Proposed: yes, as a
   follow-up.
3. **The test date on the label.** Should the next requalification go on
   the cylinder label, marked as a reminder?
4. **Certificate photos.** Should a record carry the photo of its test
   certificate (R2 attachments)? This fits with the certificates log,
   #318.
5. **Synced settings.** Account-wide defaults and the warning window need
   synced user settings, which the app doesn't have yet. Worth adding?
6. **Service by hours.** Some manufacturers count hours or dives, not
   months. Proposed: months only for now.

## 13. Out of scope

- Service by dive hours or number of fills.
- Regulators, BCDs and drysuits as their own equipment. For now they can
  be custom items on a unit.
- Telling the user which country's rule applies.
