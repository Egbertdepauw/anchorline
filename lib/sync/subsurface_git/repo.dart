/// In-process git wrapper for the user's Subsurface Cloud repo.
///
/// This is the only place in the codebase that imports `git2dart`. The
/// API is intentionally narrow — clone, pull, stage-all, commit, push —
/// because Phase D's orchestrator only needs that much, and keeping the
/// surface small means less code to refactor if we ever swap the
/// underlying library out.
///
/// **iOS is not supported.** `git2dart_binaries` does not ship iOS
/// dylibs (verified 2026-05-08, see `docs/subsurface_git_library.md`).
/// Constructing a [SubsurfaceRepo] on iOS is fine — the UI layer may
/// instantiate before checking [SubsurfaceRepo.isPlatformSupported] —
/// but every action method throws [PlatformNotSupportedException]. The
/// Settings screen surfaces this as a friendly "sync from a desktop"
/// message.
///
/// **Pull strategy is fast-forward only.** If the local branch and the
/// remote have diverged, [pull] throws [PullConflictException] and the
/// orchestrator decides what to do. The write sync's answer is
/// [SubsurfaceRepo.resetToRemote]: it throws its own local state away
/// and rebuilds it on top of the remote. Nothing here ever force-pushes.
///
/// **Auth is read fresh on every network op.** We don't cache the
/// `(email, password)` pair inside the repo instance — every clone /
/// pull / push pulls them from the [SubsurfaceCredentialsSource]. That
/// way a credential rotation in Settings is picked up immediately.
library;

import 'dart:io';
import 'dart:isolate';

import 'package:git2dart/git2dart.dart';
import 'package:git2dart_binaries/git2dart_binaries.dart' show LibGit2Error;

import 'credentials.dart';

/// Subsurface Cloud's git endpoint for European customers. The cloud
/// service runs three regions (eu / us / asia); the user's account is
/// `eu`. If we ever need other regions, add a per-account override
/// rather than rewriting [urlForEmail] — different users may resolve
/// to different regions.
const String _subsurfaceCloudHost = 'ssrf-cloud-eu.subsurface-divelog.org';

/// In-process wrapper around `git2dart` scoped to a single Subsurface
/// Cloud repository.
///
/// Constructing a repo binds it to a `[localDir]` and a `[remoteUrl]`;
/// state lives entirely in `localDir/.git`. The wrapper is safe to
/// construct cheaply (no network I/O happens until you call one of the
/// action methods).
class SubsurfaceRepo {
  /// Build a repo handle. Does not touch disk or the network.
  ///
  /// [localDir] is where the working tree lives (created on first
  /// [ensureCloned]). [remoteUrl] is typically [urlForEmail]; tests
  /// pass a `file://` URL pointing at a fixture bare repo.
  /// [credentials] is consulted on every network op. [authorName] /
  /// [authorEmail] stamp every commit; defaults make CCRLog commits
  /// visually distinct in `git log`.
  SubsurfaceRepo({
    required this.localDir,
    required this.remoteUrl,
    required SubsurfaceCredentialsSource credentials,
    this.authorName = 'CCRLog',
    this.authorEmail = 'noreply@ccrlogger.app',
  }) : _credentials = credentials;

  final Directory localDir;
  final String remoteUrl;
  final String authorName;
  final String authorEmail;
  final SubsurfaceCredentialsSource _credentials;

  /// True when this platform has an in-process libgit2. False on iOS;
  /// true on macOS / Linux / Windows / Android.
  ///
  /// Callers (Phase D orchestrator and Phase E Settings UI) check this
  /// before doing anything sync-related and present a friendly
  /// not-supported message instead of letting [PlatformNotSupportedException]
  /// surface to the user.
  static bool get isPlatformSupported => !Platform.isIOS;

  /// Construct the Subsurface Cloud HTTPS URL for the given account
  /// email. Subsurface routes the user's repo as
  /// `https://ssrf-cloud-eu.subsurface-divelog.org/git/<email>`. The
  /// email goes in verbatim (Subsurface accepts it unencoded — that's
  /// what their own desktop client does).
  static String urlForEmail(String email) =>
      'https://$_subsurfaceCloudHost/git/$email';

  /// The branch name HEAD currently points at — Subsurface uses one
  /// branch per user, named with the user's literal email
  /// (e.g. `egbert@despaankamer.nl`). This is read off the local
  /// repository's HEAD, so [ensureCloned] must have run.
  ///
  /// Throws a [GitException] if the repo isn't open or HEAD is unborn
  /// / detached in a way that has no shorthand.
  String get currentBranch {
    _ensurePlatform();
    final repo = _openExisting();
    try {
      return repo.head.shorthand;
    } on LibGit2Error catch (e) {
      throw GitException('cannot read HEAD: $e', cause: e);
    } finally {
      repo.free();
    }
  }

  /// Clone [remoteUrl] into [localDir] if no git repository is there
  /// yet. Idempotent: the second call is a fast no-op (it simply
  /// notices the existing `.git` directory and returns).
  ///
  /// Auth comes from [credentials]; throws [GitAuthException] if no
  /// credentials are stored, [PullConflictException] is not relevant
  /// here, and any other libgit2 failure surfaces as [GitException].
  Future<void> ensureCloned() async {
    _ensurePlatform();
    if (_isAlreadyCloned()) return;

    final creds = await _readCredentialsOrThrow();
    if (!localDir.existsSync()) {
      localDir.createSync(recursive: true);
    }

    // libgit2's clone blocks the calling thread on network + filesystem I/O
    // (seconds on a slow link). Run it on a background isolate so the UI
    // thread stays responsive — macOS's watchdog otherwise flags the freeze
    // as an app hang (issue #4). The isolate opens its own libgit2 handle
    // from the path; only sendable strings cross the boundary.
    final url = remoteUrl;
    final path = localDir.path;
    final email = creds.email;
    final password = creds.password;
    await Isolate.run(() => _cloneInIsolate(url, path, email, password));
  }

  /// Fetch from `origin` and fast-forward the current branch. Throws
  /// [PullConflictException] when the remote has diverged from local
  /// (i.e. needs a real merge). The write sync uses [resetToRemote]
  /// instead; this stays for the bootstrap import.
  ///
  /// Up-to-date is a no-op (no exception). Unborn-branch (freshly
  /// cloned but pre-branch state) is treated as fast-forward.
  Future<void> pull() async {
    _ensurePlatform();
    final creds = await _readCredentialsOrThrow();
    // fetch + fast-forward block on network + working-tree I/O — offload to a
    // background isolate so the UI stays responsive (issue #4). The isolate
    // opens its own repo handle from the path; PullConflictException /
    // GitException thrown inside it carry only strings, so they survive the
    // isolate boundary and the orchestrator can still catch them by type.
    final path = localDir.path;
    final email = creds.email;
    final password = creds.password;
    await Isolate.run(() => _pullInIsolate(path, email, password));
  }

  /// Fetch from `origin` and make the current branch, the index and the
  /// working tree match `origin/<branch>` exactly, like
  /// `git fetch && git reset --hard origin/<branch> && git clean -fdx`.
  /// Local commits that never reached the remote and files no commit
  /// tracks are discarded; the remote itself is only read.
  ///
  /// Only for a clone whose contents are derived from elsewhere, like the
  /// write clone the orchestrator rebuilds from the app database on every
  /// run (#336). Throws [GitException] when the remote has no such branch.
  Future<void> resetToRemote() async {
    _ensurePlatform();
    final creds = await _readCredentialsOrThrow();
    final path = localDir.path;
    final email = creds.email;
    final password = creds.password;
    await Isolate.run(() => _resetToRemoteInIsolate(path, email, password));
  }

  /// Stage every change in the working tree, including deletions.
  /// Mirrors `git add -A`. Does nothing else: the caller follows up
  /// with [commit] when ready.
  Future<void> stageAll() async {
    _ensurePlatform();
    final path = localDir.path;
    await Isolate.run(() => _stageAllInIsolate(path));
  }

  /// Build a commit from whatever is staged. Returns the new commit's
  /// hex SHA, or `null` if the index has nothing pending against HEAD
  /// (so we don't create empty commits — Subsurface treats an empty
  /// commit as a no-op anyway, but we'd rather not litter `git log`).
  ///
  /// The commit's author/committer are fixed at construction time
  /// ([authorName] / [authorEmail]).
  Future<String?> commit(String message) async {
    _ensurePlatform();
    final path = localDir.path;
    final name = authorName;
    final email = authorEmail;
    return Isolate.run(() => _commitInIsolate(path, message, name, email));
  }

  /// Push the current branch to `origin`. Auth is read fresh from
  /// [credentials]. On a non-fast-forward rejection by the server,
  /// [PullConflictException] is thrown so the orchestrator can pull,
  /// re-stage, and retry. On a 401 / bad password, [GitAuthException].
  Future<void> push() async {
    _ensurePlatform();
    final creds = await _readCredentialsOrThrow();
    final path = localDir.path;
    final email = creds.email;
    final password = creds.password;
    await Isolate.run(() => _pushInIsolate(path, email, password));
  }

  // ── internals ──────────────────────────────────────────────────────

  void _ensurePlatform() {
    if (!isPlatformSupported) {
      throw PlatformNotSupportedException(
        'in-process git is not available on iOS',
      );
    }
  }

  bool _isAlreadyCloned() {
    final dotGit = Directory('${localDir.path}/.git');
    return dotGit.existsSync();
  }

  Repository _openExisting() {
    try {
      return Repository.open(localDir.path);
    } on LibGit2Error catch (e) {
      throw GitException(
        'cannot open repository at ${localDir.path}: $e',
        cause: e,
      );
    }
  }

  Future<({String email, String password})> _readCredentialsOrThrow() async {
    final creds = await _credentials.read();
    if (creds == null) {
      throw GitAuthException('no Subsurface Cloud credentials saved');
    }
    return creds;
  }
}

// ── Isolate entry points ─────────────────────────────────────────────────
//
// These run the blocking libgit2 work (network + working-tree I/O) on a
// background isolate so the UI thread stays responsive (issue #4). git2dart
// handles can't cross an isolate boundary, so each entry point reopens the
// on-disk repo from [localPath] within the worker isolate. Every exception
// thrown here carries only strings (no `cause` object) so it stays sendable
// across the boundary while preserving its type — the orchestrator still
// catches [PullConflictException] / [GitAuthException] by `is`.

void _cloneInIsolate(
    String url, String localPath, String email, String password) {
  Repository? repo;
  try {
    repo = Repository.clone(
      url: url,
      localPath: localPath,
      callbacks: Callbacks(
        credentials: UserPass(username: email, password: password),
      ),
    );
  } on LibGit2Error catch (e) {
    throw _classifyNetworkError(e, 'clone failed');
  } finally {
    repo?.free();
  }
}

void _fetchOrigin(Repository repo, String email, String password) {
  Remote? remote;
  try {
    remote = Remote.lookup(repo: repo, name: 'origin');
    remote.fetch(
      callbacks: Callbacks(
        credentials: UserPass(username: email, password: password),
      ),
    );
  } on LibGit2Error catch (e) {
    throw _classifyNetworkError(e, 'fetch failed');
  } finally {
    remote?.free();
  }
}

/// The 40-character hex id of [oid].
///
/// Never use `Oid.sha` (#365). git2dart 0.5.4 declares `git_oid` with a
/// leading `type` byte that the bundled libgit2 1.9 doesn't have, so
/// `Oid.sha` reads the first id byte as the type: for an id starting
/// with 0x02 (the SHA-256 type) it returns the 40 hex characters plus
/// 24 NULs, which `Oid.fromSHA` then rejects. `git_oid_nfmt` sizes the
/// output by libgit2's own idea of the oid type, so it is right for
/// every id. Subsurface Cloud repos are SHA-1.
String _oidHex(Oid oid) => oid.toStrN(40);

/// SHA of `origin/<branchName>` as of the last fetch.
String _remoteTipSha(Repository repo, String branchName) {
  try {
    final remoteBranch = Branch.lookup(
      repo: repo,
      name: 'origin/$branchName',
      type: GitBranch.remote,
    );
    try {
      // Capture the SHA before freeing — the Oid shares memory with the
      // underlying git_reference and dangles after free().
      return _oidHex(remoteBranch.target);
    } finally {
      remoteBranch.free();
    }
  } on LibGit2Error catch (e) {
    throw GitException('no remote-tracking branch for $branchName: $e');
  }
}

void _pullInIsolate(String localPath, String email, String password) {
  final repo = _openRepo(localPath);
  try {
    // Step 1: fetch.
    Remote? remote;
    try {
      remote = Remote.lookup(repo: repo, name: 'origin');
      remote.fetch(
        callbacks: Callbacks(
          credentials: UserPass(username: email, password: password),
        ),
      );
    } on LibGit2Error catch (e) {
      throw _classifyNetworkError(e, 'fetch failed');
    } finally {
      remote?.free();
    }

    // Step 2: decide whether we can fast-forward to the fetched tip.
    final branchName = repo.head.shorthand;
    String theirSha;
    try {
      final remoteBranch = Branch.lookup(
        repo: repo,
        name: 'origin/$branchName',
        type: GitBranch.remote,
      );
      try {
        // Capture the SHA before freeing — the Oid shares memory with the
        // underlying git_reference and dangles after free().
        theirSha = _oidHex(remoteBranch.target);
      } finally {
        remoteBranch.free();
      }
    } on LibGit2Error catch (e) {
      throw MissingRemoteBranchException(
        'no remote-tracking branch for $branchName: $e',
      );
    }
    final theirHead = Oid.fromSHA(repo, theirSha);

    final analysis = Merge.analysis(repo: repo, theirHead: theirHead);
    if (analysis.result.contains(GitMergeAnalysis.upToDate)) {
      return;
    }
    if (analysis.result.contains(GitMergeAnalysis.fastForward) ||
        analysis.result.contains(GitMergeAnalysis.unborn)) {
      try {
        Reference.create(
          repo: repo,
          name: 'refs/heads/$branchName',
          target: theirHead,
          force: true,
        ).free();
        repo.setHead('refs/heads/$branchName');
        Checkout.head(repo: repo, strategy: {GitCheckout.force});
        return;
      } on LibGit2Error catch (e) {
        throw GitException('fast-forward failed: $e');
      }
    }
    // Normal divergence — the orchestrator decides what to do.
    throw PullConflictException(
      'remote diverged from local; analysis=${analysis.result}',
    );
  } finally {
    repo.free();
  }
}

void _resetToRemoteInIsolate(String localPath, String email, String password) {
  final repo = _openRepo(localPath);
  try {
    _fetchOrigin(repo, email, password);
    final String branchName;
    try {
      branchName = repo.head.shorthand;
    } on LibGit2Error catch (e) {
      throw GitException('cannot read HEAD: $e');
    }
    final theirHead = Oid.fromSHA(repo, _remoteTipSha(repo, branchName));
    try {
      // A hard reset moves the branch HEAD points at, so the local branch
      // ends up at origin's tip whether it was behind, ahead or diverged.
      repo.reset(oid: theirHead, resetType: GitReset.hard);
      // The hard reset leaves untracked files in place. The orchestrator
      // reads the whole working tree as the remote's content, so a file
      // left by a run that died before committing would pass for remote
      // data: remove those too.
      Checkout.head(
        repo: repo,
        strategy: {
          GitCheckout.force,
          GitCheckout.removeUntracked,
          GitCheckout.removeIgnored,
        },
      );
    } on LibGit2Error catch (e) {
      throw GitException('reset to origin/$branchName failed: $e');
    }
  } finally {
    repo.free();
  }
}

void _stageAllInIsolate(String localPath) {
  final repo = _openRepo(localPath);
  try {
    final index = repo.index;
    try {
      index.addAll(['*']);
      index.updateAll(['*']);
      index.write();
    } on LibGit2Error catch (e) {
      throw GitException('stageAll failed: $e');
    } finally {
      index.free();
    }
  } finally {
    repo.free();
  }
}

String? _commitInIsolate(
    String localPath, String message, String authorName, String authorEmail) {
  final repo = _openRepo(localPath);
  try {
    final index = repo.index;
    Signature? signature;
    try {
      final treeOid = index.writeTree();
      final tree = Tree.lookup(repo: repo, oid: treeOid);
      try {
        final isUnborn = repo.isEmpty || repo.isBranchUnborn;
        Commit? parent;
        if (!isUnborn) {
          parent = Commit.lookup(repo: repo, oid: repo.head.target);
          if (parent.tree.oid == tree.oid) {
            // Nothing changed — don't litter the log with empty commits.
            parent.free();
            return null;
          }
        }
        signature = Signature.create(name: authorName, email: authorEmail);
        final oid = Commit.create(
          repo: repo,
          updateRef: 'HEAD',
          author: signature,
          committer: signature,
          message: message,
          tree: tree,
          parents: [?parent],
        );
        parent?.free();
        return _oidHex(oid);
      } finally {
        tree.free();
      }
    } on LibGit2Error catch (e) {
      throw GitException('commit failed: $e');
    } finally {
      signature?.free();
      index.free();
    }
  } finally {
    repo.free();
  }
}

void _pushInIsolate(String localPath, String email, String password) {
  final repo = _openRepo(localPath);
  try {
    final branchName = repo.head.shorthand;
    final refspec = 'refs/heads/$branchName:refs/heads/$branchName';
    Remote? remote;
    String? rejection;
    try {
      remote = Remote.lookup(repo: repo, name: 'origin');
      remote.push(
        refspecs: [refspec],
        callbacks: Callbacks(
          credentials: UserPass(username: email, password: password),
          // libgit2 reports per-ref rejection here — message is empty on
          // accept, else the server's refusal text.
          pushUpdateReference: (refname, message) {
            if (message.isNotEmpty) rejection = message;
          },
        ),
      );
    } on LibGit2Error catch (e) {
      // libgit2 compares against the refs the server advertised and
      // refuses a non-fast-forward push itself, before the server sees
      // it. That is the same "someone pushed first" conflict as a server
      // rejection, so it must reach the orchestrator as one (#336).
      if (_isNonFastForwardRefusal(e.toString())) {
        throw PullConflictException('push rejected: $e');
      }
      throw _classifyNetworkError(e, 'push failed');
    } finally {
      remote?.free();
    }
    final r = rejection;
    if (r != null) {
      if (r.toLowerCase().contains('non-fast-forward') ||
          r.toLowerCase().contains('rejected')) {
        throw PullConflictException('push rejected: $r');
      }
      throw GitException('push rejected: $r');
    }
  } finally {
    repo.free();
  }
}

/// libgit2's wording for refusing a push that isn't a fast-forward: the
/// 1.x text first, older releases' second.
bool _isNonFastForwardRefusal(String message) {
  final msg = message.toLowerCase();
  return msg.contains('contains commits that are not present locally') ||
      msg.contains('non-fastforwardable') ||
      msg.contains('non-fast-forward');
}

Repository _openRepo(String localPath) {
  try {
    return Repository.open(localPath);
  } on LibGit2Error catch (e) {
    throw GitException('cannot open repository at $localPath: $e');
  }
}

/// String-only network-error classifier for the isolate entry points. The
/// returned exception must be sendable across the isolate boundary, so the
/// libgit2 error text is folded into the message rather than kept as `cause`.
GitException _classifyNetworkError(LibGit2Error e, String prefix) {
  final msg = e.toString().toLowerCase();
  if (msg.contains('authentication') ||
      msg.contains('401') ||
      msg.contains('unauthorized')) {
    return GitAuthException('$prefix: $e');
  }
  return GitException('$prefix: $e');
}

/// Base class for everything this wrapper throws. Carries a [message]
/// and an optional [cause] (the underlying `LibGit2Error` or other
/// exception, when applicable).
class GitException implements Exception {
  GitException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => 'GitException: $message';
}

/// Thrown when [SubsurfaceRepo.pull] cannot fast-forward (the local and
/// remote branches have diverged) or when [SubsurfaceRepo.push] is
/// rejected by the server with a non-fast-forward error. The
/// orchestrator's reaction in v1 is to overwrite local state from the
/// remote and retry.
class PullConflictException extends GitException {
  PullConflictException(super.message, {super.cause});

  @override
  String toString() => 'PullConflictException: $message';
}

/// Thrown by [SubsurfaceRepo.pull] when the clone has no remote-tracking
/// branch for the branch HEAD is on, e.g. after an interrupted clone. A
/// [GitException] subclass, so existing catches behave as before.
class MissingRemoteBranchException extends GitException {
  MissingRemoteBranchException(super.message, {super.cause});

  @override
  String toString() => 'MissingRemoteBranchException: $message';
}

/// Thrown when the credentials are missing, wrong, or the server
/// returns 401 / unauthorized. Settings UI should show a "check your
/// Subsurface Cloud password" prompt.
class GitAuthException extends GitException {
  GitAuthException(super.message, {super.cause});

  @override
  String toString() => 'GitAuthException: $message';
}

/// Thrown by every action method on platforms without an in-process
/// libgit2 (currently iOS). Construction itself is allowed —
/// [SubsurfaceRepo.isPlatformSupported] lets callers branch *before*
/// constructing if they prefer.
class PlatformNotSupportedException extends GitException {
  PlatformNotSupportedException(super.message, {super.cause});

  @override
  String toString() => 'PlatformNotSupportedException: $message';
}
