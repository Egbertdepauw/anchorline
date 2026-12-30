import 'dart:io';
import 'dart:typed_data';

import 'package:ccrlogger/devices/fit/fit_inputs.dart';
import 'package:ccrlogger/ui/util/fit_picker.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:share_plus/share_plus.dart' show XFile;

/// A picked file at [uri]. Only a `file` URI has a local path.
final class _PickedFile extends PlatformFile {
  _PickedFile(this.name, this.uri);

  @override
  final String name;
  @override
  final Uri uri;

  @override
  XFile get xFile => throw UnimplementedError();
  @override
  int? lengthSync() => null;
  @override
  Future<int?> length() async => null;
  @override
  Future<Uint8List> readAsBytes() => throw UnimplementedError();
  @override
  Stream<Uint8List> readAsByteStream() => throw UnimplementedError();
}

void main() {
  // The shape file_picker throws on Android when every cache copy failed.
  final unknownPath =
      PlatformException(code: 'unknown_path', message: 'Failed to retrieve path.');

  test('on Android unknown_path says the phone is short of space', () {
    expect(fitPickFailureMessage(unknownPath, android: true),
        "Some files couldn't be copied for reading. This usually means the "
        'phone is short of free space.');
    // Elsewhere it is not a guess about space.
    expect(fitPickFailureMessage(unknownPath, android: false),
        "Couldn't open the files you picked.");
  });

  test('a result with a dropped file is partial; its other files are kept',
      () {
    final pick = fitPickFromFiles([
      _PickedFile('a.fit', Uri.file('/c/a.fit')),
      _PickedFile('b.fit', Uri.parse('content://docs/b.fit')),
    ]);
    expect(pick!.partial, isTrue);
    expect(pick.inputs.map((i) => i.path), ['/c/a.fit']);

    final whole = fitPickFromFiles([
      _PickedFile('a.fit', Uri.file('/c/a.fit')),
    ]);
    expect(whole!.partial, isFalse);
    // Every file lost its path: not a cancel, the screen says the copy failed.
    final none =
        fitPickFromFiles([_PickedFile('x', Uri.parse('content://docs/x'))]);
    expect(none!.inputs, isEmpty);
    expect(none.partial, isTrue);
    expect(fitPickFromFiles([]), isNull);
  });

  test('a confirmed ENOSPC keeps the exact free-space message', () {
    expect(
        fitPickFailureMessage(
            FileSystemException('write failed', '/c/a', const OSError('No space left on device', 28)),
            android: true,
            windows: false),
        'Not enough free space to read this file.');
    expect(
        fitPickFailureMessage(PlatformException(code: 'x', message: 'ENOSPC'),
            android: true),
        'Not enough free space to read this file.');
    expect(fitNoSpaceMessage(5 * 1024 * 1024),
        'Not enough free space to read this file. It needs about 5 MB.');
  });

  test('the space needed is an estimate: whole MB, KB rounded up', () {
    expect(fitSizeLabel(1), '1 KB');
    expect(fitSizeLabel(1025), '2 KB');
    expect(fitSizeLabel(12 * 1024 * 1024 + 300 * 1024), '12 MB');
    expect(fitSizeLabel(3 * 1024 * 1024 * 1024 ~/ 2), '1.5 GB');
  });

  test('errno 39 is no-space only on Windows (ENOTEMPTY on Linux)', () {
    final e = FileSystemException('x', '/c', const OSError('', 39));
    expect(isNoSpaceError(e, windows: false), isFalse);
    expect(isNoSpaceError(e, windows: true), isTrue);
    expect(isNoSpaceError(FileSystemException('x', '/c', const OSError('', 28)),
            windows: false),
        isTrue);
  });

  test('only the picked files inside the cache are deleted', () async {
    final deleted = <String>[];
    await deletePickedCopies(
      const [
        FitFileInput('/cache/file_picker/a.fit'),
        FitFileInput('/cache/file_picker/b.zip'),
        FitFileInput('/home/me/Downloads/c.fit'),
        FitFileInput('/cache/../home/d.fit'),
        FitFolderInput('/cache/file_picker'),
      ],
      [Directory('/cache')],
      delete: (path) async => deleted.add(path),
    );
    expect(deleted, ['/cache/file_picker/a.fit', '/cache/file_picker/b.zip']);
  });
}
