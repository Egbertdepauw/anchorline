import 'dart:io';

import 'package:test/test.dart';

/// Runs tool/update_upstream.sh against a tiny local upstream, to pin down
/// that patches are applied (and that a stale one fails) wherever the package
/// lives, including inside another git repository.
void main() {
  if (Platform.isWindows) {
    // A bash script that needs POSIX tools; Linux and macOS jobs cover it.
    test('update_upstream.sh', () {}, skip: 'bash script, not run on Windows');
    return;
  }
  late Directory tmp;
  late String commit;
  late String upstreamUrl;

  ProcessResult git(String dir, List<String> args) {
    final r = Process.runSync('git', [
      '-C',
      dir,
      '-c',
      'user.name=t',
      '-c',
      'user.email=t@example.com',
      ...args,
    ]);
    if (r.exitCode != 0) fail('git $args: ${r.stderr}');
    return r;
  }

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('libdc_script_test');
    final up = '${tmp.path}/upstream';
    for (final f in {
      'include/libdivecomputer/version.h.in':
          '#define DC_VERSION "@DC_VERSION@"\n'
          '#define DC_VERSION_MAJOR @DC_VERSION_MAJOR@\n'
          '#define DC_VERSION_MINOR @DC_VERSION_MINOR@\n'
          '#define DC_VERSION_MICRO @DC_VERSION_MICRO@\n',
      'src/a.c': 'int a;\n',
      'src/a.h': 'int a;\n',
      'src/libdivecomputer.symbols': 'a\n',
      'COPYING': 'c\n',
      'NEWS': 'news\n',
      'README': 'r\n',
      'configure.ac':
          'm4_define([dc_version_major],[1])\n'
          'm4_define([dc_version_minor],[2])\n'
          'm4_define([dc_version_micro],[3])\n'
          'm4_define([dc_version_suffix],[])\n',
      'contrib/android/Android.mk': 'x\n',
      'contrib/msvc/libdivecomputer.vcxproj': 'x\n',
    }.entries) {
      File('$up/${f.key}')
        ..createSync(recursive: true)
        ..writeAsStringSync(f.value);
    }
    git(up, ['init', '-q']);
    git(up, ['add', '.']);
    git(up, ['commit', '-q', '-m', 'init']);
    commit = (git(up, ['rev-parse', 'HEAD']).stdout as String).trim();
    upstreamUrl = 'file://$up';

    final pkg = '${tmp.path}/pkg';
    Directory('$pkg/patches').createSync(recursive: true);
    Directory('$pkg/tool').createSync();
    for (final s in ['update_upstream.sh', 'check_vendor.sh']) {
      File('tool/$s').copySync('$pkg/tool/$s');
    }
    File('$pkg/UPSTREAM').writeAsStringSync('commit $commit\npatches none\n');
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  ProcessResult run() => Process.runSync(
    'bash',
    ['${tmp.path}/pkg/tool/update_upstream.sh', commit],
    environment: {'LIBDC_UPSTREAM_URL': upstreamUrl},
  );

  /// Every entry in the package, hidden ones included, with file contents.
  Map<String, String> packageTree() {
    final pkg = '${tmp.path}/pkg';
    return {
      for (final e in Directory(pkg).listSync(recursive: true))
        e.path.substring(pkg.length + 1): e is File ? e.readAsStringSync() : '',
    };
  }

  /// Commits [change] to the upstream and points [commit] at it.
  void moveUpstream(void Function(String upstream) change) {
    final up = '${tmp.path}/upstream';
    change(up);
    git(up, ['add', '-A']);
    git(up, ['commit', '-q', '-m', 'next']);
    commit = (git(up, ['rev-parse', 'HEAD']).stdout as String).trim();
  }

  const patch =
      '--- a/NEWS\n+++ b/NEWS\n@@ -1 +1,2 @@\n news\n+patched\n';

  test('a listed patch is applied, rooted at the upstream repository', () {
    File('${tmp.path}/pkg/patches/0001-news.patch').writeAsStringSync(patch);
    File('${tmp.path}/pkg/UPSTREAM').writeAsStringSync(
      'commit $commit\npatch 0001-news.patch submitted\n',
    );
    final r = run();
    expect(r.exitCode, 0, reason: '${r.stderr}');
    expect(
      File('${tmp.path}/pkg/third_party/libdivecomputer/NEWS')
          .readAsStringSync(),
      'news\npatched\n',
    );
    expect(
      File('${tmp.path}/pkg/native/include/libdivecomputer/version.h')
          .readAsStringSync(),
      contains('#define DC_VERSION "1.2.3"'),
    );
  });

  test('a patch that no longer applies fails with the documented message', () {
    File('${tmp.path}/pkg/patches/0001-news.patch').writeAsStringSync(
      patch.replaceFirst(' news\n', ' other\n'),
    );
    File('${tmp.path}/pkg/UPSTREAM').writeAsStringSync(
      'commit $commit\npatch 0001-news.patch submitted\n',
    );
    final r = run();
    expect(r.exitCode, 1);
    expect(
      r.stderr,
      contains(
        'patch 0001-news.patch no longer applies: if upstream merged it, '
        'delete it in this PR',
      ),
    );
  });

  test('a patch without an UPSTREAM line is refused', () {
    File('${tmp.path}/pkg/patches/0001-news.patch').writeAsStringSync(patch);
    final r = run();
    expect(r.exitCode, 1);
    expect(r.stderr, contains('has no'));
  });

  group('a failed update leaves the package as it was', () {
    late Map<String, String> before;

    void expectUntouchedFailure() {
      expect(run().exitCode, isNot(0));
      expect(packageTree(), before);
    }

    setUp(() {
      final r = run();
      expect(r.exitCode, 0, reason: '${r.stderr}');
      before = packageTree();
      expect(before, contains('third_party/libdivecomputer/src/a.c'));
    });

    test('when the commit cannot be fetched', () {
      commit = '0' * 40;
      expectUntouchedFailure();
    });

    test('when a patch no longer applies', () {
      File('${tmp.path}/pkg/patches/0001-news.patch').writeAsStringSync(
        patch.replaceFirst(' news\n', ' other\n'),
      );
      File('${tmp.path}/pkg/UPSTREAM').writeAsStringSync(
        'patch 0001-news.patch submitted\n',
        mode: FileMode.append,
      );
      before = packageTree();
      expectUntouchedFailure();
    });

    test('when upstream no longer has a file that is vendored', () {
      moveUpstream((up) => File('$up/NEWS').deleteSync());
      expectUntouchedFailure();
    });

    test('when the version cannot be read from configure.ac', () {
      moveUpstream((up) => File('$up/configure.ac').writeAsStringSync('x\n'));
      expectUntouchedFailure();
    });

    test('when version.h has a placeholder the script does not know', () {
      moveUpstream(
        (up) => File('$up/include/libdivecomputer/version.h.in')
            .writeAsStringSync('#define DC_NEW @DC_NEW@\n'),
      );
      expectUntouchedFailure();
    });
  });

  test('an update removes files that upstream removed', () {
    expect(run().exitCode, 0);
    moveUpstream((up) {
      File('$up/src/a.c').renameSync('$up/src/b.c');
    });
    final r = run();
    expect(r.exitCode, 0, reason: '${r.stderr}');
    final tree = packageTree();
    expect(tree, contains('third_party/libdivecomputer/src/b.c'));
    expect(tree, isNot(contains('third_party/libdivecomputer/src/a.c')));
    expect(tree.keys.where((k) => k.contains('.vendor')), isEmpty);
  });
}
