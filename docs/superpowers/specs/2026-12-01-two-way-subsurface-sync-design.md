# Two-way Subsurface sync: design

**Date:** 2026-12-01
**Status:** Draft, for the maintainer's approval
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

**Proposed, awaiting the maintainer's answer:** P1, the "use one side for all"
buttons (§6). P2, a deleted dive is always asked about (§7). P3, the limit on
unreviewed incoming changes (§5).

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

- `watertemp` in the Divecomputer file is the recording's and is never read here.
- Gas mixes and start and end pressures are the recording's and don't sync.
- A field has one canonical form. A comparison is between canonical forms, so
  formatting never counts as an edit.
- A value that doesn't survive a round trip (a buddy name with a comma, a
  temperature with more decimals) is compared as it reads back.
- A value that can't be parsed makes that field *unknown* for the run: not read,
  not written, not asked, and its remembered value stays.

## 2. What is remembered

Two synced PowerSync tables. Both need `primary key (owner_id, id)`, the sync
metadata, grants, RLS, a line in `powersync-sync-streams.yaml`, an entry in
`cloudSyncTables` and `OwnerIdBackfiller`. They carry notes and names, so they
fall under the same privacy rules as `dive_annotations`.

`subsurface_sync_state`, one row per owner:
`account_key` (SHA-256 of region and lower-case email), `last_commit`,
`last_run_at`, `last_success_at`, and what the server spec adds later.

`subsurface_sync_dives`, one row per dive (`id` = dive id):

- `account_key`: rows for another account are ignored and replaced.
- `folder`, `remote_number`: where the dive was last seen.
- `base_json`: `{field: canonical value or null}`. **A missing key means never
  agreed; null means both sides agreed it is empty.**
- `questions_json`: `{field: {base, anchorline, subsurface}}`.
- `answers_json`: `{field: {choice, anchorline, subsurface}}`, a separate column
  so that an answer from another device doesn't overwrite a run's columns
  (PowerSync uploads only changed columns).
- `delete_state`: none, `asked_gone_remote`, `asked_gone_local`, `kept_apart`.

## 3. The merge

Pure function in `subsurface_core`. Per dive and field, with B the remembered
value, A Anchorline's and S Subsurface's:

| Case | Result |
|---|---|
| A = S | remember it, drop any question |
| B known, A = B, S ≠ B | take S into Anchorline (S may be empty) |
| B known, S = B, A ≠ B | write A to Subsurface (A may be empty) |
| B known, all three differ | question |
| B unknown, one side empty | fill the empty side |
| B unknown, both set and different | question |

While a question is open, neither side is written and B stays. An answer applies
only if A and S are still the values shown when it was given; otherwise it is
dropped and asked again. If the user makes the sides equal by hand, the question
goes away.

Every write to Subsurface changes only the field's own lines in the existing
file and keeps every other line byte for byte. The planner checks, at write
time, that S in the tree it is about to commit equals the S it merged. A file
that can't be read is skipped as today.

This replaces #360's fill-only rule. ARCHITECTURE.md's safeguard line becomes:
*the planner writes a value over an existing one only when Subsurface's value is
still the remembered one, or the user answered for exactly that value.* The
`dc_supplied_ppo2` rule and the ban on force-pushes don't change.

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

1. **Preconditions.** Signed in; PowerSync connected, upload queue empty, and a
   checkpoint downloaded after the run started. Otherwise the run stops before
   touching git and says why. This keeps a stale device from remembering old
   values.
2. Reset the clone to the remote (#357) and read it.
3. **History check.** If `last_commit` is not an ancestor of the remote's tip, the
   history was rewritten or restored. All remembered values count as unknown for
   this run, so differences become questions instead of incoming edits.
4. Import dives Subsurface has and Anchorline doesn't, through the existing
   bootstrap importer, unless §7 applies.
5. Merge. **If more than 25 dives would have a value changed or cleared in
   Anchorline, show the list and ask before applying anything (P3).** Filling an
   empty value doesn't count.
6. Commit and push, if there is anything to write. A rejected push starts again at
   step 1, at most three times.
7. Only after the push (or when there was nothing to push): in one local
   transaction per dive, write the incoming values and the remembered values.
   Re-read the annotation first: if it changed since the merge, skip that dive's
   incoming values and leave its remembered values, so the next run merges it again.
8. Last, store `last_commit` and upload.

A crash between 6 and 7 is safe: next time A = S for what was pushed, and what was
incoming is still incoming.

Two devices running at once are ordered by git: the second push is rejected and
that device waits for a new checkpoint (step 1).

**Saving in the editor.** Dive Detail holds a whole annotation and saves all of it,
so an open screen would undo an incoming value. Before incoming values ship, saving
must write only the fields the user changed. Incoming writes go through the DAO as
column updates, bump `version` and `updated_at`, and create the row when missing.

**Old builds.** +51 and earlier still overwrite Subsurface. The release notes say to
update every device before using two-way sync.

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
- The two buttons (P1) ask for confirmation with the number of fields. They answer
  only field questions listed at that moment, never deletions.
- The first sync has no remembered values, so every real difference is a question.
  Equal values are remembered silently.

## 7. Deleted dives (P2)

- **Gone in Subsurface** means: the row says it was there, `last_commit` is an
  ancestor of the tip, and neither its folder nor any folder with the same serial
  and start time exists, in or out of a trip. Anchorline asks: *Delete here too /
  Keep only in Anchorline / Put back in Subsurface*. Until answered it is not pushed
  as new. Today it would be.
- **Deleted in Anchorline** (soft-deleted): ask *Delete there too / Keep only in
  Subsurface*. Until answered, and after "keep", it isn't imported again.
- Deleting in Subsurface removes the dive's own files. If the folder holds a file
  that isn't its `Dive-NNN` or Divecomputer, or a second Divecomputer, it isn't
  deleted and the user is told.
- A moved or renamed folder with the same serial and start time is a move, not a
  delete.
- Choosing "delete" in Anchorline soft-deletes, so it can be undone.

## 8. Matching dives

- Trip folders (`YYYY/MM/DD-Name/<dive folder>`) are read. The month and year come
  from the trip's folder and can differ from the dive's, so the index must settle
  the dive's date from the folder and the weekday, and treat a dive it can't date
  with certainty as *unknown*: never matched, never duplicated.
- A dive is written back in the folder where it was found.
- Two local dives matching one remote dive: neither has its fields synced, and both
  are listed as such.
- **Merged dives:** the annotation shown is on the earliest member
  (`annotationsDiveId`). Only that member's fields sync. A Subsurface edit on another
  member is listed in the result and left alone.
- Other brands' dives that Subsurface has sync their fields like any other. They
  still aren't pushed as new dives.

## 9. Reset and account changes

- Reset local data drops the local rows; they return from the cloud. With "Also
  delete cloud data" they are deleted there too.
- Another Subsurface account: rows for the old `account_key` are ignored.
- With no remembered values, the first-sync rules apply. Nothing is lost, some
  things are asked.

## 10. Testing

- **Merge:** a table test with every combination of A, B and S from {unknown, empty,
  x, y, z} per field type, and these properties over random edit sequences: a second
  run changes nothing; a value is only ever replaced when B equalled it or an answer
  named it.
- **End to end,** with a real bare repository and two local databases: each row of
  §3; crash after each step of §5; two devices; a restored history; a failed and a
  rejected push; an open editor.
- **Byte safety:** over the fixture corpus, a write of one field changes only that
  field's lines, and no Divecomputer file is ever in the plan for an existing dive.
- Sites: each bullet of §4. Deletes: each answer, and each reason for not deleting.
- Every merge rule's test must be seen to fail when its rule is inverted.
- By hand, before release: the maintainer's own account on real Subsurface Cloud, on
  a copy first, comparing fresh clones before and after.

## 11. Build order

Each is its own PR or small set, and each is safe to ship alone.

1. **Trip matching** in the snapshot. Useful on its own.
2. **Tables, canonical fields and the merge function,** with no caller.
3. **Editor saves only changed fields,** then the run (§5), questions (§6) and deletes
   (§7), behind a build-time flag until the hand test passes. Sites (§4) are in this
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
