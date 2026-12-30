import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:powersync/powersync.dart' hide SyncStatus, Column;
import 'package:share_plus/share_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show Supabase;

import '../../data/app_data_folder.dart';
import '../../data/db/database.dart';
import '../../data/db/dive_dao.dart';
import '../../data/local_data_wiper.dart';
import '../../labels/label_print_service.dart';
import '../../sync/attachments/attachment_object_wiper.dart';
import '../../sync/attachments/attachment_signer.dart';
import '../../sync/cloud/account_deleter.dart';
import '../../sync/cloud/auth_service.dart';
import '../../shearwater/ble/ble_debug_logger.dart';
import '../../sync/cloud/cloud_data_wiper.dart';
import '../../sync/cloud/quarantine_retrier.dart';
import '../../sync/cloud/sync_repair_service.dart';
import '../../sync/cloud/sync_status_source.dart';
import '../../sync/subsurface_git/bootstrap_importer.dart';
import '../../sync/subsurface_git/credentials.dart';
import '../../sync/subsurface_git/sync_orchestrator.dart';
import '../dev/widgetbook_screen.dart';
import '../components/tab_top_bar.dart';
import '../notifiers/settings_notifier.dart';
import '../theme/app_themes.dart';
import 'settings/about_tab.dart';
import 'settings/general_tab.dart';
import 'settings/gas_tab.dart';
import 'settings/planning_tab.dart';
import 'settings/delete_account_flow.dart';
import 'settings/sync_tab.dart';

class SettingsScreen extends StatefulWidget {
  final SettingsNotifier notifier;
  final AuthService? authService;
  final SyncStatusSource? syncStatusSource;
  /// Optional — when both are provided, the Danger zone "Reset local data"
  /// tile is rendered. Tests typically omit them.
  final AppDatabase? db;
  final PowerSyncDatabase? powerSyncDb;
  /// Optional — wires the "also delete cloud data" checkbox in the reset
  /// dialog. Without it the checkbox is hidden and reset stays local-only.
  final CloudDataWiper? cloudDataWiper;

  /// Optional — when present, the Reset-Everything path also sweeps R2
  /// objects so the user's storage bill doesn't carry orphans after the
  /// cloud rows are gone. Best-effort; failures are logged.
  final AttachmentObjectWiper? attachmentObjectWiper;

  /// Optional — when all three of [subsurfaceOrchestrator],
  /// [subsurfaceCredentials], and [diveDao] are non-null, the
  /// "Subsurface sync" card is rendered. Tests omit them and the section
  /// is hidden, so existing settings-screen tests stay unchanged.
  final SubsurfaceSyncOrchestrator? subsurfaceOrchestrator;
  final SubsurfaceCredentialsSource? subsurfaceCredentials;
  final DiveDao? diveDao;

  /// Optional — when present (and the rest of the Subsurface trio is
  /// also wired), the section renders a second "Import from Subsurface"
  /// button that triggers a one-shot bootstrap import. The shell
  /// instantiates this alongside the orchestrator at app boot.
  final SubsurfaceBootstrapImporter? subsurfaceBootstrapImporter;

  /// Optional — when present, the "Label printer" section renders after
  /// "Gas analyzer". Tests omit it and the section is hidden, so existing
  /// settings-screen tests stay unchanged.
  final LabelPrintService? labelPrinting;

  /// Optional — when present and signed in, Settings → Sync shows the
  /// Delete account row. Tests omit it and the row is hidden.
  final AccountDeleter? accountDeleter;

  /// Fetches attachment storage usage for the Sync tab's Attachments row;
  /// null hides the row.
  final Future<AttachmentUsage> Function()? loadAttachmentUsage;

  /// Resends the changes the server refused; null hides the Sync tab's
  /// "Retry changes that couldn't sync" row.
  final QuarantineRetrier? quarantineRetrier;

  /// Whether to show the theme picker. Follows [kThemingEnabled], which is
  /// on in every build; kept as a parameter so tests can hide the section.
  final bool showThemePicker;

  /// The anchor in the top bar: back to the home screen.
  final VoidCallback onHome;

  const SettingsScreen({
    super.key,
    required this.notifier,
    required this.onHome,
    this.authService,
    this.syncStatusSource,
    this.db,
    this.powerSyncDb,
    this.cloudDataWiper,
    this.attachmentObjectWiper,
    this.subsurfaceOrchestrator,
    this.subsurfaceCredentials,
    this.diveDao,
    this.subsurfaceBootstrapImporter,
    this.labelPrinting,
    this.accountDeleter,
    this.loadAttachmentUsage,
    this.quarantineRetrier,
    this.showThemePicker = kThemingEnabled,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  @override
  void initState() {
    super.initState();
    widget.notifier.addListener(_onChanged);
  }

  @override
  void dispose() {
    widget.notifier.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() => setState(() {});

  @override
  Widget build(BuildContext context) {
    final canReset = widget.db != null && widget.powerSyncDb != null;
    return DefaultTabController(
      length: 5,
      child: Scaffold(
        appBar: TabTopBar(
          onHome: widget.onHome,
          tabs: const [
            _SettingsTab(key: ValueKey('settings-tab-general'), label: 'General'),
            _SettingsTab(
                key: ValueKey('settings-tab-planning'), label: 'Planning'),
            _SettingsTab(key: ValueKey('settings-tab-gas'), label: 'Gas'),
            _SettingsTab(key: ValueKey('settings-tab-sync'), label: 'Sync'),
            _SettingsTab(key: ValueKey('settings-tab-about'), label: 'About'),
          ],
        ),
        // Tap-outside-to-dismiss + drag-to-dismiss for the numeric
        // keyboard. Several settings rows (blender prices, temps, fill
        // pressure) open the number pad which has no Return key on iOS —
        // without this the diver gets trapped behind the keyboard.
        body: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: () => FocusScope.of(context).unfocus(),
          child: TabBarView(
            children: [
              GeneralTab(
                notifier: widget.notifier,
                showThemePicker: widget.showThemePicker,
              ),
              PlanningTab(notifier: widget.notifier),
              GasSettingsTab(
                notifier: widget.notifier,
                labelPrinting: widget.labelPrinting,
              ),
              SyncTab(
                authService: widget.authService,
                syncStatusSource: widget.syncStatusSource,
                subsurfaceOrchestrator: widget.subsurfaceOrchestrator,
                subsurfaceCredentials: widget.subsurfaceCredentials,
                diveDao: widget.diveDao,
                subsurfaceBootstrapImporter: widget.subsurfaceBootstrapImporter,
                onReassign: _forceStampOwnerId,
                onPushStuck: _drainQueueManually,
                onReset: canReset ? _confirmAndResetLocalData : null,
                loadAttachmentUsage: widget.loadAttachmentUsage,
                countPendingUploads: widget.powerSyncDb == null
                    ? null
                    : () async =>
                        (await widget.powerSyncDb!.getUploadQueueStats())
                            .count,
                countUnsyncedChanges: widget.quarantineRetrier?.countOwn,
                onRetryUnsyncedChanges: widget.quarantineRetrier == null
                    ? null
                    : _retryUnsyncedChanges,
                onDeleteAccount: widget.accountDeleter == null
                    ? null
                    : () => runDeleteAccountFlow(
                          context,
                          widget.accountDeleter!,
                        ),
              ),
              AboutTab(
                hasLicence: true,
                onShareBleLog: _shareBleDebugLog,
                onLongPressLogo: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const WidgetbookScreen()),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Null when this build has no PowerSync database.
  SyncRepairService? get _repairService {
    final psDb = widget.powerSyncDb;
    if (psDb == null) return null;
    return SyncRepairService(
      powerSyncDb: psDb,
      supabase: () => Supabase.instance.client,
      db: widget.db,
      syncStatus: widget.syncStatusSource,
    );
  }

  Future<void> _forceStampOwnerId() async {
    final repair = _repairService;
    final userId = widget.authService?.currentUser?.id;
    final messenger = ScaffoldMessenger.of(context);

    if (repair == null) {
      messenger.showSnackBar(const SnackBar(
        content: Text('PowerSync is not available on this build.'),
      ));
      return;
    }
    if (userId == null) {
      messenger.showSnackBar(const SnackBar(
        content: Text('Sign in first — there is no current user to stamp.'),
      ));
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Force-stamp owner_id?'),
        content: Text(
          'Rewrites owner_id on everything on this device that syncs '
          '(dives, plans, equipment, gas analyses and the rest) to the '
          'currently signed-in account ($userId).\n\n'
          'Rows with the wrong owner_id (or none) will then upload to '
          'the cloud on the next sync. This is a one-shot recovery for '
          'dives that were imported under a different (or no) account.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Stamp'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final report = (await repair.reassignTo(userId)).report;

    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Force-stamp diagnostic'),
        content: SingleChildScrollView(
          child: SelectableText(
            report,
            style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: report));
            },
            child: const Text('Copy'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> _drainQueueManually() async {
    final repair = _repairService;
    final userId = widget.authService?.currentUser?.id;
    final messenger = ScaffoldMessenger.of(context);

    if (repair == null) {
      messenger.showSnackBar(const SnackBar(
        content: Text('PowerSync is not available on this build.'),
      ));
      return;
    }
    if (userId == null) {
      messenger.showSnackBar(const SnackBar(
        content: Text('Sign in first — no Supabase session to push with.'),
      ));
      return;
    }

    final qSize = await repair.queueLength();
    if (qSize == 0) {
      messenger.showSnackBar(const SnackBar(
        content: Text('Queue is empty — nothing to drain.'),
      ));
      return;
    }
    if (!mounted) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Drain upload queue manually?'),
        content: Text(
          'Pushes $qSize queued CRUD operation(s) straight to Supabase, '
          'bypassing PowerSync\'s built-in upload pump. Successful ops are '
          'removed from ps_crud. Failed ops are left in place so you can '
          'inspect them afterwards.\n\n'
          'This is slow — one HTTP request per op. Keep the app open '
          'until it finishes; closing the app mid-drain leaves the rest '
          'in the queue and you can re-run this to continue.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text('Drain $qSize'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    messenger.showSnackBar(SnackBar(
      content: Text('Draining $qSize op(s) — this may take a while.'),
      duration: const Duration(seconds: 6),
    ));

    final result = await repair.pushQueue(keepGoing: () => mounted);

    if (!mounted) return;
    final remainingCount = await repair.queueLength();

    final report = StringBuffer()
      ..writeln('Drain complete.')
      ..writeln('')
      ..writeln('Pushed:      ${result.pushed}')
      ..writeln('Failed:      ${result.failed}')
      ..writeln('ps_crud now: $remainingCount');
    if (result.otherAccount > 0) {
      report
        ..writeln('')
        ..writeln('${result.otherAccount} changes belong to another account and were '
            'left in the queue.');
    }
    if (result.errors.isNotEmpty) {
      report.writeln('');
      report.writeln('Failure reasons:');
      final sorted = result.errors.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      for (final entry in sorted.take(5)) {
        final preview = entry.key.length > 200
            ? '${entry.key.substring(0, 200)}…'
            : entry.key;
        report.writeln('  ${entry.value}× $preview');
      }
    }

    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Drain queue result'),
        content: SingleChildScrollView(
          child: SelectableText(
            report.toString(),
            style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: report.toString()));
            },
            child: const Text('Copy'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> _retryUnsyncedChanges() async {
    final retrier = widget.quarantineRetrier;
    if (retrier == null) return;
    String text;
    try {
      text = formatQuarantineRetryResult(await retrier.retry());
    } catch (e, st) {
      debugPrint('Retry of unsynced changes failed: $e\n$st');
      text = 'Retry failed: $e';
    }
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text("Retry changes that couldn't sync"),
        content: SingleChildScrollView(
          child: SelectableText(
            text,
            style: const TextStyle(fontFamily: 'JetBrainsMono', fontSize: 12),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: text));
            },
            child: const Text('Copy'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> _shareBleDebugLog() async {
    final messenger = ScaffoldMessenger.of(context);
    // share_plus on iOS rejects a null/zero `sharePositionOrigin` (the share
    // sheet failed with a PlatformException on iPhone); anchor it to the
    // screen's bounds, as the other share buttons do.
    final box = context.findRenderObject() as RenderBox?;
    final origin =
        box != null ? box.localToGlobal(Offset.zero) & box.size : null;
    try {
      // Force-flush any buffered writes before exporting.
      await BleDebugLogger.instance.flush();
      final path = await BleDebugLogger.instance.filePath();
      final file = File(path);
      if (!file.existsSync() || (await file.length()) == 0) {
        messenger.showSnackBar(const SnackBar(
          content: Text(
              'No BLE log yet — trigger an import to populate it, then try again.'),
        ));
        return;
      }
      await SharePlus.instance.share(ShareParams(
        files: [XFile(path, name: 'anchorline-ble-debug.log')],
        subject: 'Anchorline BLE debug log',
        text:
            'Bluetooth import trace from Anchorline. No dive content — only '
            'protocol events and timings.',
        sharePositionOrigin: origin,
      ));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Share failed: $e')));
    }
  }

  Future<void> _confirmAndResetLocalData() async {
    final db = widget.db;
    final psDb = widget.powerSyncDb;
    if (db == null || psDb == null) return;

    final wiper = widget.cloudDataWiper;
    final canWipeCloud =
        wiper != null && (widget.authService?.isSignedIn ?? false);

    var alsoWipeCloud = false;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Reset data?'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Deletes every imported dive on this device and clears the '
                'local PowerSync cache.\n\n'
                'You will need to quit and reopen the app afterwards.',
              ),
              if (canWipeCloud) ...[
                const SizedBox(height: 12),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: alsoWipeCloud,
                  onChanged: (v) =>
                      setLocal(() => alsoWipeCloud = v ?? false),
                  title: const Text('Also delete cloud data'),
                  subtitle: const Text(
                      'Permanent. Wipes annotations, cylinders, cells, '
                      'scrubbers, dive computers and pressure mappings '
                      'from your account on every device.'),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            FilledButton.tonal(
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(ctx).colorScheme.errorContainer,
                foregroundColor: Theme.of(ctx).colorScheme.onErrorContainer,
              ),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: Text(alsoWipeCloud ? 'Reset everything' : 'Reset'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !mounted) return;

    final messenger = ScaffoldMessenger.of(context);
    try {
      // R2 objects first — once `wiper.wipeAllForCurrentUser()` deletes
      // the dive_attachments rows in Postgres, PowerSync replicates
      // those deletes down and the local cache loses the storage_keys
      // we'd need to delete the objects.
      if (alsoWipeCloud) {
        await widget.attachmentObjectWiper?.wipeAllForCurrentUser();
      }
      // Cloud rows next so logical-replication deletes propagate to
      // other devices before this device cuts itself off from sync.
      if (alsoWipeCloud && wiper != null) {
        await wiper.wipeAllForCurrentUser();
      }
      await LocalDataWiper(
        db: db,
        powerSyncDb: psDb,
        subsurfaceCloneRoot: Directory((await appDataPaths()).subsurfaceClone),
      ).wipe();
    } catch (e, st) {
      debugPrint('Reset data failed: $e\n$st');
      if (!mounted) return;
      messenger.showSnackBar(SnackBar(content: Text('Reset failed: $e')));
      return;
    }
    if (!mounted) return;
    messenger.showSnackBar(SnackBar(
      content: Text(alsoWipeCloud
          ? 'Local + cloud data cleared. Please quit and reopen the app.'
          : 'Local data cleared. Please quit and reopen the app.'),
      duration: const Duration(seconds: 8),
    ));
  }
}

/// A tab label that scales down rather than wrapping, so five of them fit
/// beside the anchor on a narrow phone.
class _SettingsTab extends StatelessWidget {
  const _SettingsTab({super.key, required this.label});

  final String label;

  @override
  Widget build(BuildContext context) => Tab(
        child: FittedBox(fit: BoxFit.scaleDown, child: Text(label)),
      );
}
