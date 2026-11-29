# Rebreathers: tie O₂ cells and scrubber packs to a unit

Date: 2026-11-29. Status: draft, for Egbert's approval. Issue: #315
(reported by Peter Maas). Follow-up that depends on it: #314. Reviewed by
Codex on 2026-11-29; its findings are folded in.

## 1. The problem

Anchorline tracks O₂ cells and scrubber packs, but neither knows which
rebreather it belongs to. Anyone who dives more than one unit gets one
mixed history per slot. The reporter dives an XCCR and an FX.

From the code (2026-11-29):

- `oxygen_cells` has `slot`, `label`, dates and notes only.
  `_assertSlotAvailableTx` (`lib/data/db/equipment_dao.dart`) allows one
  active cell per slot **in total**, so a second unit's cells can't be
  added at all (`SlotInUseException`).
- `_divesInWindow` returns every non-deleted dive in the cell's
  `[installed, retired)` window, from any computer. `mvSeriesForCell`,
  `evaluateHealthForCell` and `deleteCellIfUnused` all use it. "Cell 1" on
  the XCCR draws mV from the FX's dives, and its Healthy/Watch/Replace
  verdict can be wrong in either direction.
- `activeCellsAt` (the dive detail, for the cell labels on the profile)
  picks the most recently installed active cell per slot across all units.
- Scrubber packs (`scrubber_sessions`):
  - A pack sums the runtime of every dive from its start to the next pack's
    start, **of any unit** (`accumulatedMinutesForSession`). A new FX pack
    cuts the XCCR pack short.
  - `applyScrubberEvents` closes **every** open pack. It already carries an
    unused `dcSerial`, "reserved for multi-rig support".
  - A closed pack stores only `total_minutes`, not when it was closed.
- Cell history skips OC samples only through the 5 mV filter. The
  Shearwater parser zeroes mV on OC samples, but the Subsurface mapper
  rebuilds mV from sensor values without checking the dive mode.

The dive-to-computer link exists: every dive has `dc_vendor` and
`dc_serial`. Only the link from a cell or a pack to a unit is missing.

Longitudinal cell health is the feature the app exists for
(`ARCHITECTURE.md`, "Why this project exists"). It has to be right for a
diver with two units.

## 2. Goals, non-goals, anti-goals

Goals:

- A cell's history holds only the dives on the unit it was fitted to, in
  its window. Two units can each have an active slot 1, 2 and 3.
- A scrubber pack counts only its unit's dives, and a pack on one unit
  never ends a pack on another.
- A diver with one unit gets this from one confirmation. Nothing changes
  for anyone who doesn't take it.
- It syncs (principle 7) and survives a controller swap, a second computer
  on the same cells, and a unit that appears under two serials.

Non-goals:

- No change to the health rules in `cell_health.dart` (baseline, 85/70 %).
- No guessing the unit from the dive data alone (cell count, setpoints).
- No per-dive cell agreement score; that is #314, built on this.
- No change to imported dives (principle 1). Every new link lives on
  user-owned rows.

Anti-goals (a failure even if the feature works):

- An existing cell or pack loses history, or a closed pack's total
  changes, after the update without the user confirming it.
- Two devices that run the setup each create their own "XCCR", so the
  user gets duplicates.
- A dive is counted twice in a cell's history or a pack's minutes because
  two computers on one unit logged it. Equally, two different dives are
  merged into one.
- A dive silently falls out of a unit's history because a download
  rewrote its serial.

## 3. Why a rebreather entity, not a dive-computer link

The issue proposes a reference from the cell to a dive computer. That
breaks in four cases a CCR diver meets:

1. **Controllers move.** A Petrel is moved to the other unit, sent for
   repair, or a spare stands in. A cell tied to the computer would take
   the dives the computer logs on the other unit.
2. **Two computers read the same cells.** A Petrel plus a NERD 2, or a
   second Petrel on a splitter: the same three physical cells logged
   under two serials.
3. **One unit appears under two serials.** For non-Shearwater vendors, a
   Subsurface import stores the legacy hex reading of the serial, and a
   later download stores the decimal one (`subsurface_to_ccrlog_mapper.dart`).
   A download refresh can also rewrite `dc_serial` on a row that already
   exists (`dive_dao_refresh.dart`).

4. **One controller serves several units, dive by dive.** Units built
   around the same controller let a diver move one Petrel between two
   rebreathers from one day to the next. In the Halcyon Symbios system,
   one controller is meant to move between units. No date range
   describes "XCCR on Saturday, FX on Sunday, XCCR again on Monday"
   (5.3).

So the unit is its own small entity, and computers attach to it, each
with an optional date range. Cells and packs point at the unit.

The computer is identified by `(dc_vendor, dc_serial)`, not by
`dive_computers.id`: `0026` made `(owner_id, dc_vendor, serial)` the live
key, and the Drift `dive_computers` table is legacy (`tables.dart`). That
answers the issue's question 1.

## 4. Data model

### 4.1 `rebreathers` (new, synced)

| column | type | meaning |
|---|---|---|
| `id` | text | random, or deterministic from setup (7.1) |
| `owner_id` | uuid | `references auth.users(id) on delete cascade` |
| `name` | text, not null | the user's name: "XCCR", "FX" |
| `serial` | text | optional serial of the unit itself (head or electronics), not of a controller |
| `notes` | text | |
| `retired_date` | bigint | epoch ms; a sold or stored unit, hidden from pickers |
| sync columns | | `created_at`, `updated_at`, `deleted_at`, `version`, `sync_status` |

Primary key `(owner_id, id)`.

**Names are unique.** Two live units can't share a name, ignoring case
(checked in the DAO, like the link rules in 4.2). Pickers show names only,
so two "XCCR" rows can't be told apart. Two offline devices can still both
add the same name; 6.4 covers that.

### 4.2 `rebreather_controllers` (new, synced)

One row per computer fitted to a unit for a period.

| column | type | meaning |
|---|---|---|
| `id` | text | |
| `owner_id` | uuid | as above |
| `rebreather_id` | text, not null | soft reference to `rebreathers.id` |
| `dc_vendor` | text, not null | `'Shearwater'` for Shearwater, as `dive_computers` |
| `dc_serial` | bigint, not null | as stored on `dives.dc_serial` |
| `from_date` | bigint | epoch ms, inclusive; null = since always |
| `to_date` | bigint | epoch ms, exclusive; null = still fitted |
| `shared` | integer, not null default 0 | 1 = this computer moves between units; its dives are assigned per dive (5.3) |
| sync columns | | |

Primary key `(owner_id, id)`.

A separate table rather than a JSON column on `rebreathers`, so two
devices editing different links don't overwrite each other's row.

Rules, checked in the DAO when writing:

- One computer is on at most one unit at a time: two live links for the
  same `(dc_vendor, dc_serial)` may not overlap in time. The exception is
  a shared computer: its overlapping links must **all** have `shared = 1`
  (5.3).
- A unit may have several computers at the same time (cases 2 and 3).
- `dc_serial = 0` is refused. It is the synthesised serial of manual
  Subsurface dives, and the FIT fallback.

Two offline devices can still both pass these checks. Section 6.4 says
what happens then.

### 4.3 New columns

- `oxygen_cells.rebreather_id text`: soft reference. Null = no unit.
- `oxygen_cells.previous_cell_id text`: soft reference to the cell row
  this one continues after a move (6.3). Null for a new cell.
- `scrubber_sessions.rebreather_id text`: soft reference. Null = no unit.
- `scrubber_sessions.ended_date bigint`: epoch ms, written when a pack is
  closed. Null on packs closed by older builds.
- `dive_annotations.rebreather_id text`: soft reference. It is the unit
  the diver chose for this dive (5.3). Null means none was chosen and the
  links decide. It is user data on top of the imported dive (principle
  1), and it lives on the `annotationsDiveId` row, as every per-dive
  annotation does (principle 5).

There are no foreign keys between these tables, as with
`open_blends.closed_by_analysis_id`. Upload order then can't fail, and a
soft-deleted unit doesn't cascade.

**No unit and a missing unit are different states.**

- **Null** means the row was never assigned. It behaves as today.
- **A reference to a unit that is missing or soft-deleted** is an
  orphan. This happens when another device deleted the unit, or the unit
  hasn't synced yet. An orphan shows "Rebreather not found (still
  syncing?)" and gets no verdict or total. It never falls back to "every
  unit", so a missing unit can't mix two histories.

The new tables are only ever soft-deleted (`deleted_at`), never deleted
with `DELETE`. A queued `DELETE` carries no owner and replays under
whoever is signed in (`ccrlogger_backend_connector.dart`), which matters
now that setup ids repeat across accounts.

## 5. Which unit a dive was on

### 5.1 Matching

A dive's unit is decided in this order:

1. **Chosen for this dive:** the dive's `dive_annotations.rebreather_id`
   (5.3), when it points at a live unit. It wins over every link, also
   for a computer that isn't shared. That covers the borrowed controller
   and the one dive on a friend's unit.
2. **The links:** the rules below.

A link matches a dive when all three hold:

- **Vendor:** the dive's effective vendor (`effectiveVendor` in
  `same_dive_matcher.dart`) equals the link's vendor. A NULL vendor is
  Shearwater on a download. On a Subsurface copy from before phase 1
  (`parser_version == -1`) it means unknown. An unknown vendor matches
  a link of any vendor.
- **Serial:** the dive's serial equals the link's serial. For unknown or
  non-Shearwater vendors, it may also be one of the link serial's
  `subsurfaceSerialForms`, so the legacy hex form of the same computer
  matches.
- **Time:** the dive's start, in milliseconds (`start_time * 1000`), lies
  in `[from_date, to_date)`.

A dive that matches non-shared links of more than one unit is a conflict
(6.4). A dive that only matches shared links and has no chosen unit is
**unassigned** (5.3). A dive that matches no live link is on no unit.

For lists of dives this is one query: dives joined to the links. There
are no per-dive lookups.

A download that rewrites a dive's serial keeps it on the unit when the
new serial is the same computer (the decimal form of the legacy hex
reading matches through the serial forms). If the new form doesn't
match, the unit screen lists "Dives from computers on no unit" (8),
with a one-tap attach. Such dives are never dropped silently.

### 5.2 One dive logged by two computers

Two computers on one unit can log the same dive: a Petrel and a NERD 2,
or a backup computer added to the unit.

Rows are the same physical dive when all of these hold:

- they come from **different** computers (two dives from one computer are
  never merged);
- they are on the same unit;
- their starts are at most 5 minutes apart;
- their time ranges (`start_time` to `end_time`) overlap for at least
  half of the shorter one.

The grouping is pairwise from the earliest row: a row joins a group only
when it matches the group's first row, so a chain of overlaps can't merge
two dives.

From each group, cells and packs each pick their own copy:

- **For a cell:** the copy with the most samples at 5 mV or more for its
  slot. Ties go to the link with the earliest `from_date`, then the
  smallest dive id. A copy without cell data never hides one that has it.
- **For a pack:** the longest copy's duration.

The 5-minute window is wider than `kSameDiveWindowSeconds` (60 s) on
purpose. That constant matches one computer's dive across import paths.
Here two computers' clocks are compared, and they drift.

Merged dives don't matter here. A cell's history is built from real dive
rows, as it is now.

### 5.3 A computer shared between units

**Shared links.** A computer that moves between units gets a link to
each unit it is used on, all with `shared = 1`. The links can overlap
in time, open-ended or not.

A dive from a shared computer belongs to a unit only when the diver
chooses one. That choice is stored per dive in
`dive_annotations.rebreather_id`.

Until a unit is chosen, the dive is **unassigned**:

- it counts for no cell and no pack;
- it never falls into the history of every unit;
- it is listed for a choice (below).

**Choosing at download time.** This is the main path.

- When the connected computer has shared links, the import screen asks
  **before** the download writes anything: "Which rebreather was this
  Petrel on?" It offers the computer's shared units and **Choose per
  dive**.
- The default is the unit chosen at the last download from this
  computer.
- One unit for the whole download suits the usual case: one download per
  dive day.
- **Choose per dive** lets the diver pick a unit for each new dive.
  Dives are grouped by day, with one picker per day and a per-dive
  override.
- The choice is written in the same transaction as the dives
  (principle 8). Each chosen dive gets its annotation row with
  `rebreather_id` set.
- Skipping the question leaves the dives unassigned. The download
  itself is never blocked.

**Dives that arrive another way.** Dives from a Subsurface sync, a FIT
file or another device's download have no import screen on this device.
Each one gets the default described under "Suggesting a unit" below,
or is unassigned when there is none.

**Choosing later.**

- **Dive list, multi-select:** select dives and give them one unit in a
  single write. It covers dives that arrived without a choice, and a
  wrong choice repeated over a trip. One transaction, so a failure leaves
  every dive as it was.

- The Rebreathers card shows "12 dives from Petrel ···A1B2 need a
  rebreather". The list there is grouped by day and works like **Choose
  per dive**.
- **Dive detail, Information tab** has a **Rebreather** picker on every
  dive, shared computer or not.
- A manual choice made there is the per-dive override from step 1 in
  5.1.

**Suggesting a unit.** The app doesn't detect the unit from the dive
data (2, non-goals), but it may suggest one:

- the unit chosen for the previous dive on the same day from this
  computer;
- otherwise the last unit chosen for this computer.

A retired unit is never suggested. A suggestion that would be a retired unit is
dropped.

A suggestion is only pre-filled. It is never written until the diver
confirms, so an unconfirmed suggestion leaves the dive unassigned.

**Merged dives.** A merged dive has one annotation row, on its earliest
member (`annotationsDiveId`). Its unit applies to every member.

**Halcyon Symbios.** Nothing is specific to Halcyon here; the same rules
apply to any vendor.

- Symbios dives come in through libdivecomputer if a backend reads them.
  If not, they come in as Subsurface or FIT dives.
- Whether its logs carry a per-unit identifier that would make the
  choice automatic is open question 5.

**No global setting.** "Shared" is a property of the computer's link, set on the rebreather screen with "This
computer moves between units". It isn't a global switch: one diver can
have a dedicated Petrel on one unit and a shared one on two others.

## 6. Cells

### 6.1 History, slot rule, delete

- **History**: `_divesInWindow` gets a `rebreatherId`.
  - A cell with a unit gets that unit's dives in its window, after 5.2.
  - A cell with no unit behaves as today.
  - An orphan gets nothing (4.3).
- **Slot rule**: one active cell per `(rebreather_id, slot)`. Cells with no
  unit form their own group with the old rule among themselves.
- **Delete** (`deleteCellIfUnused`): a cell can't be deleted while its
  history holds a dive with mV data for its slot. That is the count the
  screen shows as "Dives with mV data", so the button and the number
  agree.
  - For slot 4, which has no mV data from a Petrel, any dive of its unit
    in the window counts.
  - A cell with neither date set gets the same check over all its dives.
    Today it is deleted without one, although its chart uses every dive.

### 6.2 Dive detail labels (`activeCellsAt`)

`activeCellsAt` takes the dive's unit (5.1). For each slot:

1. that unit's active cell;
2. otherwise an active cell with no unit;
3. otherwise nothing.

A dive on no unit gets step 2 only. Within a step, the latest
`installed_date` wins, then `created_at`, then `id`. A cell with no
install date qualifies only when no dated cell does, as its history
window has no start.

### 6.3 Moving a cell to another unit

**Move to…** does two things in one write:

- it retires the row;
- it adds a row on the other unit (any free slot) with the same label and
  notes, and `previous_cell_id` set to the old row.

History and the health verdict follow the chain: each row's own window on
its own unit, joined in date order. BASELINE stays the first five dives of
the physical cell, so a spare moved mid-trip keeps its verdict. The list
shows only the latest row of a chain.

One unit per row keeps each history query simple, and the chain carries
the cell's life across units.

### 6.4 Conflicts after sync

Two offline devices can each pass the DAO's checks and then sync into a
state the checks forbid:

- One computer fitted to two units for overlapping dates. The dives in
  the overlap match both units. They count for neither, and the
  Rebreathers card shows "XCCR and FX both claim Petrel ···A1B2 from 3
  to 9 Mar. Fix the dates."
- Two live units with the same name. Both stay, each shows "Another
  rebreather has this name", and the user renames one.
- Two active cells in one slot of one unit. Both stay and both carry a
  "Two cells in slot 1" warning. Their histories are the same dives,
  which is visible and harmless until one is retired.

Nothing resolves a conflict silently. Each one has a single place where
the user fixes it.

### 6.5 Slot range

Slot stays 1 to 4, as the manual says. Slot 4 still has no mV data from a
Petrel.

All the computers on a unit are assumed to report the same cells in the
same slot order. A unit wired otherwise is an open question (13).

## 7. Setting up, and existing data

### 7.1 First setup

The Equipment tab shows a card when the user has CCR or SC dives
(`DiveMode.isCcr`) and no rebreathers: "Your cells and scrubber packs
aren't tied to a rebreather yet. Update Anchorline on all your devices,
then set up." The card links to the reason (9.3).

**Set up** opens a sheet that lists each computer with CCR dives: its
nickname or model, the end of its serial, its dive count and its date
range.

- Serial forms of one computer are shown as one row (5.1).
- The user puts each computer on a unit and names the units. A computer
  can also be put on several units with "Moves between units". Its links
  are then shared (5.3), and its existing dives are listed for a choice
  per day, defaulting to unassigned.
- The default is one unit per computer, named after its nickname or
  "Rebreather". A name already taken gets a number: "Rebreather 2".

Setup rows get deterministic ids, so running setup on two devices before
sync converges:

- **A unit** takes `rb_` plus the first 16 hex digits of
  `sha256('<vendor>:<serial>')`, from its first computer by `(vendor,
  serial)` order.
- **A link** takes `rbc_` plus the same hash of `'<unit id>:<vendor>:<serial>:<from
  date or 0>'`. The unit is part of the hash, so a computer put on a
  different unit gives a different link row, never an update to the same
  one.

The same grouping on two devices gives the same rows, and the second
upsert lands on the first. A different grouping on two devices gives a
conflict (6.4), not a silent overwrite.

Setup runs only after PowerSync's first full download of the session
(`hasSynced`). Its PUTs for `rebreathers` and `rebreather_controllers`
upload as inserts that ignore an existing `(owner_id, id)` (`on conflict
do nothing`), not as upserts. A stale setup from a second device then
can't rename a unit or clear a tombstone on the server. The service spec
(#317) uses the same rule for its built-in items.

Setup never revives a deleted row. If a row with the computed id exists
with `deleted_at` set, setup uses a random id instead. Units and links
added later by hand also get random ids.

### 7.2 Existing cells and packs

This runs at the end of setup, and never on its own. For each cell with
no unit, setup looks at the CCR dives in its window:

- **All of them on one unit, none on no unit:** proposed for that unit.
- **Dives on several units, or some unassigned or on no unit:** listed
  with the counts,
  for example "Cell 1 (Analytical #1234): 41 dives on XCCR, 12 on FX, 3 on
  no unit. Pick its unit or leave it for now." Nothing is assigned on a
  partial match.
- **No dives in its window:** stays null.

Packs follow the same rule over their dives.

**A closed pack keeps its stored total.** Setup may set its unit, but it
never recomputes the total. An older build closed it with no
`ended_date`, so its window is unknown.

The sheet shows everything before writing, and writes nothing until the
user confirms. This is a user-started write on one device, not a
migration: a migration runs on every device and can't ask about the mixed
cases.

### 7.3 New cells and packs

- **Add cell** and **New pack**: the unit picker defaults to the unit of
  the most recent CCR dive. With no units, the picker is hidden and the
  row gets null, as today.
- **Pack window**: a pack runs from its start to the next pack **of the
  same unit**, or to its `ended_date` once closed. Packs with no unit keep
  today's rule among themselves. A pack's minutes are the runtime of its
  unit's CCR and SC dives, after 5.2. A CCR dive that ends on bailout
  counts in full. OC dives on a linked computer don't count.
- **Closing a pack** writes `ended_date` as well as `total_minutes`.
- **Scrubber reset from the computer** (`applyScrubberEvents`, once the
  parser reports one): it resolves the unit from the dive's vendor,
  serial and start (5.1).
  - **On a unit:** in one transaction it closes that unit's open packs at
    the reset and starts one. It does nothing when that unit already has a
    pack starting at the same reset, so re-importing the dive is
    idempotent.
  - **On no unit:** it acts the same way on the packs with no unit only.

## 8. UI

- **Equipment → Rebreathers** (new card, above O2 Cells):
  - The list of units with their computers, and the conflicts from 6.4.
  - **Dives from computers on no unit**: CCR dives whose computer is on
    no unit, with **Attach to…**.
  - The detail screen has name, serial and notes. Under **Computers**, add one
    from the known dive computers with optional "fitted from / until"
    date and time (default: start of the local day). It also has retire,
    and delete. Delete is refused while live cells or packs point at the
    unit, or while any dive was chosen for it or matches one of its links:
    those dives would show "Rebreather not found". The screen offers retire
    instead. A retired unit stays selectable on dives that already use it.
- **Dive list:** a unit filter, the unit on each CCR row, and multi-select
  to give several dives one unit (5.3).
- **Dive computer detail**: a line "On: XCCR (since 3 Mar 2025)" with a
  link to the unit.
- **O2 Cells list**: grouped by unit, with cells with no unit last under
  "No rebreather".
- **Cell detail**:
  - A **Rebreather** picker next to **Slot**.
  - A cell with no unit while units exist shows "This cell counts dives
    from every unit. Pick its rebreather."
  - An orphan shows "Rebreather not found".
  - The `SlotInUseException` message names the unit: "Slot 1 on XCCR is
    already in use by …".
  - **Move to…** (6.3).
  - The screen shows "N dives, M with mV data".
- **Scrubbers**: the same grouping and picker.
- **Dive detail, Information tab**: a **Rebreather** line with a picker,
  on every dive. It shows "XCCR", "Not chosen" for an unassigned dive, or
  "None" for a dive on no unit.
- **Import screen**: the question "Which rebreather was this … on?"
  before a download from a shared computer, with **Choose per dive**
  (5.3).
- **Rebreather detail, Computers**: the "This computer moves between
  units" switch on each link.

## 9. Sync and the migration

### 9.1 `supabase/migrations/0029_rebreathers.sql`

It must pass `lint_migrations.sh`.

- **Tables:** `rebreathers` and `rebreather_controllers`, each with:
  - `owner_id uuid not null references auth.users(id) on delete cascade`,
    which "Delete my account" (`0022`) relies on;
  - `primary key (owner_id, id)`;
  - RLS `auth.uid() = owner_id`;
  - `revoke all` then `grant select, insert, update, delete … to
    authenticated, service_role`;
  - the guarded `alter publication powersync add table`.
- **Index:** on `rebreather_controllers (owner_id, dc_vendor, dc_serial)`.
- **Column on the new units table:** `rebreathers.serial text`, in its
  `create table`.
- **Columns:** `add column if not exists` for:
  - `oxygen_cells.rebreather_id` and `previous_cell_id`;
  - `scrubber_sessions.rebreather_id` and `ended_date`;
  - `dive_annotations.rebreather_id`.
- **Column on the new links table:** `rebreather_controllers.shared
  integer not null default 0`, in its `create table`.
- `notify pgrst, 'reload schema'`.

### 9.2 In the app

- **`lib/sync/cloud/powersync_schema.dart`:** the two tables and the four
  columns.
- **`infra/powersync-sync-streams.yaml`:** one `user_data` line per new
  table. Neither table carries `dc_family`, so neither is gated.
- **`lib/sync/cloud/cloud_data_wiper.dart`** (Reset Everything): both
  tables, listed before `dive_computers`. Without them, a reset leaves
  units that sync back.
- **`lib/sync/cloud/owner_id_backfiller.dart`:** both tables.
- **No Drift tables.** Cells and packs already live in PowerSync only.

### 9.3 Order, and older builds

**Order.** Inserts replay as whole-row upserts and edits as PATCH with
the changed columns. Either fails once it carries a column the server
doesn't have. Before a build that writes these columns ships, check that
all of these are live:

- the migration;
- the PostgREST reload;
- the publication;
- the deployed sync streams.

Use the REST check in `ARCHITECTURE.md` for the columns. Egbert deploys;
this spec hands over the SQL.

**Older builds on another device** (1.2.1 and earlier) don't see the new
tables or columns. They keep showing the mixed history.

- **Editing a cell's label or notes there is safe.** It sends a PATCH
  with the changed columns only, so the server keeps `rebreather_id`.
- **Adding a second unit's cell there still fails** on the old global
  slot rule. The failure is local and harmless.
- **Some writes from an old build damage the new data:**
  - Closing a pack there stores a total mixed over every unit's dives,
    with no `ended_date`. The new build shows such a pack's total as
    "closed on an older version" and offers **Recount** from the same-unit
    window up to the next same-unit pack.
  - Deleting a cell that has neither date set removes it without the
    new check.

That is why the setup card asks to update every device first, and the
release notes say so too. An old build below `dc_engines = 2` also leaves
libdivecomputer dives out of its pack totals. That is today's behaviour
on old builds, not new.

## 10. Testing

Tests come first, one per rule (`ARCHITECTURE.md`).

**DAO** (`test/data/db/equipment_dao_test.dart`), with dives from two
serials in one window:

- **Cells:**
  - A cell on unit A returns only A's dives.
  - Two active slot 1 cells, one per unit, are allowed. A second slot 1
    cell on the same unit is refused.
  - A cell with no unit behaves as today. An orphan returns nothing.
  - Delete follows the "with mV data" count. A cell with no dates is
    checked too.
  - `activeCellsAt` with a dive on A, on B and on no unit, including a
    newer cell with no unit that must not hide A's.
  - A moved cell's chain gives one history and one baseline.
- **Links:**
  - A computer moved from A to B at a time of day sends the dives before
    and after to the right unit (millisecond link dates against second
    dive starts).
  - A legacy hex serial and a NULL-vendor Subsurface copy match their
    computer's link. A NULL-vendor download matches only a Shearwater
    link.
  - Overlapping links for one computer, and `dc_serial = 0`, are refused.
    Overlapping links written behind the check give a conflict, and the
    dives count for neither unit.
- **Shared computers (5.3):**
  - A dive from a shared computer with no choice counts for no unit.
  - Choosing a unit at download writes the annotation in the same
    transaction as the dives.
  - **Choose per dive** with two days on two units sends each day to its
    unit.
  - A per-dive choice wins over a non-shared link.
  - A merged dive's choice applies to all its members.
  - An unconfirmed suggestion writes nothing.
  - Overlapping links are allowed only when all are shared.
  - Older Subsurface sync and annotation round-trips keep the new column
    (the plan checks that `foreignEditConflict` doesn't fire on it).
- **Names and delete (4.1, 8):**
  - A second live unit with the same name, in any case, is refused. A
    soft-deleted one doesn't count.
  - Delete is refused with a dive chosen for the unit, or matching its
    link, and allowed when none does.
  - A retired unit is not suggested, and still resolves on its dives.
  - Multi-select assign writes all dives or none.
- **Dedupe (5.2):**
  - Two computers on A logging one dive: counted once, and the cell
    takes the copy with mV data even when it is the second computer.
  - Two back-to-back dives on one computer are never merged.
  - A chain of overlaps doesn't merge the first and last dive.

**Packs:**

- A pack counts only its unit's CCR and SC dives, once.
- An FX pack doesn't end an XCCR pack.
- A reset closes only its unit's packs, and repeating it changes nothing.
- A closed pack keeps its total through setup.

**Setup (7.1, 7.2):**

- Deterministic ids match on a second run, and a deleted id isn't
  revived.
- A single-unit cell is proposed. Mixed and partial cells stay null and
  are listed.
- Nothing is written before the user confirms.

**Sync:**

- `powersync_schema_test` and `sync_streams_config_test` with the new
  tables.
- The wiper and backfiller lists include them.
- `lint_migrations.sh` passes on `0029`.
- On a test account: insert, edit (PATCH), and a second device
  downloading a unit before and after its cells.

**Widgets:** the cell picker and its hints, the grouped list, the setup
sheet and the conflict line.

**In the app:** run it with two computers' dives and check the cell
chart and a pack's total.

## 11. User manual

- **New page** `docs/user/rebreathers.md`, with screenshots.
- **`o2-cells.md`:** the Rebreather field, the grouping, "Move to…", and
  that "Dives with mV data" counts the unit's dives.
- **`scrubbers.md`:** a pack ends at the next pack of its unit; only CCR
  dives count.
- **`dive-computers.md`:** the "On:" line.
- **`equipment.md`:** the new card.

## 12. Also fixed with this

The `sensorCalibrationJson` comment in `lib/data/db/tables.dart` says
`ppo2_bar = mV * cal / 1000`. The parser already divides the stored
factor by 100000 (`parsed_dive.dart`). So the formula is `mV * cal`, with
0.021 bar/mV as the default, as the Subsurface mapper computes. Raised in
#314.

## 13. Open questions

1. **Wiring.** Can two computers on one unit see the cells in a different
   slot order (a splitter wired differently)? If so, a link needs a slot
   map. Proposed: assume the same order now, and ask Peter and Roland.
2. **Rebreather model.** A free-text name only, or also a model list (JJ,
   XCCR, SF2, Liberty, …) for later per-model defaults such as the
   scrubber duration? Proposed: name only now.
3. **Per-dive override.** Settled: it is in, as part of 5.3, and also
   covers a borrowed controller or one dive on a friend's unit.
4. **Dedupe thresholds.** Are 5 minutes and half of the shorter dive
   right? Check them on real logs from a unit with two computers.
5. **Automatic unit from the log.** Does a Symbios log, or a Petrel log
   on units with their own electronics, carry an identifier of the unit
   (a head or scrubber serial)? If so, a link could match on it and skip
   the question. This needs real Symbios logs; ask testers who dive one.
6. **The question at every download.** Is asking before each download
   from a shared computer welcome, or should **Remember for this
   computer** skip it and use the last unit until changed? Proposed: ask
   every time, with the last unit pre-selected. The question costs one
   tap and a wrong unit costs a wrong cell verdict.

7. **Unit back to Subsurface Cloud.** Is the chosen unit written back to
   the dive in Subsurface Cloud, or does it stay in Anchorline only? A
   write-back needs a place Subsurface keeps on re-save (a per-dive
   key-value line is the candidate), and that must be checked against the
   desktop app before it goes in. It must also stay clear of
   `foreignEditConflict`. Proposed: Anchorline only for now.

## 14. Out of scope

- #314, the per-dive agreement score. Its scores attach to a cell
  through the same unit lookup.
- Unit service (yearly, major, parts): its own spec,
  `2026-11-29-equipment-service-design.md` (#317), built on this one.
- Scrubber duration limits per unit.
- Detecting the unit from the dive data.
