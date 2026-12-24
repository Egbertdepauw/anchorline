import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../../../data/db/dive_dao.dart';
import '../../../sync/attachments/attachment_signer.dart';
import '../../../sync/cloud/auth_service.dart';
import '../../../sync/cloud/sync_status_source.dart';
import '../../../sync/subsurface_git/bootstrap_importer.dart';
import '../../../sync/subsurface_git/credentials.dart';
import '../../../sync/subsurface_git/sync_orchestrator.dart';
import '../../components/setting_row.dart';
import '../../format/attachment_usage_format.dart';
import '../../widgets/subsurface_sync_section.dart';

/// Sync: your account, Subsurface Cloud, and the repair tools.
///
/// The repair actions (and their confirm dialogs and result sheets) live with
/// the screen, which owns the databases they work on; this tab only lists
/// them. [onReset] is null when there is no local database to reset, and the
/// row is then not shown.
class SyncTab extends StatelessWidget {
  const SyncTab({
    super.key,
    this.authService,
    this.syncStatusSource,
    this.subsurfaceOrchestrator,
    this.subsurfaceCredentials,
    this.diveDao,
    this.subsurfaceBootstrapImporter,
    required this.onReassign,
    required this.onPushStuck,
    this.onReset,
    this.onDeleteAccount,
    this.loadAttachmentUsage,
    this.countPendingUploads,
    this.countUnsyncedChanges,
    this.onRetryUnsyncedChanges,
  });

  final AuthService? authService;
  final SyncStatusSource? syncStatusSource;
  final SubsurfaceSyncOrchestrator? subsurfaceOrchestrator;
  final SubsurfaceCredentialsSource? subsurfaceCredentials;
  final DiveDao? diveDao;
  final SubsurfaceBootstrapImporter? subsurfaceBootstrapImporter;
  final VoidCallback onReassign;
  final VoidCallback onPushStuck;
  final VoidCallback? onReset;

  /// Null hides the Delete account row.
  final VoidCallback? onDeleteAccount;

  /// Fetches the account's attachment storage usage. Null hides the
  /// Attachments row.
  final Future<AttachmentUsage> Function()? loadAttachmentUsage;

  /// Counts the changes still waiting to upload, for the sign-out warning.
  /// Null skips the warning.
  final Future<int> Function()? countPendingUploads;

  /// Counts the signed-in account's changes the server refused. Null, or
  /// a count of 0, hides the retry row.
  final Future<int> Function()? countUnsyncedChanges;

  /// Retries those changes and shows the result; the row counts again once
  /// it completes.
  final Future<void> Function()? onRetryUnsyncedChanges;

  @override
  Widget build(BuildContext context) {
    final auth = authService;
    return ListView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      children: [
        if (auth != null)
          SettingsGroup(
            title: 'Anchorline account',
            children: [
              ListenableBuilder(
                listenable: auth,
                builder: (_, _) => auth.isSignedIn
                    ? Column(
                        children: [
                          _SignedInRow(
                            authService: auth,
                            syncStatusSource: syncStatusSource,
                            countPendingUploads: countPendingUploads,
                          ),
                          if (loadAttachmentUsage != null)
                            _AttachmentUsageRow(
                              // A direct switch to another account
                              // recreates the row, so it loads that
                              // account's usage.
                              key: ValueKey(
                                  ('attachments', auth.currentUser?.id)),
                              load: loadAttachmentUsage!,
                            ),
                          if (countUnsyncedChanges != null &&
                              onRetryUnsyncedChanges != null)
                            _UnsyncedChangesRow(
                              key: ValueKey(
                                  ('unsynced', auth.currentUser?.id)),
                              count: countUnsyncedChanges!,
                              onRetry: onRetryUnsyncedChanges!,
                            ),
                          if (onDeleteAccount != null)
                            SettingRow(
                              key: const ValueKey('settings-account-delete'),
                              title: 'Delete account',
                              helper: 'Deletes your account and all its data',
                              danger: true,
                              onTap: onDeleteAccount,
                            ),
                        ],
                      )
                    : _SignInRow(authService: auth),
              ),
            ],
          ),
        if (subsurfaceOrchestrator != null &&
            subsurfaceCredentials != null &&
            diveDao != null)
          SettingsGroup(
            title: 'Subsurface Cloud',
            children: [
              SubsurfaceSyncSection(
                showHeading: false,
                credentials: subsurfaceCredentials!,
                isPlatformSupported: subsurfaceOrchestrator!.isPlatformSupported,
                onSync: subsurfaceOrchestrator!.syncNow,
                lastSyncedAt: diveDao!.lastSubsurfaceUploadedAt,
                onBootstrapImport: subsurfaceBootstrapImporter == null
                    ? null
                    : () => subsurfaceBootstrapImporter!.import(),
              ),
            ],
          ),
        SettingsGroup(
          title: 'Repair',
          children: [
            SettingRow(
              key: const ValueKey('settings-repair-reassign'),
              title: 'Re-assign dives to this account',
              helper: 'For dives imported while signed out or under another account',
              onTap: onReassign,
            ),
            SettingRow(
              key: const ValueKey('settings-repair-push'),
              title: 'Push stuck uploads',
              helper: 'When "Syncing…" never finishes',
              onTap: onPushStuck,
            ),
            if (onReset != null)
              SettingRow(
                key: const ValueKey('settings-repair-reset'),
                title: 'Reset local data',
                helper: 'Wipes this device; cloud data stays and syncs back',
                danger: true,
                onTap: onReset,
              ),
          ],
        ),
      ],
    );
  }
}

class _SignInRow extends StatelessWidget {
  final AuthService authService;
  const _SignInRow({required this.authService});

  @override
  Widget build(BuildContext context) {
    return SettingRow(
      title: 'Sign in to enable cloud sync',
      helper: 'Optional. The app works fully offline.',
      onTap: () => _openAuthSheet(context, authService),
    );
  }
}

/// The Attachments row. Holds the usage future in State so it loads once
/// when the signed-in branch first builds (and again after a sign-out and
/// sign-in, which disposes and recreates it, or a switch to another
/// account, which changes its key), not on every rebuild.
class _AttachmentUsageRow extends StatefulWidget {
  final Future<AttachmentUsage> Function() load;
  const _AttachmentUsageRow({super.key, required this.load});

  @override
  State<_AttachmentUsageRow> createState() => _AttachmentUsageRowState();
}

class _AttachmentUsageRowState extends State<_AttachmentUsageRow> {
  late final Future<AttachmentUsage> _usage = widget.load();

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<AttachmentUsage>(
      future: _usage,
      builder: (_, snapshot) {
        final String text;
        if (snapshot.hasError) {
          text = 'Unavailable';
        } else if (snapshot.hasData) {
          text = formatUsageLine(snapshot.data!);
        } else {
          text = '…';
        }
        return SettingRow(
          key: const ValueKey('settings-account-attachments'),
          title: 'Attachments',
          helper: text,
        );
      },
    );
  }
}

/// "Retry changes that couldn't sync", shown only while the signed-in
/// account has some. Counts once per account (its key is the user id), and
/// again after each retry.
class _UnsyncedChangesRow extends StatefulWidget {
  final Future<int> Function() count;
  final Future<void> Function() onRetry;
  const _UnsyncedChangesRow({
    super.key,
    required this.count,
    required this.onRetry,
  });

  @override
  State<_UnsyncedChangesRow> createState() => _UnsyncedChangesRowState();
}

class _UnsyncedChangesRowState extends State<_UnsyncedChangesRow> {
  late Future<int> _count = widget.count();
  bool _busy = false;

  Future<void> _retry() async {
    setState(() => _busy = true);
    try {
      await widget.onRetry();
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _count = widget.count();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<int>(
      future: _count,
      builder: (_, snapshot) {
        final n = snapshot.data ?? 0;
        if (n <= 0) return const SizedBox.shrink();
        return SettingRow(
          key: const ValueKey('settings-account-unsynced'),
          title: "Retry changes that couldn't sync",
          helper: n == 1
              ? "1 change couldn't sync"
              : "$n changes couldn't sync",
          control: _busy
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : null,
          onTap: _busy ? null : _retry,
        );
      },
    );
  }
}

class _SignedInRow extends StatelessWidget {
  final AuthService authService;
  final SyncStatusSource? syncStatusSource;
  final Future<int> Function()? countPendingUploads;
  const _SignedInRow({
    required this.authService,
    this.syncStatusSource,
    this.countPendingUploads,
  });

  @override
  Widget build(BuildContext context) {
    final email = authService.currentUser?.email ?? '(unknown)';
    final source = syncStatusSource;
    Widget row(String status) => SettingRow(
          title: email,
          helper: status,
          control: TextButton(
            onPressed: () =>
                _confirmSignOut(context, authService, countPendingUploads),
            child: const Text('Sign out'),
          ),
        );
    if (source == null) return row('Last synced: never');
    return StreamBuilder<SyncStatusSnapshot>(
      stream: source.statusStream,
      initialData: source.currentStatus,
      builder: (_, snapshot) =>
          row(_formatSyncStatus(snapshot.data ?? source.currentStatus)),
    );
  }
}

String _formatSyncStatus(SyncStatusSnapshot s) {
  final state = _statusLabel(s);
  final last = s.lastSyncedAt;
  final line = last == null
      ? state
      : '$state  Last synced: ${_relativeTime(last, DateTime.now())}';
  if (!_isBlocked(s)) return line;
  return '$line\n$_blockedHelper';
}

const _blockedHelper =
    'The server refused a change. It uploads by itself once the server is fixed.';

bool _isBlocked(SyncStatusSnapshot s) => s.connected && s.uploadBlockedByServer;

String _statusLabel(SyncStatusSnapshot s) {
  if (!s.connected) return '🔴 Offline';
  if (s.uploadBlockedByServer) return '🔴 Upload blocked by the server';
  if (s.uploading || s.downloading) return '🟡 Syncing…';
  return '🟢 Synced';
}

/// Compact relative-time formatting suitable for a status row. Falls back
/// to an absolute date once we cross a day boundary.
String _relativeTime(DateTime when, DateTime now) {
  final diff = now.difference(when);
  if (diff.inSeconds < 45) return 'just now';
  if (diff.inMinutes < 1) return '${diff.inSeconds} sec ago';
  if (diff.inMinutes < 60) {
    final m = diff.inMinutes;
    return '$m min ago';
  }
  if (diff.inHours < 24) {
    final h = diff.inHours;
    return h == 1 ? '1 hour ago' : '$h hours ago';
  }
  return DateFormat.yMd().add_Hm().format(when);
}

Future<void> _openAuthSheet(BuildContext context, AuthService auth) {
  // Dialog (rather than modal bottom sheet) avoids a macOS Flutter focus
  // quirk that prevents text-field keyboard input inside a bottom sheet.
  return showDialog<void>(
    context: context,
    builder: (dialogCtx) => Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: _AuthSheet(authService: auth),
      ),
    ),
  );
}

Future<void> _confirmSignOut(
  BuildContext context,
  AuthService auth,
  Future<int> Function()? countPendingUploads,
) async {
  final messenger = ScaffoldMessenger.of(context);
  // Signing out keeps the upload queue. Changes in it upload only when this
  // account signs in again: the connector quarantines them for any other.
  final pending = countPendingUploads == null
      ? 0
      : await countPendingUploads().catchError((Object _) => 0);
  if (!context.mounted) return;
  const keeps = 'Your local dives stay on the device. Cloud sync will pause '
      'until you sign in again.';
  final message = pending == 0
      ? keeps
      : '$keeps\n\n'
          '${pending == 1 ? "1 change hasn't" : "$pending changes haven't"} '
          'uploaded yet. They upload when you sign in again with this '
          "account. If you sign in with another account first, they won't "
          'upload.';
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Sign out?'),
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(false),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(true),
          child: const Text('Sign out'),
        ),
      ],
    ),
  );
  if (confirmed != true) return;
  await auth.signOut();
  messenger.showSnackBar(const SnackBar(content: Text('Signed out')));
}

class _AuthSheet extends StatefulWidget {
  final AuthService authService;
  const _AuthSheet({required this.authService});

  @override
  State<_AuthSheet> createState() => _AuthSheetState();
}

class _AuthSheetState extends State<_AuthSheet> {
  final _emailCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  final _emailFocus = FocusNode();
  final _passwordFocus = FocusNode();
  final _codeCtrl = TextEditingController();
  final _codeFocus = FocusNode();
  bool _busy = false;
  String? _error;

  /// Set while the sheet asks for the code from the "Confirm signup" email.
  String? _pendingEmail;

  /// A non-error note on the code step, such as "New code sent".
  String? _info;

  @override
  void initState() {
    super.initState();
    // macOS Flutter has a known race where TextFields inside dialogs
    // don't establish keyboard focus on first paint. Forcing it after
    // the frame settles is the standard workaround.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _emailFocus.requestFocus();
    });
  }

  @override
  void dispose() {
    _emailCtrl.dispose();
    _passwordCtrl.dispose();
    _emailFocus.dispose();
    _passwordFocus.dispose();
    _codeCtrl.dispose();
    _codeFocus.dispose();
    super.dispose();
  }

  Future<void> _run(Future<AuthResult> Function() op) async {
    final email = _emailCtrl.text.trim();
    final password = _passwordCtrl.text;
    if (email.isEmpty || password.isEmpty) {
      setState(() => _error = 'Email and password are both required');
      return;
    }
    await _submit(op);
  }

  Future<void> _verify() async {
    final email = _pendingEmail!;
    final code = _codeCtrl.text.trim();
    if (code.isEmpty) {
      setState(() => _error = 'Enter the code from the email');
      return;
    }
    await _submit(() => widget.authService.verifyEmailCode(
          email: email,
          code: code,
          password: _passwordCtrl.text,
        ));
  }

  Future<void> _resend() async {
    final email = _pendingEmail!;
    setState(() {
      _busy = true;
      _error = null;
      _info = null;
    });
    final err = await widget.authService.resendEmailCode(email: email);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (err == null) {
        _info = 'New code sent to $email.';
      } else {
        _error = err;
      }
    });
  }

  void _backToForm() => setState(() {
        _pendingEmail = null;
        _error = null;
        _info = null;
      });

  Future<void> _submit(Future<AuthResult> Function() op) async {
    setState(() {
      _busy = true;
      _error = null;
      _info = null;
    });
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final res = await op();
    if (!mounted) return;
    setState(() => _busy = false);
    switch (res) {
      case AuthSuccess(:final user):
        navigator.pop();
        messenger.showSnackBar(
          SnackBar(content: Text('Signed in as ${user.email ?? user.id}')),
        );
      case AuthEmailConfirmationRequired(:final email):
        _codeCtrl.clear();
        setState(() => _pendingEmail = email);
        // Same macOS dialog focus workaround as the email field.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _codeFocus.requestFocus();
        });
      case AuthFailure(:final message):
        setState(() => _error = message);
        // The disabled field lost focus while busy; put the cursor back so
        // a mistyped code can be fixed straight away.
        if (_pendingEmail != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _codeFocus.requestFocus();
          });
        }
    }
  }

  Widget? _messages(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (_error != null) {
      return Text(_error!, style: TextStyle(color: scheme.error));
    }
    if (_info != null) return Text(_info!);
    return null;
  }

  Widget _busyOr(String label) => _busy
      ? const SizedBox(
          width: 18,
          height: 18,
          child: CircularProgressIndicator(strokeWidth: 2),
        )
      : Text(label);

  Widget _buildCodeStep(BuildContext context, String email) {
    final messages = _messages(context);
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Confirm your email',
              style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 16),
          Text('Enter the code from the newest email we sent to $email. '
              'No email after a few minutes? Check your spam folder, or '
              'press Resend code.'),
          const SizedBox(height: 16),
          TextField(
            key: const ValueKey('auth-code-field'),
            controller: _codeCtrl,
            focusNode: _codeFocus,
            keyboardType: TextInputType.number,
            autofillHints: const [AutofillHints.oneTimeCode],
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            decoration: const InputDecoration(labelText: 'Code'),
            enabled: !_busy,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) {
              if (!_busy) _verify();
            },
          ),
          if (messages != null) ...[
            const SizedBox(height: 8),
            messages,
          ],
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: _busy ? null : _resend,
                  child: const Text('Resend code'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton(
                  onPressed: _busy ? null : _verify,
                  child: _busyOr('Verify'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          TextButton(
            onPressed: _busy ? null : _backToForm,
            child: const Text('Back'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pending = _pendingEmail;
    if (pending != null) return _buildCodeStep(context, pending);
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('Cloud sync sign-in',
              style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 16),
          TextField(
            controller: _emailCtrl,
            focusNode: _emailFocus,
            keyboardType: TextInputType.emailAddress,
            autofillHints: const [AutofillHints.email],
            decoration: const InputDecoration(labelText: 'Email'),
            enabled: !_busy,
            textInputAction: TextInputAction.next,
            onSubmitted: (_) => _passwordFocus.requestFocus(),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _passwordCtrl,
            focusNode: _passwordFocus,
            obscureText: true,
            autofillHints: const [AutofillHints.password],
            decoration: const InputDecoration(labelText: 'Password'),
            enabled: !_busy,
            textInputAction: TextInputAction.done,
          ),
          if (_error != null) ...[
            const SizedBox(height: 8),
            Text(_error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: _busy
                      ? null
                      : () => _run(() => widget.authService.signUp(
                            email: _emailCtrl.text.trim(),
                            password: _passwordCtrl.text,
                          )),
                  child: const Text('Create account'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: FilledButton(
                  onPressed: _busy
                      ? null
                      : () => _run(() => widget.authService.signIn(
                            email: _emailCtrl.text.trim(),
                            password: _passwordCtrl.text,
                          )),
                  child: _busyOr('Sign in'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
