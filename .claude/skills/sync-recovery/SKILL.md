---
name: sync-recovery
description: Recovery procedures for live sync incidents - PowerSync replication slot stalling Supabase Postgres, Reset Everything leaving rows, stale Subsurface bootstrap clone, owner_id NULL after importing while signed out, Subsurface Cloud branch corruption. Use when sync goes red, uploads fail with RLS errors, or imported/synced data looks wrong.
---

# Sync recovery procedures


These are the recovery paths for issues we've actually hit on the live deployment. Follow them in order — most are fast and safe, the last is destructive.

### PowerSync replication slot stalls Postgres

Symptom: app sync indicator goes red. Supabase dashboard shows Database/PostgREST/Storage all "Unhealthy". PowerSync's dashboard issues panel reports `connect ECONNREFUSED ...:5432`, `No replicated commit in more than NNNNNs`, `postgres query failed`. Restarting the project from the dashboard brings it back up still unhealthy.

What's happening: PowerSync's connection died at some point; its logical-replication slot keeps WAL pinned in Postgres; on the NANO compute tier the WAL partition fills up; Postgres stops accepting connections. A restart can't recover because the slot still pins WAL on startup.

Recovery (try in order):

1. **Drop the slot via SQL Editor / Management API SQL endpoint** while Postgres is still partially responsive:
   ```sql
   SELECT pg_terminate_backend(active_pid)
   FROM pg_replication_slots WHERE active_pid IS NOT NULL;
   SELECT pg_drop_replication_slot(slot_name) FROM pg_replication_slots;
   ```
2. If SQL paths all return `ECONNREFUSED`, the project is fully wedged. Best lever left: **`POST /v1/projects/{ref}/pause` then `POST /v1/projects/{ref}/restore` via the Management API** (the dashboard's pause button silently no-ops once Postgres is dead, but the API call sometimes still goes through).
3. If pause/restore also fails, **recreate the project from scratch** (`POST /v1/projects` with same org_slug + region). Apply migrations from `supabase/migrations/` (the bundle script in `/tmp/ccrl_fresh_setup.sql` is the consolidated form). Patch the new project ref + anon key into `lib/sync/cloud/cloud_config.dart` and `worker/wrangler.toml`. Repoint PowerSync's source-DB connection in PowerSync's dashboard. Redeploy worker (`cd worker && npx wrangler deploy`). User does a fresh import on the device.

Long-term mitigation: move `dive_samples` out of replication (it's the heaviest sync table by an order of magnitude — its WAL volume is what makes the NANO tier vulnerable), or upgrade tier so the WAL partition is bigger.

### "Reset Everything" doesn't fully clear local state

`Settings → Reset everything` calls `psDb.disconnectAndClear()` which is supposed to wipe the local PowerSync SQLite. **In practice it leaves rows behind** — confirmed 2026-05-10. Subsequent bootstrap-imports then dedup-skip those stale rows by `(dcSerial, startTime)` and never re-parse, so old broken data persists.

If a re-import doesn't fix the data, the cleanest workaround is to **delete the local PowerSync SQLite file directly**:
```bash
rm /Users/<you>/Library/Containers/com.example.ccrlogger/Data/Documents/powersync.db*
```
then restart the app and re-import. The wildcard catches `.db`, `.db-wal`, and `.db-shm`.

Long-term fix: rework `Settings → Reset everything` to also `rm` the SQLite file as a fallback, or file an upstream PowerSync bug.

### Bootstrap clone goes stale relative to user's main repo

CCRLog keeps an internal git clone of the Subsurface repo at `~/Library/Containers/com.example.ccrlogger/Data/Documents/subsurface_clone/<email>-bootstrap/`. Bootstrap-import reads from **this clone**, not from any external git checkout the user might also have.

If the user's Subsurface app re-uploaded older dives with newer DC recordings (e.g. switching primary DC), the cloud branch updates. The bootstrap fast-forwards its clone on every run, and deletes and re-clones it when the remote history was rewritten or the clone has no remote-tracking branch (#334). Builds up to 1.2.1+51 kept reading the old tree after a rewrite. A refreshed clone doesn't repair dives already imported: **the bootstrap skips a stored dive**, so it keeps what was parsed from the stale data, such as wrong PPO2/setpoint traces because the older Subsurface format uses sparse `dc_supplied_ppo2=` and frequent rounded `po2=` tokens, whereas the modern Petrel-3 format inverts that ratio.

Recovery, for a clone stuck on an older build or for dives already imported from stale data: delete the clone alongside the local DB:
```bash
rm -rf ~/Library/Containers/com.example.ccrlogger/Data/Documents/subsurface_clone
rm /Users/<you>/Library/Containers/com.example.ccrlogger/Data/Documents/powersync.db*
```
then restart and re-import — bootstrap will re-clone fresh.

### Dives imported before signing in

`dao.importDive()` stamps `owner_id` from the current Supabase session at write time. Rows imported while signed out (BLE or bootstrap) get `owner_id = NULL`, and PowerSync queues PUTs with no `owner_id`. Uploaded like that, RLS rejects every one (`new row violates row-level security policy for table "dives"`, SQLSTATE 42501). The connector retries 42501 rather than quarantining it, so the queue waits for the fix below.

`OwnerIdBackfiller` makes that fix on every sign-in (password, sign-up and email code). It stamps `owner_id` on ownerless rows in every synced table, `dives` and `dive_samples` included, and patches queued PUTs that lack one. No wipe or re-import is needed.

It claims only rows and queued PUTs **without** an owner. Signing out keeps the local data and the upload queue. If another account signs in next, `CcrloggerBackendConnector.replayCrud` quarantines the PUTs the previous account queued (cause `OtherAccountOpException`) instead of uploading them into the new account. The sign-out dialog warns when changes are still waiting. Settings → Sync → Repair → **Re-assign dives to this account** is the deliberate exception: it re-owns everything local to the signed-in account.

If uploads still fail with 42501 after sign-in, PowerSync's `uploadError` names the op (`CrudUploadException`). Check that the migration creating its table grants it to `authenticated` (see `supabase/README.md`). Don't run Re-assign just to read the error, because it also re-owns.

### Upload blocked by the server (42501)

**Symptom:** the Sync tab shows "Upload blocked by the server" with the line "The server refused a change. It uploads by itself once the server is fixed." Uploads stay queued.

**Cause:** since migration 0027 (per-owner row keys), a 42501 on a row the signed-in account owns means a server defect, not a data problem. The connector reports each blocked upload to Sentry once.

**Steps:**
1. Find the Sentry event and read its `sync.table`, `sync.op` and `sync.sqlstate` tags.
2. For that table, check the grants: `select has_table_privilege('authenticated', 'public.<t>', 'INSERT');`.
3. Check the table's RLS policy.
4. Check that its primary key is `(owner_id, id)`.

**Recovery:** the queue drains by itself once the server is fixed. Don't run Re-assign or Push stuck uploads for this.

### Subsurface-Cloud branch corruption from CCRLog write-direction sync

Historical incident (2026-05-08): an early version of the CCRLog → Subsurface git write-direction sync emitted samples in the older Subsurface format (sparse `dc_supplied_ppo2=`, frequent `po2=`) and force-pushed a commit titled "CCRLog sync — N dives" to Subsurface Cloud, **overwriting the user's authoritative recordings** for those dives. The user's main repo at `~/Dev/CCRLog/ss_git/...` retained the correct working-tree content because it hadn't fetched yet, but the cloud branch held the corrupt commit.

A safety hold in `sync_orchestrator.dart` kept the write direction off until both fixes below existed. Both are in now and the write sync is live, so they are invariants. **Never weaken either**:

1. The serializer emits `dc_supplied_ppo2=` per sample (the broken version emitted only `po2=` step values).
2. The planner (`sync_planner.dart`) **only adds**: new dives in free folders, and values Subsurface lacks. It never replaces or blanks a value Subsurface has and never writes an existing Divecomputer file; what it left alone is reported per dive (`AbortReason`). Builds up to 1.2.1+51 did overwrite and blank fields, and rewrote Divecomputer files with an "SP change" event (#359); the old values are in the git history on Subsurface Cloud.

If a user reports their Subsurface Cloud is corrupted again: have them force-push their main repo's HEAD over the cloud branch (`git push --force origin HEAD:<branch>`), reset Subsurface app's local cache (so it doesn't re-push the bad commit), then in CCRLog `rm -rf subsurface_clone` and re-bootstrap.
