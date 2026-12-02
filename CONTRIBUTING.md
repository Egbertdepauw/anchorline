# Contributing to Anchorline

This is a small project — the workflow below is the bare minimum that gives
us traceability ("why was this changed?") and keeps `main` always shippable.

## TL;DR

1. **Open an issue first** for every bug / feature / chore. The issue is
   where the discussion lives; the code is just the resolution.
2. **Branch from `main`** with a descriptive name:
   `fix/123-jwt-expired-stall`, `feat/45-surface-gf-port`,
   `chore/12-bump-flutter`. Number = issue number.
3. **Write tests** for the change (TDD where possible — see ARCHITECTURE.md).
4. **Conventional Commits** for messages: `fix(sync): never hand …`,
   `feat(import): per-dive progress …`, `chore(version): 1.0.0+27 → +28`.
   **Sign off every commit** with `git commit -s` (see the licence
   section below).
5. **Open a PR** linked to the issue (`Closes #123`). Wait for green CI.
6. **Squash merge** so each issue lands as one clean commit on `main`.
7. **Delete the branch** after merge.

## Licence of your contribution

By contributing to Anchorline, you agree that your contribution is
licensed under the GNU General Public License, version 2
([`LICENSE`](LICENSE)). You also grant the additional permission for app
store distribution described in [`LICENSING.md`](LICENSING.md). That
permission lets the official app ship through the Apple App Store, the
Mac App Store and Google Play.

If your contribution includes code from another project, say so in the
pull request, keep that project's copyright and licence notices, and add
it to [`NOTICE.md`](NOTICE.md). Code from libdivecomputer (LGPL 2.1 or
later) and Subsurface (GPL version 2) is welcome on those terms.

### Code from libdivecomputer

Two kinds of libdivecomputer code are in this repository, and both keep
its licence, the LGPL version 2.1 or later:

- the Shearwater parser files listed in [`NOTICE.md`](NOTICE.md), which
  are translated from libdivecomputer into Dart, and
- the whole library, vendored in `packages/libdivecomputer/third_party/`
  and linked into the app, together with Anchorline's own C layer in
  `packages/libdivecomputer/native/`.

Anchorline ships them through the app stores because its source is open
and the library's maintainer has given his permission. Other authors keep
the copyright on their own code in the library (see
[`NOTICE.md`](NOTICE.md)). In that spirit these rules apply:

- **Changes stay open.** A change to one of these files stays public in
  this repository, under the same licence. Keep the copyright and licence
  header at the top of the file.
- **The vendored tree is "pinned commit + patches".** Never edit files in
  `packages/libdivecomputer/third_party/` by hand. A change goes in as a
  patch in `packages/libdivecomputer/patches/`, applied by
  `tool/update_upstream.sh`.
- **Improvements go back upstream.** If your change fixes or adds
  something that libdivecomputer lacks (a parsing bug, a new field, a
  firmware quirk), say so in the pull request. It will be shared with
  libdivecomputer's maintainer or mailing list, so every program that
  uses libdivecomputer benefits.
- **Every build carries every family.** If a library author asks for a
  family to be left out of the store builds, it goes on the leave-out list
  (`leave_out_families` in `pubspec.yaml`). Don't add a family to that list
  for any other reason.

The name "Anchorline" and its logo stay with the project; contributing
code doesn't change that. See [`LICENSING.md`](LICENSING.md).

### Sign your commits (Developer Certificate of Origin)

Every commit needs a `Signed-off-by` line. It certifies that you wrote the
change, or otherwise have the right to submit it under the licence above,
as set out in the Developer Certificate of Origin 1.1
(<https://developercertificate.org>). Add it with:

```
git commit -s
```

This adds a line like `Signed-off-by: Your Name <you@example.com>`. Use
your real name and an email address you can be reached at.

## Why this matters

The cost is ~2 minutes per change. The payoff:

- `git log` becomes a chronicle of *decisions*, not raw edits.
- Every commit on `main` ties to an issue with the *why*.
- `main` stays green so TestFlight / Play Internal cuts can happen any time.
- Bringing on a contributor doesn't require explaining the whole project to
  them — they can read the issues + commits.

## Workflow in detail

### 1. Issue first

Use the bug, feature or question template. Templates auto-suggest a title
prefix (`fix:` / `feat:` / `question:`) and the right label.

Categories:

- **`bug`** — something is wrong. Include a repro.
- **`enhancement`** — a new feature or improvement.
- **`chore`** — infrastructure, deps, version bumps.
- **`question`**: check the [user manual](https://anchorline.eu/manual)
  first, then use the question template with the question in the title.
  The repository has no GitHub Discussions.

### 2. Branch

```
git checkout main
git pull
git checkout -b fix/123-short-description
```

Branch name format: `<type>/<issue-number>-<kebab-case-summary>`.

Types match the commit prefix: `fix/`, `feat/`, `chore/`, `docs/`,
`refactor/`, `test/`.

### 3. Code

- Follow the rules in [`ARCHITECTURE.md`](ARCHITECTURE.md).
- Write a failing test first when fixing a bug — the test is what proves
  the fix, both now and against future regressions.
- Run `flutter analyze` and `flutter test` locally; both must pass before
  you push.
- Parser changes must keep every fixture in `test/fixtures/` passing.
- Write commit messages, code comments and documentation in English.

### 4. Commit

Conventional Commits style:

```
fix(sync): never hand PowerSync an expired JWT

`fetchCredentials` previously swallowed `refreshSession` failures and
returned the existing (often expired) session anyway, causing PowerSync
to hammer the server with PSYNC_S2103 …
```

The first line is what shows up in `git log --oneline`. Make it count.

Scope is the area of the code: `sync`, `ble`, `import`, `ui`, `subsurface`,
`analysis`, `deco`, `build`, etc.

### 5. Pull request

```
git push -u origin fix/123-short-description
gh pr create
```

The PR template prompts you for:
- A 1-3 bullet summary.
- The issue it closes (`Closes #123`).
- The test plan you actually ran.

### 6. Merge

- Squash merge (one commit on `main` per issue).
- Delete the branch (GitHub button or `git push origin :branch-name`).
- The issue auto-closes if you used `Closes #N` syntax.

### 7. Releases

Tag `main` when you cut a TestFlight / Play Internal build:

```
git tag -a v1.0.0+28 -m "v1.0.0+28: JWT fix, dive numbering, SurfGF, drain queue"
git push --tags
```

The build number in `pubspec.yaml` is the source of truth.

## Features start with a design spec

A feature of any size starts with a spec in `docs/superpowers/specs/`,
named by date (`2026-11-29-rebreathers-design.md`). Code waits until the
maintainer has approved it. The spec is where the hard questions get
settled: data model, sync, older builds, what can go wrong. Changing a
paragraph is cheaper than changing a migration.

### Who decides

- **Every spec has one owner**, normally the maintainer, who approves it.
  Anyone can propose changes; the owner decides what goes in.
- **"Approved" freezes the scope.** The status line at the top of the spec
  says so, with the date. After that, new ideas go into a follow-up issue,
  not into the spec being built. Without this, every review adds
  something and the spec never ships.

### How to propose a change to a spec

1. **Read the spec and its PR first.** Open questions are listed at the
   end of each spec, and the review comments on the PR often explain why
   something is the way it is.
2. **Comment on the spec's PR** for a question or a short remark. A
   comment on a specific line, under **Files changed**, is easiest to act
   on.
3. **Open a PR into the spec's branch, not into `main`,** for a change you
   want written in. For example, #322 targeted `docs/315-rebreathers-spec`,
   the branch of #316. That keeps your change reviewable on its own and
   keeps your name on it in git. The spec's PR then carries it to `main`.
4. **Keep it to one concern**, and say in the PR which sections you
   changed and why.

### What helps most

The most useful contributions to a spec come from your own diving and
your own equipment. Text is the easy part.

- **Real cases:** "I move one Petrel between two units", or "my NERD 2 and
  Petrel read the same cells".
- **Real data:** a log, a `.bin` file, or a MultiDeco plan that shows the
  case (see #321 for planner comparisons). Data becomes a test fixture, and
  a fixture outlives any discussion.
- **Answers to the open questions** about your own hardware, region or
  rules.

### After approval

The build follows in small PRs, one part of the spec at a time (for
example the data model, then one screen). Each PR points at the spec
section it implements. A PR that turns out to need a different design
goes back to the spec first.

## Using an AI agent

Many contributors work with Claude Code, Codex, Cursor or a similar tool,
and that is welcome. The project's rules for agents live in
[`ARCHITECTURE.md`](ARCHITECTURE.md). `CLAUDE.md` and `AGENTS.md` point
there, so most agents read the rules by themselves.

What we ask of you, the person:

- **You are the author.** You sign off the commit (`git commit -s`), so
  read what your agent wrote before you push, and be ready to explain it.
- **Your judgement, not your agent's.** The maintainer's side uses agents
  too. An agent's suggestion confirmed by another agent's review can still
  be wrong, with both sounding certain. What can't be generated is what
  you know from your dives and your equipment, so put that in the PR in
  your own words.
- **Say where facts come from.** "Checked on my XCCR", "from the
  Shearwater manual, page 12", or "my agent read this in the code at
  `equipment_dao.dart:515`". Unchecked claims are fine if they are marked
  as such.
- **Keep PRs small.** Agents make large changes cheap to write, not to
  review.

## Things to avoid

- **Pushing directly to `main`**. Even for a one-line fix — open a PR.
  Direct pushes break the "every change has an issue" invariant.
- **Long-lived feature branches**. If a branch lives more than a week,
  it's probably accumulated enough conflict + drift that rebasing hurts.
  Split into smaller PRs.
- **Mixing concerns in one PR**. "While I was in there I also fixed…" is
  how three-line PRs become three-day reviews. Open a separate issue.
- **Commit messages that describe the patch, not the change**. "Update
  foo.dart" is useless; "fix(sync): retry refresh on expired token" is
  what `git blame` should show three months later.

## CI

GitHub Actions runs on every PR (config in `.github/workflows/`). At
minimum, expect `flutter analyze` + `flutter test` to be green before a
PR can merge. Mac App Store / TestFlight builds remain manual — see
`docs/RELEASING.md` and the per-platform guides in `docs/`
(`*_DISTRIBUTION.md`, `TESTFLIGHT_QUICKSTART.md`) for the recipe.
