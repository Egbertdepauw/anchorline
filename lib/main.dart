import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:powersync/powersync.dart';
import 'package:sentry_flutter/sentry_flutter.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'build_info.dart';
import 'data/app_data_folder.dart';
import 'data/db/database.dart';
import 'data/db/dive_dao.dart';
import 'data/db/equipment_dao.dart';
import 'data/import/fit_reparser.dart';
import 'data/import/import_problem_reporter.dart';
import 'data/import/shearwater_reparser.dart';
import 'data/import/sync_wait.dart';
import 'dev/fixture_seeder.dart';
import 'devices/fit/fit_file_source.dart';
import 'diagnostics/sentry_redaction.dart';
import 'sync/cloud/auth_service.dart';
import 'sync/cloud/ccrlogger_backend_connector.dart';
import 'sync/cloud/cloud_config.dart';
import 'sync/cloud/cloud_data_wiper.dart';
import 'sync/cloud/cloud_sync_coordinator.dart';
import 'sync/cloud/dives_powersync_migrator.dart';
import 'sync/cloud/drift_crud_quarantine.dart';
import 'sync/cloud/powersync_database.dart';
import 'sync/cloud/quarantine_retrier.dart';
import 'sync/cloud/sync_status_source.dart';
import 'sync/cloud/upload_permission_report.dart';
import 'sync/cloud/usage_tracker.dart';
import 'sync/subsurface_git/ssl_certs.dart';
import 'ui/app_shell.dart';
import 'ui/licences.dart';
import 'ui/notifiers/settings_notifier.dart';
import 'ui/theme/active_theme_builder.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  registerLicences();

  // Point libgit2 (Subsurface Cloud sync) at a CA bundle on the platforms
  // that need it — Android and macOS. Without it every HTTPS git operation
  // fails with "GIT_ERROR_SSL: the SSL certificate is invalid". Non-fatal:
  // a failure here breaks git sync, but must never block app launch.
  try {
    await configureGitSslCerts();
  } catch (e, st) {
    debugPrint('configureGitSslCerts failed: $e\n$st');
  }

  // Leftover work folders of FIT imports that never closed. Never awaited and
  // never fatal: it must not delay the first frame.
  unawaited(() async {
    try {
      await purgeStaleFitWorkDirs(await getTemporaryDirectory());
    } catch (_) {}
  }());

  await Supabase.initialize(
    url: CloudConfig.supabaseUrl,
    publishableKey: CloudConfig.supabaseAnonKey,
  );

  // Decides where the local files live and, on Windows and Linux, moves
  // them out of Documents on the first start after the update (#135). Must
  // run before either database opens.
  final appData = await appDataPaths();
  final dbFile = File(appData.driftDatabase);
  final db = AppDatabase(NativeDatabase(dbFile));

  // PowerSync owns dive metadata + samples, so the
  // seeder must run after both databases are open.
  final powerSyncDb = await openPowerSyncDatabase();

  // One-shot Drift → PowerSync migration for users upgrading from a build that
  // kept its dives in Drift. Idempotent — safe to run on every launch.
  final session = SupabaseAuthSessionSource(Supabase.instance.client);
  await DivesPowerSyncMigrator(db, powerSyncDb, session).migrate();

  // One-shot local GC: drop dive_bailout_carry rows orphaned by a dive that no
  // longer exists anywhere. Runs before sync connects (below), on the last
  // persisted checkpoint, so it can't race a download. Idempotent — 0 rows on
  // a clean DB. Non-fatal: a failure here must never block app launch.
  try {
    final purged =
        await EquipmentDao(db, powerSyncDb, session).purgeOrphanedBailoutCarry();
    if (purged > 0) {
      debugPrint('purgeOrphanedBailoutCarry: removed $purged orphan row(s)');
    }
  } catch (e, st) {
    debugPrint('purgeOrphanedBailoutCarry failed: $e\n$st');
  }

  // Skip seeding in release builds — beta and store users land on a
  // genuinely empty dive list and import their own dives via BLE or
  // Subsurface bootstrap. Debug / profile keeps the fixtures so the
  // dev loop stays fast.
  if (!kReleaseMode) {
    await seedFixtures(
      db,
      psDb: powerSyncDb,
      session: session,
    );
  }

  final settings = SettingsNotifier();
  await settings.load();

  final backfiller = OwnerIdBackfiller(db, powerSyncDb);
  final authService = AuthService(backfiller: backfiller);

  // Taken before sync can start, for the re-parse's wait for a first sync.
  final syncBaseline = SyncBaseline.capture(PowerSyncStatusSource(powerSyncDb));

  // Held for the app lifetime; tear-down happens at process exit. AppShell
  // calls forceReconnect() on lifecycle resume to recover from stale
  // WebSockets after Mac sleep / backgrounding.
  final quarantine = DriftCrudQuarantine(db);
  final connector = CcrloggerBackendConnector(
    Supabase.instance.client,
    quarantine: quarantine,
    onPermissionDenied: reportUploadPermissionDenied,
  );
  final cloudSyncCoordinator = CloudSyncCoordinator(
    database: powerSyncDb,
    connector: connector,
    authService: authService,
    backfill: backfiller.backfillIfNeeded,
  )..start();

  final usageTracker = UsageTracker(Supabase.instance.client);

  // After a reader update, re-parse stored dives from their local raw blobs
  // in the background. Started once Sentry is initialised (before that its
  // reports go nowhere), never awaited, and never throws.
  void startReparse() =>
      unawaited(
          _startReparse(db, powerSyncDb, session, authService, syncBaseline));

  final app = CCRLogApp(
    db: db,
    powerSyncDb: powerSyncDb,
    settings: settings,
    authService: authService,
    cloudSyncCoordinator: cloudSyncCoordinator,
    cloudDataWiper: CloudDataWiper(Supabase.instance.client),
    usageTracker: usageTracker,
    quarantineRetrier: QuarantineRetrier(
      quarantine: quarantine,
      connector: connector,
      powerSync: powerSyncDb,
      cloud: SupabaseCloudRowReader(Supabase.instance.client),
      currentUserId: () =>
          Supabase.instance.client.auth.currentSession?.user.id,
    ),
  );

  // Sentry crash + unhandled-exception reporting is gated on release
  // mode only — keeps dev iterations out of the beta error stream and
  // avoids eating into the free 5 k quota. The DSN below is the
  // production Anchorline project on Sentry; it's safe to commit
  // because Sentry DSNs are designed to be public (they're embedded
  // in every shipped client and required at runtime to ingest events).
  // To point a custom build at a different project, override via
  // `flutter build ... --dart-define=SENTRY_DSN=https://...@sentry.io/...`.
  // To disable reporting entirely for a build, override with an empty
  // string: `--dart-define=SENTRY_DSN=`.
  const sentryDsn = String.fromEnvironment(
    'SENTRY_DSN',
    defaultValue:
        'https://8c89ac86495e4bacb457c091591a16bd@o4508376376147968.ingest.de.sentry.io/4511415503487056',
  );
  if (kReleaseMode && sentryDsn.isNotEmpty) {
    await SentryFlutter.init(
      (options) {
        options.dsn = sentryDsn;
        // Crashes + unhandled exceptions only — no performance traces.
        // tracesSampleRate: 0 keeps overhead minimal and stays inside
        // the free-tier quota for a small beta cohort.
        options.tracesSampleRate = 0;
        // No debugPrint/print breadcrumbs. Sentry would attach the last 100
        // console lines to every event, and many of them interpolate raw
        // errors, ids and serials. Sentry gets no user data
        // (diagnostics/sentry_redaction.dart). It also leaves debugPrint
        // writing to the console, which the integration would replace.
        options.enablePrintBreadcrumbs = false;
        // CI builds report the channel as the environment and a release
        // name that carries the build number. Builds made without those
        // defines (hand-built store builds, until CI ships them) keep
        // Sentry's own defaults.
        final environment = BuildInfo.sentryEnvironment;
        if (environment != null) options.environment = environment;
        final release = BuildInfo.sentryRelease;
        if (release != null) options.release = release;
        // Drops the Supabase SDK's retry noise and takes the text out of
        // every error, uncaught ones included: an error's text can carry
        // serials, dive data or the user id.
        options.beforeSend = sentryBeforeSend;
      },
      appRunner: () {
        _reportAppDataMoveProblems(appData);
        runApp(app);
        startReparse();
      },
    );
  } else {
    runApp(app);
    startReparse();
  }
}

/// Starts the background re-parse. Errors are reported with `where: 'reparse'`
/// and swallowed; building the reparser itself is inside the same guard.
Future<void> _startReparse(AppDatabase db, PowerSyncDatabase powerSyncDb,
    SessionSource session, AuthService authService, SyncBaseline baseline) async {
  try {
    final dao = DiveDao(db, powerSyncDb, session);
    final waitUntilSynced = waitUntilSyncedFor(
      isSignedIn: () => authService.isSignedIn,
      status: PowerSyncStatusSource(powerSyncDb),
      baseline: baseline,
    );
    await ShearwaterReparser(
      diveDao: dao,
      drift: db,
      report: reportImportProblemToSentry,
      waitUntilSynced: waitUntilSynced,
    ).run();
    // After the Shearwater pass, whose sync wait it shares: once the first
    // sync has settled, the second wait returns at once.
    await FitReparser(
      diveDao: dao,
      drift: db,
      report: reportImportProblemToSentry,
      waitUntilSynced: waitUntilSynced,
    ).run();
  } catch (e, st) {
    // Type only: inside Sentry's zone a printed message becomes a breadcrumb,
    // and a database error's text carries SQL and parameters.
    debugPrint('reparse failed: ${e.runtimeType}');
    try {
      reportImportProblemToSentry(e, st, 'reparse');
    } catch (_) {}
  }
}

/// Tells Sentry when data could not leave Documents (locked, no access) or
/// sits in both folders, so stuck desktop installs don't go unnoticed. The
/// lines name items and OS error codes only, no paths.
void _reportAppDataMoveProblems(AppDataPaths appData) {
  final problems = appData.migration?.problems ?? const <String>[];
  if (problems.isEmpty) return;
  Sentry.captureMessage(
    'App data not fully moved out of Documents: ${problems.join('; ')}',
    level: SentryLevel.warning,
  );
}

class CCRLogApp extends StatelessWidget {
  final AppDatabase db;
  final PowerSyncDatabase powerSyncDb;
  final SettingsNotifier settings;
  final AuthService authService;
  final CloudSyncCoordinator cloudSyncCoordinator;
  final CloudDataWiper cloudDataWiper;
  final UsageTracker usageTracker;
  final QuarantineRetrier quarantineRetrier;

  const CCRLogApp({
    super.key,
    required this.db,
    required this.powerSyncDb,
    required this.settings,
    required this.authService,
    required this.cloudSyncCoordinator,
    required this.cloudDataWiper,
    required this.usageTracker,
    required this.quarantineRetrier,
  });

  @override
  Widget build(BuildContext context) {
    return ActiveThemeBuilder(
      settings: settings,
      child: AppShell(
        db: db,
        powerSyncDb: powerSyncDb,
        settingsNotifier: settings,
        authService: authService,
        cloudSyncCoordinator: cloudSyncCoordinator,
        cloudDataWiper: cloudDataWiper,
        usageTracker: usageTracker,
        quarantineRetrier: quarantineRetrier,
      ),
      builder: (context, theme, home) => MaterialApp(
        title: 'Anchorline',
        theme: theme,
        home: home,
        debugShowCheckedModeBanner: false,
      ),
    );
  }
}
