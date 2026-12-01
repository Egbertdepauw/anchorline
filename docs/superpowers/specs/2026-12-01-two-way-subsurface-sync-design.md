# Two-way Subsurface sync: design

**Date:** 2026-12-01
**Status:** Approved by the maintainer, 2026-12-01 (version `fd6b784`). Corrected the same
day after a simulation found two ways that version's merge rule could lose an edit (§3, §10);
**the correction awaits the maintainer's confirmation.**
**Builds on:** `2026-05-11-subsurface-write-direction-phase-1-design.md` (this is
its phases 3 and 4) and #360.
**Replaces, in** `2026-11-02-subsurface-sync-service-design.md` (approved, on
branch `spec/subsurface-sync-service`): the one-way non-goal and decision 3;
decision 9 and the `replace` job; the unattended rewrite of Divecomputer files
(§7.5, `repaired`); decision 10 and "Deletes"; and the column lists and the
read-only rule of `subsurface_sync_state` and `subsurface_sync_dives` (§7.8).
The rest of that spec stands.

## Why

Divers edit in Subsurface as well as in Anchorline: buddies, places,
temperatures. Until #360 a push overwrote those edits. Since #360 a push only
adds, so a change or a cleared value no longer reaches the other side at all.
`docs/TERMS.md`, `docs/PRIVACY.md` and `docs/RELEASE_AND_MONETISATION.md` already
promise two-way sync.

## Decided by the maintainer

1. Everything both programs support around the dive profile syncs both ways.
2. A profile recorded by a dive computer has one source of truth: the dive
   computer. Sync never edits a recording, on either side.
3. When both sides changed the same field, ask per field and leave both
   untouched until answered.
4. Approach A (below).
5. The question list has "use one side for all" buttons (§6).
6. A dive deleted on one side is always asked about before anything is deleted on the
   other (§7).
7. A run that would change or clear values on more than 25 dives in Anchorline shows the
   list and asks first (§5).

**A reviewer read the first draft against the code and Subsurface's source.** Its findings
(edits made over a stale value, reverts during a push, partial uploads, omitted temperature
lines, real folder names) are worked into §1–§8.

## Goals

- A change or a cleared value on one side reaches the other at the next sync.
- New dives travel both ways.
- Nobody's edit is lost without them choosing it. When in doubt, ask or do
  nothing.
- Dives inside Subsurface trips take part.
- The merge is pure Dart in `subsurface_core`, so the server can use it unchanged.

## Non-goals

- Running unattended. The app syncs when the user taps Sync; the server spec
  owns automatic sync.
- Running the sync on an iPhone or iPad before the server exists. They can
  answer questions (§6).
- Trips themselves, photos, dive numbers (`Dive-NNN` against
  `user_dive_number`) and merge groups.
- Fields only one program has: undersuit, DPV, camera, the free-text weight
  system, conditions, scrubber, cells, planner.
- Text merging inside one field. A notes field changed on both sides is a question.
- Bookmarks and other events. They live in the Divecomputer file (decision 2), and
  Anchorline has no editor for them.

## Anti-goals

- A force-push, or any write to an existing Divecomputer file.
- A rule that picks a winner by clock time.
- Taking an unreadable, missing or not-yet-downloaded value for a cleared one.

## Approaches

- **A. Shared merge code, app first; the last agreed value per field in a synced
  table.** Chosen. Works before the server exists, and the server reuses it.
- **B. Server only.** Automatic, and works on iPhone from the start, but nothing
  arrives until the server does.
- **C. Remember only the last synced commit and diff against it.** Least to
  store, but one commit can't represent a question left open on one field, or
  edits made offline on another device.

## 1. Fields

| Field | Anchorline | Subsurface (`Dive-NNN` unless noted) | Compared as |
|---|---|---|---|
| notes | `notes` | `notes` | text, line endings normalised |
| buddies | `buddies` | `buddy` | ordered list of trimmed names |
| divemaster | `divemaster` | `divemaster` | trimmed text |
| suit | `suit` | `suit` | trimmed text |
| tags | `tags` | `tags` | set |
| rating, visibility, waves, current, surge, chill | same names | same names (`wavesize`) | 1–5; 0 is empty |
| air and water temperature | `air_temp_c`, `water_temp_c` | `airtemp`, `watertemp` | 0.1 °C |
| weights | `weights` | all `weightsystem` lines | ordered list, as one field |
| site | name, latitude, longitude | `divesiteid` and the `Site-` file (§4) | name and position at 1e-5°, as one field |
| cylinder | the linked equipment cylinder | `cylinder` description, vol, workpressure | stage 4 (§11) |

- **Temperatures.** Subsurface leaves out a dive's `airtemp` or `watertemp` line when
  it equals the dive computer's (`save-git.cpp`, `save_dive_temperature`), so an absent
  line isn't a cleared value. S is then the recording's temperature, and equals A when
  A is that temperature or empty. Only with no recorded temperature is absent empty.
  Nothing is filled into Anchorline from the recording.
- Gas mixes and start and end pressures are the recording's and don't sync.
- A field has one canonical form. A comparison is between canonical forms, so
  formatting never counts as an edit.
- A value that doesn't survive a round trip (a buddy name with a comma, a
  temperature with more decimals) is compared as it reads back.
- **Anchorline can be unknown too:** a buddies, tags or weights column that doesn't
  decode (today it reads as an empty list), or a soft-deleted annotation row. A missing
  row is an empty annotation.
- A value that can't be parsed makes that field *unknown* for the run: not read,
  not written, not asked, and its remembered value stays.

## 2. What is remembered

Three synced PowerSync tables. Each needs `primary key (owner_id, id)`, the sync
metadata, grants, RLS, a line in `powersync-sync-streams.yaml`, an entry in
`cloudSyncTables` and `OwnerIdBackfiller`. They carry notes and names, so the privacy
rules for `dive_annotations` apply.

`subsurface_sync_state`, one row per owner:
`account_key` (SHA-256 of region and lower-case email), `last_commit`,
`last_run_at`, `last_success_at`, and what the server spec adds later.

`subsurface_sync_dives`, one row per dive (`id` = dive id):

- `account_key`: rows for another account are ignored and replaced.
- `folder`: where the dive was last seen.
- `base_json`: `{field: canonical value or null}`. **A missing key means never agreed;
  null means both sides agreed it is empty.**
- `questions_json`: `{field: {anchorline, subsurface}}`.
- `answers_json`: `{field: {choice, anchorline, subsurface, edits}}`, a separate column so an
  answer from another device doesn't overwrite a run's columns (PowerSync uploads only
  changed columns).
- `presence`: `both`, `asked_gone_remote`, `asked_gone_local`, `only_anchorline`,
  `only_subsurface`. Restoring or re-importing a dive sets it back to `both`.

`subsurface_field_log`, append-only, random ids, one row per edit of a field:

- `seen` (the canonical value the user was looking at) and `new`, written in the same
  transaction as the annotation column, by every writer (§5);
- `device` and `seq`, a counter per device. Clocks aren't used: they can't order two
  devices;
- `consumed_at`, set when a run has dealt with it. Consumed rows are deleted after 90
  days.

The log exists because two values can't tell *what the user was looking at*. An edit
made offline over x says so, even when a sync has since put y there, in whatever order
the two uploads land. Rows are never updated except to be consumed, so two devices
can't overwrite each other's.

## 3. The merge

Pure function in `subsurface_core`. Per dive and field: B the remembered value, A
Anchorline's, S Subsurface's, E the unconsumed edits.

E is **clear** when all its edits come from one device, in `seq` order each `seen` is the
`new` before it, and the last `new` is A. Otherwise somebody's edit isn't in A.

First match wins:

| Case | Result |
|---|---|
| any of A, S unknown | nothing |
| an answer for exactly these A, S and E | do what it says, consume E |
| A = S, and E is empty or clear | remember it, consume E, drop any question |
| A = S, E not clear | question: a different edit is still in E |
| B never agreed, first sync, E empty or clear, one side empty | fill the empty side |
| B never agreed, otherwise | question |
| E empty, A = B | take S into Anchorline (S may be empty) |
| E clear, and S is the `seen` of one of its edits | write A to Subsurface (A may be empty) |
| anything else | question |

So Anchorline replaces Subsurface's value only when the user who made the edit had **that
very value** in front of them. B never permits a write to Subsurface; it only permits
taking S in.

*Anything else* covers both sides changed, two devices that edited, edits
made over a value that sync has since replaced, and **A differing from B with no edit
recorded**. That last case is an old build saving a whole annotation, or a row whose
upload was refused and reverted. Neither may reach Subsurface without being asked.

While a question is open, neither side is written and B stays. An answer for other
values than the current ones is dropped and asked again. *Anchorline's value* in a
question is A. The last `new` of every device in E is offered too, where it differs.

"First sync" means the owner has no `last_commit` for this account. The fill in that row
can bring back a value cleared on one side before the first sync: that can't be told from
one never entered, and it loses nothing.

Every write to Subsurface changes only the field's own lines in the existing file and
keeps every other line byte for byte. At write time the planner checks that S in the
tree it is about to commit equals the S it merged. A file that can't be read is skipped
as today.

This replaces #360's fill-only rule. ARCHITECTURE.md's safeguard line becomes: *the
planner writes a value over an existing one only when a recorded edit shows the user saw
exactly that value, or the user answered for exactly those values.* The `dc_supplied_ppo2` rule and the ban on force-pushes don't
change.

## 4. Sites

A Subsurface site is one file shared by many dives; Anchorline keeps the site on
each dive.

- **Subsurface renames or moves a site:** every dive pointing to it takes the new
  value through the merge, as one entry in the result.
- **Subsurface points a dive to another site:** that dive takes it.
- **Anchorline changes the site on some of a site's dives:** the file is not
  touched. Those dives are pointed to an existing site with that name and
  position, or to a new one.
- **Anchorline changes it identically on all of a site's dives:** the same, unless
  every dive pointing to that file in the repository is in the plan with that
  same new value and no question. Only then is the file renamed or moved.
- **Anchorline clears the site:** the `divesiteid` line is removed. The site file
  stays.
- A site with a name and no position syncs too. New sites get a random id, checked
  against the repository, instead of today's hash of the position.
- The site's description, notes and geo lines are Subsurface's and are kept.

## 5. One run

1. **Preconditions.** Signed in; PowerSync connected; upload queue and sync quarantine
   both empty; a checkpoint downloaded after the run started. Otherwise the run stops
   before touching git and says why.
2. Reset the clone to the remote (#357) and read it.
3. **History check.** If `last_commit` is not an ancestor of the remote's tip, the
   history was rewritten or restored. For this run every difference is a question,
   one-sided ones too; no dive is imported, pushed as new or asked about as gone, and
   the user is told. Answering records new remembered values.
4. Plan: merge every dive (§3), find new dives on both sides and gone dives (§7).
5. **If more than 25 dives would have a value changed or cleared in Anchorline, show the
   list and ask before applying anything.** Filling an empty value doesn't count.
6. Commit and push, if there is anything to write. A rejected push, or one whose outcome
   isn't known, ends this attempt; the next starts at step 1, at most three times.
7. After the push, or when there was nothing to push, one local transaction per dive:
   - outgoing fields: set B to the pushed value and consume the edits the merge read. Done
     even if the user has edited again meanwhile; that edit stays unconsumed;
   - incoming fields: only if A and E are still what the merge read, write the column and
     B. Otherwise leave both for the next run.
   Then import the new dives.
8. Last, store `last_commit`.

**Why a crash anywhere is safe.** A crash between 6 and 7 leaves the edits unconsumed. If
nothing else changed, the next run finds A = S. If the user reverted in between, their
chain passed through the pushed value, so they saw it, and the revert is pushed.

**Why uploads that arrive apart are safe.** The annotation, B and the log go up as separate
requests and one can be refused. A missing log row leaves A ≠ B with no edit or a broken
chain; a missing column leaves edits that don't end in A. Both are questions.

Two devices running at once are ordered by git: the second push is rejected and that
device waits for a new checkpoint.

**Every writer of annotations** writes only the columns it changes, in a transaction that
re-reads the row, and records the edit with the value it was looking at:
`DiveAnnotationsNotifier.save` (the value loaded into the screen, not the one in the
database), `renameBuddy`, `deleteBuddy`, `renameSite`, `deleteSite`, the bootstrap
importer and the sync itself (which records no edit). A test fails when anything else
writes those columns. A device that isn't signed in records edits too.

**Old builds.** +51 and earlier overwrite Subsurface on their own push. They also save
whole annotations without recording edits; on a newer device that gives questions, not
overwrites. The release notes say to update every device first.

**New dives from Subsurface.** The importer's mapping and commit are split from its clone
and folder walk, so the run uses the snapshot it just read and never the separate
`-bootstrap` clone.

## 6. Questions

Open questions show as a count on Settings → Sync and as a list on every platform,
iPhone included. Answers sync, and the next run on a device with git applies them.

    Sync questions (3)
    ────────────────────────────────────────────
    #412 · 18 Apr 2026 · Hemmoor
      Buddies
        ( ) Anchorline   Sam, Kim
        ( ) Subsurface   Sam
      Water temperature
        ( ) Anchorline   6.0 °C
        ( ) Subsurface   7.0 °C
    ────────────────────────────────────────────
    [Use Anchorline for all] [Use Subsurface for all]
    Answers are applied at the next sync.

- Nothing is preselected, and an empty value is shown as "(empty)".
- The two buttons ask for confirmation with the number of fields. They answer
  only field questions listed at that moment, never deletions.
- The first sync has no remembered values, so every real difference is a question.
  Equal values are remembered silently.

## 7. Deleted dives

- **Gone in Subsurface** means: the row says `both`, the history check passed, the whole
  repository was read without an error, and no Divecomputer file in it, first or later in
  its folder, in or out of a trip, has the dive's serial with a matching start time (§8),
  or its `diveid`. Anchorline asks: *Keep only in Anchorline / Put back in Subsurface /
  Delete here too*. Nothing is preselected. Until answered it is not pushed as new. Today
  it would be.
- The question says that merging dives or changing a dive's time in Subsurface can look
  like a deletion, and lists dives in Subsurface within 24 hours of it.
- **Deleted in Anchorline** (soft-deleted): ask *Keep only in Subsurface / Delete there
  too*. Not asked when another local dive, alive or not, matches the same remote dive.
  Until answered, and after "keep", it isn't imported again.
- Deleting in Subsurface removes the dive's folder only when it holds exactly one
  `Dive` file and one `Divecomputer` file. Otherwise nothing is removed and the user is
  told.
- A moved or renamed folder with the same recording is a move, not a delete.
- **Undo.** Today a deleted dive can only be restored from the snackbar right after. A
  "Deleted by sync" list on the questions screen gets a **Restore** button that calls
  `restoreDive`. A dive deleted in Subsurface stays in its git history; putting it back
  is *Put back in Subsurface* after a restore here.

## 8. Matching dives

- **Folder names** follow Subsurface's `save-git.cpp`: a dive folder is
  `[[yyyy-]mm-]dd-Ddd-hh=mm=ss`, with the year and month given only where they differ
  from the folders above, and any name can end in `~<hex>`. A trip is `dd-Name`, also
  with `~<hex>`. The dive file is `Dive-<n>`, or `Dive` when unnumbered; the recordings
  are `Divecomputer`, or `Divecomputer-001` and on. All of these are read. Any other dive
  file or folder is *unknown*: never matched, never replaced, and it stops "gone" from
  being concluded for that month.
- **One matching rule** for importing, merging and deleting: `findSameDive`, with its start
  time tolerance, over every recording in the folder. An exact match beats one within
  tolerance; more than one candidate is ambiguous. Today the planner matches exactly and
  the importer with tolerance, so one dive can be "already here" for one and "new" for the
  other.
- A dive is written back in the folder where it was found.
- Two local dives matching one remote dive, soft-deleted ones included: neither has its
  fields synced, neither is asked about as gone, and both are listed.
- **Merged dives:** the annotation shown is on the earliest member (`annotationsDiveId`).
  Only that member's fields sync. A Subsurface edit on another member is listed and left
  alone.
- Other brands' dives that Subsurface has sync their fields like any other. They still
  aren't pushed as new dives.

## 9. Reset and account changes

- Reset local data drops the local rows; they return from the cloud. With "Also
  delete cloud data" they are deleted there too.
- Another Subsurface account: rows for the old `account_key` are ignored.
- With no remembered values, the first-sync rules apply.

## 10. Testing

- **Merge:** a table test with every combination of A, B and S from {unknown, empty,
  x, y, z} and the shapes of E and P, per field type.
- **The model.** A throwaway simulation of §2, §3 and §5 (one field, Subsurface, two or three
  devices; a crash possible between any two steps of a run; delayed and refused uploads; a
  push whose outcome is lost; edits from a screen opened long before; reverts to earlier
  values) was run before this version. It found that the approved rule lost an edit in
  about 0.2 to 1.6% of random runs. With the rule above: none in 3.2 million runs, with
  about 6 million crashes. Dropping the edit log, the "saw that very value" condition, the
  clear check when A = S, or git's rejection of a stale push each made it lose edits again.
  It didn't cover answers, clears as a distinct value, first sync, deletes, sites, or the
  real git and PowerSync. An edit whose own upload is refused counts as kept, in quarantine.
- **In CI, the same model against the real merge function,** in Dart, extended to answers,
  clears, first sync and deletes. It must hold that a value a person entered is replaced only
  by a later edit made by someone who saw it, or by an answer that named it. Fixed seeds on
  every PR, a long run before a release. A failing seed becomes a named test.
- **In CI, real code with injected crashes.** The run takes a `faultPoint(name)` hook, a
  no-op in the app. For every named point, between every two steps of §5 and inside step 7,
  a test starts a run in a **separate process** on a real PowerSync database file and a real
  bare repository, kills it with SIGKILL at that point, reopens the files in a new process,
  syncs, and checks the result. Two "devices" are two database directories with a fake upload
  channel that can delay and refuse rows.
- **On real devices, once per release that touches the run:** a debug build can be set to
  stop dead at a chosen fault point. On one Android phone and one desktop, with a throwaway
  Subsurface Cloud account: kill at each point, force-stop from Android's settings, airplane
  mode during the push, and a low-storage write. Then compare a fresh clone with the list of
  edits made. An iPhone joins for answering questions.
- **End to end,** with a real bare repository and two local databases: each row of
  §3; crash after each step of §5; two devices; an edit made offline before and after
  the other device's sync; a refused annotation upload; a restored history; a failed and a
  rejected push; an open editor.
- **Byte safety:** over the fixture corpus, a write of one field changes only that
  field's lines, and no Divecomputer file is ever in the plan for an existing dive.
- Sites: each bullet of §4. Deletes: each answer, and each reason for not deleting.
- Every merge rule's test must be seen to fail when its rule is inverted.
- By hand, before release: the maintainer's own account on real Subsurface Cloud, on
  a copy first, comparing fresh clones before and after.

## 11. Build order

Each is its own PR or small set, and each is safe to ship alone.

1. **Folder names and one matching rule** (§8) in the snapshot and importer. Useful on its
   own: the current push gets them too.
2. **Tables, canonical fields and the merge function,** with no caller.
3. **Every writer saves only changed fields and records edits** (§5). Ships first, so that
   devices log edits before any run reads them. Then the run, questions (§6) and deletes (§7), behind a build-time flag until the hand test passes. Sites (§4) are in this
   step: a half-synced site would ask false questions.
4. **Cylinders.** Incoming: link the equipment cylinder with the same label, volume
   and working pressure; if there isn't one, list it and change nothing. Outgoing: write
   those three values on the `cylinder` line with the same gas. Anything ambiguous is
   left alone.
5. **Docs:** the manual page, ARCHITECTURE.md's safeguard line, the sync-recovery
   skill, and the server spec's replaced parts.

The migration for step 2 must be deployed, with the sync streams, before a build
with step 3.

## 12. Left to the builder

JSON encodings; where the merge sits next to `SyncPlanner`; the wording and widgets
of the question list; how the ancestor check is done with libgit2.
