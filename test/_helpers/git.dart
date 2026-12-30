import 'dart:io';

/// Run a `git` subprocess in [cwd]. Throws on non-zero exit so
/// fixture-setup failures are loud.
ProcessResult runGit(String cwd, List<String> args) {
  final r = Process.runSync('git', args, workingDirectory: cwd);
  if (r.exitCode != 0) {
    // A killed git prints nothing, so only the exit code tells that apart
    // from a refusal (negative is the signal number on POSIX). A leftover
    // index.lock would point at a second git in the same directory.
    final locked = File('$cwd/.git/index.lock').existsSync() ||
        File('$cwd/index.lock').existsSync();
    throw StateError(
      'git ${args.join(' ')} in $cwd failed with exit code ${r.exitCode} '
      '(index.lock present: $locked)\n'
      'stderr: ${r.stderr}\n'
      'stdout: ${r.stdout}',
    );
  }
  return r;
}
