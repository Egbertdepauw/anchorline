# Subsurface folder names and one matching rule: Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Import and Push read every folder and file name Subsurface writes, and both decide "the same dive" by one rule, so a dive in a trip is never duplicated and can be filled in.

**Architecture:** A pure path parser in `subsurface_core` replaces the two copies of today's regex. A pure matcher next to it decides which remote dive a local dive is. The snapshot, the planner and the importer use both. No new fields sync.

**Tech Stack:** Dart, `packages/subsurface_core` (pure), the Flutter app's importer. No new dependency, no schema change.

**Spec:** `docs/superpowers/specs/2026-12-01-two-way-subsurface-sync-design.md`, section 8 and step 1 of section 11. Out of scope here: the merge, edit log, questions, deletes.

## Global Constraints

- `subsurface_core` stays pure: no Flutter, Drift, PowerSync or I/O (`purity_test.dart`).
- An existing Divecomputer file is never written; values Subsurface has are never replaced (#360). No force-push.
- Match tolerance: `kSameDiveWindowSeconds` = 60.
- Folder grammar, from Subsurface `save-git.cpp` / `load-git.cpp`: root `yyyy/mm[/trip]`; trip `dd-Name[~hex]`; dive `[[yyyy-]mm-]dd-Ddd-hh=mm=ss[~hex]`; dive file `Dive-<n>` or `Dive`; recordings `Divecomputer` or `Divecomputer-001` and on. The older `hh:mm:ss` is read too, never written.
- Don't run `dart format` on existing files. Everything in git is English. `git commit -s`, ending `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.
- Verify each task: `flutter analyze` clean, `flutter test`, `dart test` in `packages/subsurface_core`.
- Two PRs, both `Refs #361`: Tasks 1–3 on `fix/361-subsurface-folder-names`, Task 4 on `fix/361-import-trips`. #355 and #356 also edit `bootstrap_importer.dart`: merge them first, or rebase Task 4.

## Review Focus

1. A trip that crosses New Year: Subsurface then prefixes every dive in it with year and month. Dated right, matched. Task 1.
2. A date that doesn't exist (`02-30-…`): `DateTime.utc` would roll it into March and match another dive. Unknown instead. Task 1.
3. Two dives 40 s apart from one computer, both on the remote: an exact match wins over tolerance, and neither is ambiguous. Task 2.
4. A dive Subsurface re-saved without a number (`Dive`): the fill-in writes `Dive`, never a new `Dive-0` beside it. Task 3.
5. A user who deleted one of two local copies: the remaining copy must not silently stop being pushed; it is listed with its reason. Task 3.

## Files

- Create `packages/subsurface_core/lib/sync/subsurface_git/repo_layout.dart`: names to meaning, nothing else.
- Create `packages/subsurface_core/lib/sync/subsurface_git/remote_dive_matcher.dart`: which remote dive a local dive is.
- Modify `remote_snapshot.dart`, `sync_planner.dart`, `subsurface_core.dart` (exports); `lib/sync/subsurface_git/sync_orchestrator.dart`, `bootstrap_importer.dart`; `lib/ui/widgets/subsurface_sync_section.dart`.

---

### Task 1: Path parser

**Files:** Create `repo_layout.dart`; Test `packages/subsurface_core/test/sync/subsurface_git/repo_layout_test.dart`

**Interfaces — Produces:**
```dart
final class DiveFolderName {            // a dive folder that could be dated
  final List<String> segments;          // 3, or 4 inside a trip; exactly as on disk
  final int startTime;                  // epoch seconds, UTC
}
/// Null when [segments] is not a dive folder Subsurface would load.
DiveFolderName? parseDiveFolder(List<String> segments);
/// 'Dive-42' -> 42, 'Dive' -> 0, anything else -> null.
int? diveFileNumber(String name);
/// 'Divecomputer' -> 0, 'Divecomputer-001' -> 1, anything else -> null.
int? divecomputerIndex(String name);
```

- [ ] **Step 1: Failing tests.** A helper `at(path)` returns `parseDiveFolder(path.split('/'))?.startTime` as a UTC ISO string, or null.
```dart
expect(at('2026/04/19-Sun-15=18=45'), '2026-04-19T15:18:45.000Z');
expect(at('2026/04/19-Sun-15=18=45~1a2b3c4'), '2026-04-19T15:18:45.000Z');
expect(at('2026/04/19-Sun-15:18:45'), '2026-04-19T15:18:45.000Z');
expect(at('2026/04/18-Dahab/19-Sun-15=18=45'), '2026-04-19T15:18:45.000Z');
expect(at('2026/04/18-trip~1a2b3c4/05-01-Fri-08=00=00'), '2026-05-01T08:00:00.000Z');
// crosses New Year: every dive in the trip carries the year and month
expect(at('2025/12/30-Dahab/2025-12-31-Wed-09=00=00'), '2025-12-31T09:00:00.000Z');
expect(at('2025/12/30-Dahab/2026-01-01-Thu-09=00=00'), '2026-01-01T09:00:00.000Z');
for (final bad in ['2026/02/02-30-Mon-09=00=00', '2026/13/01-Thu-09=00=00',
  '2026/04/31-Fri-09=00=00', '2026/04/19-Sun-25=00=00', '2026/04/Dahab/19-Sun-15=18=45',
  '2026/04/18-Dahab/extra/19-Sun-15=18=45', '2026/04/18-Dahab', '01-Divesites/x/y',
  '2026/04/19-Sun-15=18=45/Pictures']) {
  expect(at(bad), isNull, reason: bad);
}
expect(['Dive-42', 'Dive-042', 'Dive', 'Dive-', 'Dive-x', 'Divecomputer'].map(diveFileNumber),
    [42, 42, 0, null, null, null]);
expect(['Divecomputer', 'Divecomputer-001', 'Divecomputer-x', 'Dive-1'].map(divecomputerIndex),
    [0, 1, null, null]);
```
Second 60 is accepted as Subsurface does (`…=60` rolls to the next minute). The weekday is not checked.
- [ ] **Step 2:** `dart test test/sync/subsurface_git/repo_layout_test.dart`: fails, file missing.
- [ ] **Step 3:** Implement. Validate the date by building the UTC date and comparing year, month and day back.
- [ ] **Step 4:** Same command: passes.
- [ ] **Step 5:** Commit `feat(subsurface): parse every folder name Subsurface writes (#361)`.

### Task 2: Matcher

**Files:** Create `remote_dive_matcher.dart`; Test `remote_dive_matcher_test.dart` beside Task 1's.

**Interfaces — Produces:**
```dart
final class RemoteRecording { final String? vendor; final int serial; }  // one Divecomputer file
final class LocalDiveKey {
  final String id; final String? vendor; final int serial; final int startTime;
  final bool deleted;
}
sealed class RemoteMatch {}
final class NoMatch extends RemoteMatch {}
final class Matched extends RemoteMatch { final int index; }       // into remotes
final class Ambiguous extends RemoteMatch {}
/// One result per local id. [remotes]: start time and every recording of each remote dive.
Map<String, RemoteMatch> matchRemoteDives({
  required List<LocalDiveKey> locals,
  required List<({int startTime, List<RemoteRecording> recordings})> remotes,
});
```
Rules: a recording fits when the local serial is one of its `subsurfaceSerialForms`. With equal start times that is enough, as on push today: a Subsurface copy can carry a vendor like `Perdix` for a Shearwater Perdix 2, so the vendor can't veto it. With start times 1 to `kSameDiveWindowSeconds` seconds apart it also needs both vendors to be equal or the local one null, a recording with a vendor, and a serial other than 0. A dive fits when any of its recordings does. Exact beats tolerance; two or more of the best kind is `Ambiguous`; two locals (deleted ones included) that match one remote are both `Ambiguous`. Move the constant `kSameDiveWindowSeconds` here and re-export it from `same_dive_matcher.dart`.

- [ ] **Step 1: Failing tests,** one per line, asserting the result's type and index:
  - `exact match`; `40 s apart matches`; `61 s apart does not`
  - `the second recording in a folder matches`
  - `two remotes 40 s apart, each with its exact local: both Matched to their own`
  - `two remotes within tolerance of one local: Ambiguous`
  - `two locals on one remote: both Ambiguous`; `the same with one deleted: both Ambiguous`
  - `one local exact and another within tolerance on the same remote: both Ambiguous` (NoMatch would push the second as a duplicate)
  - `serial 0 or no vendor, 1 s apart: NoMatch`
  - `decimal serial stored as hex reading matches` (vendor `Heinrichs Weikamp OSTC`, use the values in `brand_serial_test.dart`)
  - `different vendor, same serial, same second: Matched`; `the same 1 s apart: NoMatch`
- [ ] **Step 2:** Run: fails. **Step 3:** Implement; look up by serial form, not by comparing every pair (the scale test data has 8,000 dives). **Step 4:** Passes.
- [ ] **Step 5:** Commit `feat(subsurface): one rule for which remote dive a local dive is (#361)`.

### Task 3: Snapshot and planner

**Files:** Modify `remote_snapshot.dart`, `sync_planner.dart`, `sync_orchestrator.dart:_planAndPush`, `dao_subsurface_sync_data_source.dart`, `subsurface_sync_section.dart`; Test `remote_snapshot_test.dart`, `sync_planner_test.dart`, `bootstrap_push_match_test.dart`, `sync_orchestrator_test.dart`.

**Interfaces:**
- `ExistingRemoteDive` gains `String diveFileName` and `List<RemoteRecording> recordings`.
- `RemoteSnapshotData.remoteDives: List<ExistingRemoteDive>` replaces `existingDivesBySerialAndStart`; the planner's parameter likewise. Adapt the old tests mechanically: the map's values become the list.
- `SyncPlanner.plan(... List<LocalDiveKey> deletedDives = const [])`, filled by the orchestrator from soft-deleted rows.
- `AbortReason.ambiguousMatch`; text in the sync section: `more than one dive here or in Subsurface could be this one`. It counts as skipped.

- [ ] **Step 1: Failing tests.**
  - Snapshot: a dive in a trip, one with `~hex`, one named `Dive`, and one with `Divecomputer-001` and `-002` are all in `remoteDives`, with their real `folderSegments` and `diveFileName`.
  - Planner: `a dive in a trip gets its missing buddy filled in, in its own folder` (asserts the only written path is `2026/04/18-Dahab/19-Sun-15=18=45/Dive-705`); `…in a trip filed under another month` (path `2026/04/30-Dahab/05-01-Fri-08=00=00/Dive-706`), no new folder in either; `an unnumbered dive is written to Dive`; `Dive-042 is written to Dive-042` (replaces #360's decline); `a dive 40 s apart is filled in, not pushed as new`; `two local copies of one remote: nothing written, both ambiguousMatch`; `the same when one is deleted: the other is listed as ambiguousMatch`; `a new dive whose exact second is taken by an unreadable folder is declined`.
  - Unchanged and still passing: every #359 test, and the no-Divecomputer-write check over the fixtures.
  - Orchestrator, on a real bare remote: a first push, then the other clone moves the dive's folder into `2026/04/18-Dahab/` with `git mv`; a second push with a buddy added fills it in there, and the remote has exactly one `Dive-705`.
- [ ] **Step 2:** Run: the new ones fail. **Step 3:** Implement. Walk folders through `parseDiveFolder`. The new-dive guard keeps #360's path check and also declines when any remote dive folder has the same start time. Number new dives as today; `Dive` counts as 0.
- [ ] **Step 4:** All of `dart test` and `flutter test` pass. Break each rule once (drop the trip case, the recordings list, the ambiguity check, `diveFileName`) and see a test fail.
- [ ] **Step 5:** Update `docs/user/settings-sync.md` for the new skip reason. Commit `fix(subsurface): match dives in trips and unnumbered dives on push (#361)`. PR, with "not run against real Subsurface Cloud" unless it was.

### Task 4: Importer

**Files:** Modify `bootstrap_importer.dart` (`_enumerateDiveFolders`, `_parseDiveFolder`, the `alreadyStored` check); Test `bootstrap_importer_test.dart`.

**Interfaces — Consumes:** `parseDiveFolder`, `diveFileNumber`, `divecomputerIndex`, `matchRemoteDives`.

- [ ] **Step 1: Failing tests.** `a dive in a trip is imported`; `…in a trip under another month, with the right start time`; `a folder with ~hex is imported`; `an unnumbered dive is imported with dive number 0`; `an unnumbered dive imported twice is stored once`; `a dive stored from its second recording is not imported again`; `Pictures and unknown folders are passed over`. Existing importer tests pass unchanged, the deleted-copy ones included.
- [ ] **Step 2:** Run: fails. **Step 3:** Implement. Delete the importer's own regex and date parser. "Already stored" is: the id is stored, or the match over stored dives (deleted included) is `Matched` or `Ambiguous`, so it never imports what it isn't sure is new. A dive whose number was edited in Subsurface keeps being found by serial and time, since the number is part of a copy's id.
- [ ] **Step 4:** `flutter test`, `flutter analyze` pass.
- [ ] **Step 5:** Manual page line: dives in trips are imported. Commit `fix(import): import dives in Subsurface trips (#361)`. PR.

## After both

The maintainer tries, on their own Subsurface Cloud: move one dive into a trip, push a missing buddy to it, and run Import again. Expected: the buddy arrives in the trip folder, nothing is duplicated.
