/// Anchorlineger Drift database definition.
library;

import 'package:drift/drift.dart';

import 'tables.dart';

part 'database.g.dart';

@DriftDatabase(
  tables: [
    Dives,
    DiveSamples,
    DiveRawBlobs,
    DiveAnnotations,
    DiveComputers,
    OxygenCells,
    ScrubberSessions,
    Cylinders,
    PressureMappings,
    DiveCylinders,
    DivePlans,
    DiveBailoutCarry,
    DiveImportMarks,
    ImportStates,
    DiveMergeLinks,
    SyncQuarantine,
    DiveDerivedStats,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.e);

  @override
  int get schemaVersion => 28;

  @override
  MigrationStrategy get migration => MigrationStrategy(
        onCreate: (m) async {
          await m.createAll();
        },
        onUpgrade: (m, from, to) async {
          if (from < 2) {
            await m.addColumn(oxygenCells, oxygenCells.label);
            await m.createTable(cylinders);
            await m.createTable(pressureMappings);
          }
          if (from < 3) {
            await m.createTable(diveCylinders);
          }
          if (from < 4) {
            await m.addColumn(dives, dives.configuredStackSeconds);
            await m.addColumn(dives, dives.stackRemainingAtStartSeconds);
            await m.addColumn(dives, dives.stackRemainingAtEndSeconds);
          }
          if (from < 5) {
            await m.addColumn(dives, dives.tanksJson);
          }
          if (from < 6) {
            await m.addColumn(diveSamples, diveSamples.tankPressuresBlob);
          }
          if (from < 7) {
            await m.addColumn(dives, dives.subsurfaceUploadedAt);
          }
          if (from < 8) {
            // Tables that existed at v1 always need the column added.
            await m.addColumn(diveAnnotations, diveAnnotations.ownerId);
            await m.addColumn(oxygenCells, oxygenCells.ownerId);
            await m.addColumn(scrubberSessions, scrubberSessions.ownerId);
            await m.addColumn(diveComputers, diveComputers.ownerId);
            // Tables created by earlier migration steps in this cascade
            // are already fresh-with-owner_id; only ALTER if they were
            // created before this run.
            if (from >= 2) {
              await m.addColumn(cylinders, cylinders.ownerId);
              await m.addColumn(pressureMappings, pressureMappings.ownerId);
            }
            if (from >= 3) {
              await m.addColumn(diveCylinders, diveCylinders.ownerId);
            }
          }
          if (from < 9) {
            await m.addColumn(dives, dives.deletedAt);
          }
          if (from < 10) {
            // New local-only raw-blob storage; live data is migrated by
            // DivesPowerSyncBackfiller on app startup.
            await m.createTable(diveRawBlobs);
          }
          if (from < 11) {
            // Per-cell sensor calibration factors persisted at import
            // time. JSON-encoded list of doubles; null for legacy rows
            // (callers fall back to the Petrel default 0.021).
            await m.addColumn(dives, dives.sensorCalibrationJson);
          }
          if (from < 12) {
            // Subsurface "Information" tab fields — env ratings, air/water
            // temps, weight-system entries. All nullable; existing rows
            // get NULL until the user (or a Subsurface re-import) fills
            // them in.
            await m.addColumn(diveAnnotations, diveAnnotations.visibility);
            await m.addColumn(diveAnnotations, diveAnnotations.wavesize);
            await m.addColumn(diveAnnotations, diveAnnotations.current);
            await m.addColumn(diveAnnotations, diveAnnotations.surge);
            await m.addColumn(diveAnnotations, diveAnnotations.chill);
            await m.addColumn(diveAnnotations, diveAnnotations.airTempC);
            await m.addColumn(diveAnnotations, diveAnnotations.waterTempC);
            await m.addColumn(diveAnnotations, diveAnnotations.weightsJson);
          }
          if (from < 13) {
            // Divemaster string — new per-annotation field exposing the
            // Subsurface "divemaster" line that we previously emitted as
            // empty. Nullable; existing rows get NULL.
            await m.addColumn(diveAnnotations, diveAnnotations.divemaster);
          }
          if (from < 14) {
            // User per-dive override of which deco algorithm to display.
            // Nullable TEXT ('zhl16c' or 'vpmb'); NULL = use default
            // (ZHL-16C). Existing rows get NULL.
            await m.addColumn(
                diveAnnotations, diveAnnotations.displayDecoAlgorithm);
          }
          if (from < 15) {
            // Cylinders become physical-only (volume + pressure). Per-dive
            // gas now lives in dive_bailout_carry. SQLite < 3.35 had no
            // ALTER DROP COLUMN; alterTable rebuilds the table.
            // Guard with a sqlite_master probe so partial test fixtures
            // that never created `cylinders` don't crash here — production
            // databases always have it by v8.
            final hasCylinders = await customSelect(
              "SELECT 1 FROM sqlite_master "
              "WHERE type = 'table' AND name = 'cylinders'",
            ).get();
            if (hasCylinders.isNotEmpty) {
              await m.alterTable(TableMigration(cylinders));
            }
            await m.createTable(diveBailoutCarry);
          }
          if (from < 16) {
            await m.createTable(divePlans);
            await customStatement(
              'CREATE UNIQUE INDEX IF NOT EXISTS idx_dive_plans_owner_draft '
              'ON dive_plans (owner_id) '
              'WHERE name IS NULL AND deleted_at IS NULL',
            );
            await customStatement(
              'CREATE INDEX IF NOT EXISTS idx_dive_plans_owner_updated '
              'ON dive_plans (owner_id, deleted_at, updated_at DESC)',
            );
          }
          if (from < 17) {
            await m.createTable(diveMergeLinks);
          }
          if (from < 18) {
            await m.createTable(syncQuarantine);
          }
          if (from < 19) {
            await m.createTable(diveDerivedStats);
          }
          if (from < 20) {
            // Guard with a sqlite_master probe so sparse test fixtures that
            // don't seed dive_annotations (e.g. v16→v17, v17→v18 tests)
            // don't crash when the table doesn't exist.
            final hasDiveAnnotations = await customSelect(
              "SELECT 1 FROM sqlite_master "
              "WHERE type = 'table' AND name = 'dive_annotations'",
            ).get();
            if (hasDiveAnnotations.isNotEmpty) {
              await m.addColumn(
                  diveAnnotations, diveAnnotations.userDiveNumber);
            }
          }
          if (from < 21) {
            // Same sqlite_master probe as v20: sparse test fixtures may lack
            // dives / dive_computers.
            Future<bool> has(String t) async => (await customSelect(
                  "SELECT 1 FROM sqlite_master "
                  "WHERE type = 'table' AND name = '$t'",
                ).get())
                    .isNotEmpty;
            if (await has('dives')) {
              await m.addColumn(dives, dives.dcVendor);
              await m.addColumn(dives, dives.dcProduct);
              await m.addColumn(dives, dives.dcFamily);
              await m.addColumn(dives, dives.dcModelCode);
              await m.addColumn(dives, dives.matchCandidatesJson);
            }
            if (await has('dive_computers')) {
              await m.addColumn(diveComputers, diveComputers.dcVendor);
              await m.addColumn(diveComputers, diveComputers.dcProduct);
              await m.addColumn(diveComputers, diveComputers.dcFamily);
              await m.addColumn(diveComputers, diveComputers.dcModelCode);
            }
            await m.createTable(diveImportMarks);
          }
          if (from < 22) {
            final hasDives = await customSelect(
              "SELECT 1 FROM sqlite_master "
              "WHERE type = 'table' AND name = 'dives'",
            ).get();
            if (hasDives.isNotEmpty) {
              await m.addColumn(dives, dives.dcFingerprint);
            }
          }
          if (from < 23) {
            // The deco-time definition changed (#302); cached values are stale.
            final hasStats = await customSelect(
              "SELECT 1 FROM sqlite_master "
              "WHERE type = 'table' AND name = 'dive_derived_stats'",
            ).get();
            if (hasStats.isNotEmpty) {
              await delete(diveDerivedStats).go();
            }
          }
          if (from < 24) {
            // A retried batch used to record the same op again (#343). Keep
            // the first record of each op, then enforce it.
            final hasQuarantine = await customSelect(
              "SELECT 1 FROM sqlite_master "
              "WHERE type = 'table' AND name = 'sync_quarantine'",
            ).get();
            if (hasQuarantine.isNotEmpty) {
              await customStatement(
                'DELETE FROM sync_quarantine WHERE id NOT IN '
                '(SELECT MIN(id) FROM sync_quarantine GROUP BY op_client_id)',
              );
              await customStatement(
                'CREATE UNIQUE INDEX IF NOT EXISTS idx_sync_quarantine_op '
                'ON sync_quarantine (op_client_id)',
              );
            }
          }
          if (from < 25) {
            // The retry (#343) needs to know whose op each entry is. Older
            // rows stay without one and are left for manual repair. The
            // column is probed, not the table: an upgrade from before v18
            // just created the table with it.
            final hasOwnerId = await customSelect(
              "SELECT 1 FROM pragma_table_info('sync_quarantine') "
              "WHERE name = 'owner_id'",
            ).get();
            final hasQuarantine = await customSelect(
              "SELECT 1 FROM sqlite_master "
              "WHERE type = 'table' AND name = 'sync_quarantine'",
            ).get();
            if (hasQuarantine.isNotEmpty && hasOwnerId.isEmpty) {
              await m.addColumn(syncQuarantine, syncQuarantine.ownerId);
            }
          }
          if (from < 26) {
            // dive_bailout_carry.origin (#404). Synced data lives in
            // PowerSync; this keeps the legacy Drift table in step.
            final hasTable = await customSelect(
              "SELECT 1 FROM sqlite_master "
              "WHERE type = 'table' AND name = 'dive_bailout_carry'",
            ).get();
            final hasOrigin = await customSelect(
              "SELECT 1 FROM pragma_table_info('dive_bailout_carry') "
              "WHERE name = 'origin'",
            ).get();
            if (hasTable.isNotEmpty && hasOrigin.isEmpty) {
              await m.addColumn(diveBailoutCarry, diveBailoutCarry.origin);
            }
          }
          if (from < 27) {
            // dive_annotations.overhead (#417). Synced data lives in
            // PowerSync; this keeps the legacy Drift table in step.
            final hasTable = await customSelect(
              "SELECT 1 FROM sqlite_master "
              "WHERE type = 'table' AND name = 'dive_annotations'",
            ).get();
            final hasOverhead = await customSelect(
              "SELECT 1 FROM pragma_table_info('dive_annotations') "
              "WHERE name = 'overhead'",
            ).get();
            if (hasTable.isNotEmpty && hasOverhead.isEmpty) {
              await m.addColumn(diveAnnotations, diveAnnotations.overhead);
            }
          }
          if (from < 28) {
            // scrubber_sessions.ended_date (#503). Synced data lives in
            // PowerSync; this keeps the legacy Drift table in step.
            final hasTable = await customSelect(
              "SELECT 1 FROM sqlite_master "
              "WHERE type = 'table' AND name = 'scrubber_sessions'",
            ).get();
            final hasEndedDate = await customSelect(
              "SELECT 1 FROM pragma_table_info('scrubber_sessions') "
              "WHERE name = 'ended_date'",
            ).get();
            if (hasTable.isNotEmpty && hasEndedDate.isEmpty) {
              await m.addColumn(scrubberSessions, scrubberSessions.endedDate);
            }
          }
        },
      );
}
