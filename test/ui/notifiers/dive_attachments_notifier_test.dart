import 'dart:async';
import 'dart:io';

import 'package:ccrlogger/data/db/dive_attachments_dao.dart';
import 'package:ccrlogger/data/models/dive_attachment.dart';
import 'package:ccrlogger/sync/attachments/attachment_purger.dart';
import 'package:ccrlogger/sync/attachments/attachment_signer.dart';
import 'package:ccrlogger/sync/attachments/attachment_uploader.dart';
import 'package:ccrlogger/sync/attachments/attachment_uploader_impl.dart';
import 'package:ccrlogger/ui/notifiers/dive_attachments_notifier.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:powersync/powersync.dart' hide SyncStatus;

import '../../_helpers/powersync_test_helper.dart';

class _FixedIdGenerator implements IdGenerator {
  final List<String> ids;
  int _i = 0;
  _FixedIdGenerator(this.ids);
  @override
  String next() {
    if (_i >= ids.length) {
      throw StateError('FixedIdGenerator ran out of ids');
    }
    return ids[_i++];
  }
}

typedef _UploadCall = ({
  String attachmentId,
  String diveId,
  String mimeType,
});

/// Records each [upload] / [retry] call and lets the test stub the
/// outcome. By default a successful upload calls
/// [DiveAttachmentsDao.markUploaded] with a canned key/checksum so the
/// row terminates in `uploaded`; failure stubs flip it to `failed`
/// and rethrow.
class _RecordingUploader implements AttachmentUploader {
  final DiveAttachmentsDao dao;
  final List<_UploadCall> uploads = [];
  final List<String> retries = [];
  final List<String> discards = [];

  /// Per-attachmentId override. If set, the function decides the
  /// outcome (call `markUploaded`/`markUploadFailed` itself or throw).
  /// If unset, [upload] succeeds with a canned storage_key.
  Future<void> Function(String attachmentId)? uploadStub;

  /// Override for [retry]. If unset, retries succeed by re-running
  /// the canned-success path.
  Future<void> Function(FileAttachment row)? retryStub;

  _RecordingUploader(this.dao);

  @override
  Future<void> upload({
    required String attachmentId,
    required String diveId,
    required File localFile,
    required String mimeType,
    void Function(double progress)? onProgress,
  }) async {
    uploads.add((
      attachmentId: attachmentId,
      diveId: diveId,
      mimeType: mimeType,
    ));
    final stub = uploadStub;
    if (stub != null) {
      await stub(attachmentId);
      return;
    }
    await dao.markUploaded(
      attachmentId,
      checksumSha256: 'cs-$attachmentId',
      storageKey: 'attachments/owner-1/$diveId/$attachmentId.bin',
    );
  }

  @override
  Future<void> retry(FileAttachment row) async {
    retries.add(row.id);
    final stub = retryStub;
    if (stub != null) {
      await stub(row);
      return;
    }
    await dao.markUploaded(
      row.id,
      checksumSha256: 'cs-${row.id}',
      storageKey: 'attachments/owner-1/${row.parentId}/${row.id}.bin',
    );
  }

  @override
  Future<void> discard(String attachmentId) async {
    discards.add(attachmentId);
  }
}

/// Records [purgeDeleted] calls and answers [hasPurgeable] with a fixed
/// value; the purge itself is covered by `attachment_purger_test.dart`.
class _FakePurger implements AttachmentPurger {
  bool purgeable;
  final List<Duration> purgeCalls = [];

  /// When set, [purgeDeleted] throws it (e.g. sync not caught up).
  Object? purgeError;

  _FakePurger({this.purgeable = true});

  @override
  Future<bool> hasPurgeable() async => purgeable;

  @override
  Future<int> purgeDeleted({Duration minAge = const Duration(hours: 24)}) async {
    purgeCalls.add(minAge);
    final e = purgeError;
    if (e != null) throw e;
    return 1;
  }
}

const _fullUsage = AttachmentUsage(
  usedBytes: 980000000,
  limitBytes: 1000000000,
  usedFiles: 412,
  limitFiles: 1000,
);

/// What [AttachmentUploaderImpl] does on a refusal from the signer: flip
/// the row to failed, then throw with the typed cause.
Future<void> Function(String) _refuseWith(
        DiveAttachmentsDao dao, Object cause) =>
    (id) async {
      await dao.markUploadFailed(id);
      throw UploadFailedException('signer failed', cause: cause);
    };

PickedAttachmentFile _picked({
  String name = 'log.pdf',
  String mime = 'application/pdf',
  int size = 1024,
}) {
  // The fake uploader never reads the bytes, so a non-existent path
  // is fine here — File is a path wrapper, not an open handle.
  return PickedAttachmentFile(
    file: File('/tmp/$name'),
    originalFilename: name,
    mimeType: mime,
    sizeBytes: size,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late PowerSyncDatabase db;
  late DiveAttachmentsDao dao;
  late _RecordingUploader uploader;

  setUp(() async {
    db = await openPowerSyncForTest();
    final session = FakeSessionSource()..setUserId('owner-1');
    dao = DiveAttachmentsDao(db, session);
    uploader = _RecordingUploader(dao);
  });

  test('load() populates list, sets loaded=true, notifies', () async {
    // Pre-seed two rows directly via the DAO.
    final now = DateTime.now();
    await dao.insertLink(LinkAttachment(
      id: 'l1',
      parentKind: DiveAttachmentParentKind.dive,
      parentId: 'd1',
      url: 'https://example.com/a',
      displayOrder: 0,
      createdAt: now,
      updatedAt: now,
    ));
    await dao.insertFile(FileAttachment(
      id: 'f1',
      parentKind: DiveAttachmentParentKind.dive,
      parentId: 'd1',
      storageKey: 'attachments/owner-1/d1/x.pdf',
      mimeType: 'application/pdf',
      displayOrder: 1,
      createdAt: now,
      updatedAt: now,
    ));

    final n = DiveAttachmentsNotifier(
      dao,
      uploader,
      idGenerator: _FixedIdGenerator(const []),
    );
    var notifyCount = 0;
    n.addListener(() => notifyCount++);

    expect(n.loaded, isFalse);
    await n.load('d1');

    expect(n.loaded, isTrue);
    expect(n.loading, isFalse);
    expect(n.error, isNull);
    expect(n.attachments.map((a) => a.id).toList(), ['l1', 'f1']);
    // load() notifies twice: once for the loading=true transition, once
    // when the fetch completes.
    expect(notifyCount, 2);
  });

  test('addLink inserts a link visible in attachments', () async {
    final n = DiveAttachmentsNotifier(
      dao,
      uploader,
      idGenerator: _FixedIdGenerator(['link-1']),
    );
    await n.load('d1');

    await n.addLink(
      url: 'https://wreck.example.com',
      title: 'Wreck report',
      description: 'PDF mirror',
    );

    expect(n.attachments, hasLength(1));
    final a = n.attachments.single;
    expect(a, isA<LinkAttachment>());
    final link = a as LinkAttachment;
    expect(link.id, 'link-1');
    expect(link.url, 'https://wreck.example.com');
    expect(link.title, 'Wreck report');
    expect(link.description, 'PDF mirror');
    expect(link.displayOrder, 0);
  });

  test(
      'addFile inserts pending row, kicks uploader, terminates uploaded after success',
      () async {
    final n = DiveAttachmentsNotifier(
      dao,
      uploader,
      idGenerator: _FixedIdGenerator(['file-1']),
    );
    await n.load('d1');

    await n.addFile(_picked(name: 'scan.pdf'));

    // The recording uploader's default stub flips the row to uploaded.
    expect(uploader.uploads, hasLength(1));
    expect(uploader.uploads.single.attachmentId, 'file-1');
    expect(uploader.uploads.single.diveId, 'd1');
    expect(uploader.uploads.single.mimeType, 'application/pdf');

    expect(n.attachments, hasLength(1));
    final a = n.attachments.single as FileAttachment;
    expect(a.id, 'file-1');
    expect(a.uploadState, UploadState.uploaded);
    expect(a.storageKey, 'attachments/owner-1/d1/file-1.bin');
    expect(a.checksumSha256, 'cs-file-1');
    expect(a.originalFilename, 'scan.pdf');
    expect(a.mimeType, 'application/pdf');
    expect(n.error, isNull);
  });

  test('addFile with a throwing uploader leaves the row in failed', () async {
    uploader.uploadStub = (id) async {
      await dao.markUploadFailed(id);
      throw StateError('network down');
    };

    final n = DiveAttachmentsNotifier(
      dao,
      uploader,
      idGenerator: _FixedIdGenerator(['file-1']),
    );
    await n.load('d1');

    await n.addFile(_picked());

    expect(n.attachments, hasLength(1));
    final a = n.attachments.single as FileAttachment;
    expect(a.uploadState, UploadState.failed);
    expect(a.uploadAttempts, 1);
    // The error is surfaced via the notifier's error accessor.
    expect(n.error, contains('network down'));
  });

  test('retryUpload re-runs uploader.retry on the row', () async {
    // Seed a failed file row directly.
    final now = DateTime.now();
    await dao.insertFile(FileAttachment(
      id: 'f1',
      parentKind: DiveAttachmentParentKind.dive,
      parentId: 'd1',
      storageKey: 'pending:f1',
      mimeType: 'image/jpeg',
      uploadState: UploadState.pending,
      createdAt: now,
      updatedAt: now,
    ));
    await dao.markUploadFailed('f1');

    final n = DiveAttachmentsNotifier(
      dao,
      uploader,
      idGenerator: _FixedIdGenerator(const []),
    );
    await n.load('d1');
    expect((n.attachments.single as FileAttachment).uploadState,
        UploadState.failed);

    await n.retryUpload('f1');

    expect(uploader.retries, ['f1']);
    expect((n.attachments.single as FileAttachment).uploadState,
        UploadState.uploaded);
  });

  test('softDelete removes from list, restore puts it back', () async {
    final n = DiveAttachmentsNotifier(
      dao,
      uploader,
      idGenerator: _FixedIdGenerator(['l1']),
    );
    await n.load('d1');
    await n.addLink(url: 'https://example.com');

    expect(n.attachments.map((a) => a.id), ['l1']);

    await n.softDelete('l1');
    expect(n.attachments, isEmpty);

    await n.restore('l1');
    expect(n.attachments.map((a) => a.id), ['l1']);
  });

  test('updateMetadata bumps title/description/url on a link', () async {
    final n = DiveAttachmentsNotifier(
      dao,
      uploader,
      idGenerator: _FixedIdGenerator(['l1']),
    );
    await n.load('d1');
    await n.addLink(url: 'https://old.example.com', title: 'Old');

    await n.updateMetadata(
      'l1',
      title: 'New',
      description: 'Now with words',
      url: 'https://new.example.com',
    );

    final link = n.attachments.single as LinkAttachment;
    expect(link.title, 'New');
    expect(link.description, 'Now with words');
    expect(link.url, 'https://new.example.com');
  });

  test('updateMetadata stores NULL for a cleared title and description',
      () async {
    final n = DiveAttachmentsNotifier(
      dao,
      uploader,
      idGenerator: _FixedIdGenerator(['l1']),
    );
    await n.load('d1');
    await n.addLink(
        url: 'https://example.com', title: 'Old', description: 'Words');
    final before = n.attachments.single;

    await n.updateMetadata('l1', title: '', description: '');

    final link = n.attachments.single as LinkAttachment;
    expect(link.title, isNull);
    expect(link.description, isNull);
    expect(link.url, 'https://example.com');
    expect(link.version, greaterThan(before.version));
    expect(link.updatedAt.isBefore(before.updatedAt), isFalse);
  });

  test('updateMetadata leaves fields that are not passed', () async {
    final n = DiveAttachmentsNotifier(
      dao,
      uploader,
      idGenerator: _FixedIdGenerator(['l1']),
    );
    await n.load('d1');
    await n.addLink(
        url: 'https://example.com', title: 'Old', description: 'Words');

    await n.updateMetadata('l1');

    final link = n.attachments.single as LinkAttachment;
    expect(link.title, 'Old');
    expect(link.description, 'Words');
    expect(link.url, 'https://example.com');
  });

  test('reorder rewrites display_order across rows', () async {
    final n = DiveAttachmentsNotifier(
      dao,
      uploader,
      idGenerator: _FixedIdGenerator(['l1', 'l2', 'l3']),
    );
    await n.load('d1');
    await n.addLink(url: 'https://a.example.com');
    await n.addLink(url: 'https://b.example.com');
    await n.addLink(url: 'https://c.example.com');

    // Note: addLink inserts in display_order increments of 1, but
    // the DAO sorts display_order ASC then created_at DESC. l1 at
    // displayOrder=0 sorts first, then l2 at 1, then l3 at 2.
    expect(n.attachments.map((a) => a.id), ['l1', 'l2', 'l3']);

    // Move l1 (index 0) to the end. With the onReorderItem API the
    // framework already adjusts newIndex for the removed row, so a
    // drag-to-end arrives as the post-removal index 2 (not the old
    // pre-removal ReorderableListView convention of 3).
    await n.reorder(0, 2);
    expect(n.attachments.map((a) => a.id), ['l2', 'l3', 'l1']);
    // display_order has been rewritten to match the new positions.
    for (var i = 0; i < n.attachments.length; i++) {
      expect(n.attachments[i].displayOrder, i);
    }

    // Move the last (l1) back to the front.
    await n.reorder(2, 0);
    expect(n.attachments.map((a) => a.id), ['l1', 'l2', 'l3']);
  });
  group('storage full', () {
    test('addFile + quota refusal soft-deletes the row, discards it and '
        'sets storageFull without a generic error', () async {
      uploader.uploadStub = _refuseWith(
          dao, const AttachmentQuotaExceededException(_fullUsage));
      final n = DiveAttachmentsNotifier(
        dao,
        uploader,
        idGenerator: _FixedIdGenerator(['file-1']),
        purger: _FakePurger(),
      );
      await n.load('d1');

      await n.addFile(_picked(size: 4200000));

      expect(n.attachments, isEmpty);
      expect((await dao.get('file-1'))!.deletedAt, isNotNull);
      expect(uploader.discards, ['file-1']);
      expect(n.storageFull, isNotNull);
      expect(n.storageFull!.usage.usedBytes, 980000000);
      expect(n.storageFull!.fileSizeBytes, 4200000);
      expect(n.storageFull!.canFreeSpace, isTrue);
      expect(n.error, isNull);
    });

    test('canFreeSpace is false when nothing is purgeable', () async {
      uploader.uploadStub = _refuseWith(
          dao, const AttachmentQuotaExceededException(_fullUsage));
      final n = DiveAttachmentsNotifier(
        dao,
        uploader,
        idGenerator: _FixedIdGenerator(['file-1']),
        purger: _FakePurger(purgeable: false),
      );
      await n.load('d1');

      await n.addFile(_picked());

      expect(n.storageFull!.canFreeSpace, isFalse);
    });

    test('canFreeSpace is false without a purger', () async {
      uploader.uploadStub = _refuseWith(
          dao, const AttachmentQuotaExceededException(_fullUsage));
      final n = DiveAttachmentsNotifier(
        dao,
        uploader,
        idGenerator: _FixedIdGenerator(['file-1']),
      );
      await n.load('d1');

      await n.addFile(_picked());

      expect(n.storageFull!.canFreeSpace, isFalse);
    });

    test('dismissStorageFull clears the state', () async {
      uploader.uploadStub = _refuseWith(
          dao, const AttachmentQuotaExceededException(_fullUsage));
      final n = DiveAttachmentsNotifier(
        dao,
        uploader,
        idGenerator: _FixedIdGenerator(['file-1']),
        purger: _FakePurger(),
      );
      await n.load('d1');
      await n.addFile(_picked());
      var notified = 0;
      n.addListener(() => notified++);

      n.dismissStorageFull();

      expect(n.storageFull, isNull);
      expect(notified, 1);
    });

    test('retryUpload + quota refusal keeps the row failed and labels it',
        () async {
      final now = DateTime.now();
      await dao.insertFile(FileAttachment(
        id: 'f1',
        parentKind: DiveAttachmentParentKind.dive,
        parentId: 'd1',
        storageKey: 'pending:f1',
        mimeType: 'image/jpeg',
        sizeBytes: 4200000,
        uploadState: UploadState.pending,
        createdAt: now,
        updatedAt: now,
      ));
      await dao.markUploadFailed('f1');
      var refuse = true;
      uploader.retryStub = (row) async {
        if (refuse) {
          await _refuseWith(
              dao, const AttachmentQuotaExceededException(_fullUsage))(row.id);
        }
        await dao.markUploaded(row.id,
            checksumSha256: 'cs', storageKey: 'attachments/owner-1/d1/f1');
      };
      final n = DiveAttachmentsNotifier(
        dao,
        uploader,
        idGenerator: _FixedIdGenerator(const []),
        purger: _FakePurger(),
      );
      await n.load('d1');

      await n.retryUpload('f1');

      final row = n.attachments.single as FileAttachment;
      expect(row.uploadState, UploadState.failed);
      expect(row.deletedAt, isNull);
      expect(uploader.discards, isEmpty);
      expect(n.storageFull, isNotNull);
      expect(n.storageFull!.fileSizeBytes, 4200000);
      expect(n.isStorageFull('f1'), isTrue);
      expect(n.error, isNull);

      // A later successful retry drops the label.
      n.dismissStorageFull();
      refuse = false;
      await n.retryUpload('f1');
      expect(n.isStorageFull('f1'), isFalse);
      expect((n.attachments.single as FileAttachment).uploadState,
          UploadState.uploaded);
    });

    test('deleting a storage-full row drops its label', () async {
      final now = DateTime.now();
      await dao.insertFile(FileAttachment(
        id: 'f1',
        parentKind: DiveAttachmentParentKind.dive,
        parentId: 'd1',
        storageKey: 'pending:f1',
        mimeType: 'image/jpeg',
        uploadState: UploadState.pending,
        createdAt: now,
        updatedAt: now,
      ));
      await dao.markUploadFailed('f1');
      uploader.retryStub = (row) => _refuseWith(
          dao, const AttachmentQuotaExceededException(_fullUsage))(row.id);
      final n = DiveAttachmentsNotifier(
        dao,
        uploader,
        idGenerator: _FixedIdGenerator(const []),
      );
      await n.load('d1');
      await n.retryUpload('f1');
      expect(n.isStorageFull('f1'), isTrue);

      await n.softDelete('f1');

      expect(n.isStorageFull('f1'), isFalse);
    });

    test('freeSpaceAndRetry purges once and re-adds once; a second refusal '
        'sets storageFull again without another retry', () async {
      uploader.uploadStub = _refuseWith(
          dao, const AttachmentQuotaExceededException(_fullUsage));
      final purger = _FakePurger();
      final n = DiveAttachmentsNotifier(
        dao,
        uploader,
        idGenerator: _FixedIdGenerator(['file-1', 'file-2']),
        purger: purger,
      );
      await n.load('d1');
      final picked = _picked(size: 4200000);
      await n.addFile(picked);
      final first = n.storageFull;
      expect(first, isNotNull);

      const stillFull = AttachmentUsage(
        usedBytes: 999000000,
        limitBytes: 1000000000,
        usedFiles: 411,
        limitFiles: 1000,
      );
      uploader.uploadStub =
          _refuseWith(dao, const AttachmentQuotaExceededException(stillFull));
      purger.purgeable = false;
      await n.freeSpaceAndRetry();

      expect(purger.purgeCalls, [Duration.zero]);
      expect(uploader.uploads.map((u) => u.attachmentId),
          ['file-1', 'file-2']);
      expect(n.storageFull, isNotNull);
      expect(identical(n.storageFull, first), isFalse);
      expect(n.storageFull!.usage.usedBytes, 999000000);
      expect(n.storageFull!.canFreeSpace, isFalse);
      expect(n.attachments, isEmpty);
      expect(uploader.discards, ['file-1', 'file-2']);

      // Nothing retries on its own after the second refusal.
      await pumpEventQueue();
      expect(uploader.uploads, hasLength(2));
      expect(purger.purgeCalls, hasLength(1));
    });

    test('freeSpaceAndRetry while sync is stale says so and does not retry',
        () async {
      uploader.uploadStub = _refuseWith(
          dao, const AttachmentQuotaExceededException(_fullUsage));
      final purger = _FakePurger()
        ..purgeError = const SyncNotCaughtUpException();
      final n = DiveAttachmentsNotifier(
        dao,
        uploader,
        idGenerator: _FixedIdGenerator(['file-1', 'file-2']),
        purger: purger,
      );
      await n.load('d1');
      await n.addFile(_picked());
      expect(n.storageFull, isNotNull);

      await n.freeSpaceAndRetry();

      expect(purger.purgeCalls, [Duration.zero]);
      // No second upload: it would only be refused again (dialog loop).
      expect(uploader.uploads, hasLength(1));
      expect(n.storageFull, isNull);
      expect(n.error, kFreeSpaceNeedsSyncMessage);
    });

    test('freeSpaceAndRetry that makes room uploads the file', () async {
      uploader.uploadStub = _refuseWith(
          dao, const AttachmentQuotaExceededException(_fullUsage));
      final purger = _FakePurger();
      final n = DiveAttachmentsNotifier(
        dao,
        uploader,
        idGenerator: _FixedIdGenerator(['file-1', 'file-2']),
        purger: purger,
      );
      await n.load('d1');
      await n.addFile(_picked(name: 'scan.pdf'));

      uploader.uploadStub = null;
      await n.freeSpaceAndRetry();

      expect(n.storageFull, isNull);
      final a = n.attachments.single as FileAttachment;
      expect(a.id, 'file-2');
      expect(a.uploadState, UploadState.uploaded);
      expect(a.originalFilename, 'scan.pdf');
    });

    test('freeSpaceAndRetry after a refused manual retry retries the row',
        () async {
      final now = DateTime.now();
      await dao.insertFile(FileAttachment(
        id: 'f1',
        parentKind: DiveAttachmentParentKind.dive,
        parentId: 'd1',
        storageKey: 'pending:f1',
        mimeType: 'image/jpeg',
        uploadState: UploadState.pending,
        createdAt: now,
        updatedAt: now,
      ));
      await dao.markUploadFailed('f1');
      uploader.retryStub = (row) => _refuseWith(
          dao, const AttachmentQuotaExceededException(_fullUsage))(row.id);
      final purger = _FakePurger();
      final n = DiveAttachmentsNotifier(
        dao,
        uploader,
        idGenerator: _FixedIdGenerator(const []),
        purger: purger,
      );
      await n.load('d1');
      await n.retryUpload('f1');

      uploader.retryStub = null;
      await n.freeSpaceAndRetry();

      expect(purger.purgeCalls, [Duration.zero]);
      expect(uploader.retries, ['f1', 'f1']);
      expect(uploader.uploads, isEmpty);
      expect(n.storageFull, isNull);
      expect(n.isStorageFull('f1'), isFalse);
      expect((n.attachments.single as FileAttachment).uploadState,
          UploadState.uploaded);
    });

    test('a later non-quota retry failure drops the Storage full label',
        () async {
      final now = DateTime.now();
      await dao.insertFile(FileAttachment(
        id: 'f1',
        parentKind: DiveAttachmentParentKind.dive,
        parentId: 'd1',
        storageKey: 'pending:f1',
        mimeType: 'image/jpeg',
        uploadState: UploadState.pending,
        createdAt: now,
        updatedAt: now,
      ));
      await dao.markUploadFailed('f1');
      uploader.retryStub = (row) => _refuseWith(
          dao, const AttachmentQuotaExceededException(_fullUsage))(row.id);
      final n = DiveAttachmentsNotifier(
        dao,
        uploader,
        idGenerator: _FixedIdGenerator(const []),
      );
      await n.load('d1');
      await n.retryUpload('f1');
      expect(n.isStorageFull('f1'), isTrue);
      n.dismissStorageFull();

      uploader.retryStub =
          (row) => _refuseWith(dao, Exception('network down'))(row.id);
      await n.retryUpload('f1');

      expect(n.isStorageFull('f1'), isFalse);
      expect(n.error, isNotNull);
      expect((n.attachments.single as FileAttachment).uploadState,
          UploadState.failed);
    });

    group('multi-file add', () {
      List<PickedAttachmentFile> threePicks() => [
            _picked(name: 'a.pdf'),
            _picked(name: 'b.pdf', size: 4200000),
            _picked(name: 'c.pdf'),
          ];

      /// Refuses uploads of the given ids for quota; the rest succeed.
      void refuseIds(Set<String> ids) {
        uploader.uploadStub = (id) async {
          if (ids.contains(id)) {
            await _refuseWith(
                dao, const AttachmentQuotaExceededException(_fullUsage))(id);
          }
          await dao.markUploaded(id,
              checksumSha256: 'cs-$id', storageKey: 'attachments/owner-1/$id');
        };
      }

      test('a refusal on the 2nd of 3 stops there and counts 1 more file',
          () async {
        refuseIds({'file-2'});
        final n = DiveAttachmentsNotifier(
          dao,
          uploader,
          idGenerator: _FixedIdGenerator(['file-1', 'file-2', 'file-3']),
          purger: _FakePurger(),
        );
        await n.load('d1');

        await n.addFiles(threePicks());

        expect(uploader.uploads.map((u) => u.attachmentId),
            ['file-1', 'file-2']);
        expect(n.storageFull, isNotNull);
        expect(n.storageFull!.fileSizeBytes, 4200000);
        expect(n.storageFull!.remainingFiles, 1);
        final names = n.attachments
            .map((a) => (a as FileAttachment).originalFilename)
            .toList();
        expect(names, ['a.pdf']);
      });

      test('Free space now re-adds the refused file and the rest, in order',
          () async {
        refuseIds({'file-2'});
        final n = DiveAttachmentsNotifier(
          dao,
          uploader,
          idGenerator:
              _FixedIdGenerator(['file-1', 'file-2', 'file-3', 'file-4']),
          purger: _FakePurger(),
        );
        await n.load('d1');
        await n.addFiles(threePicks());

        refuseIds(const {});
        await n.freeSpaceAndRetry();

        expect(n.storageFull, isNull);
        expect(uploader.uploads.map((u) => u.attachmentId),
            ['file-1', 'file-2', 'file-3', 'file-4']);
        final names = n.attachments
            .map((a) => (a as FileAttachment).originalFilename)
            .toList();
        expect(names, ['a.pdf', 'b.pdf', 'c.pdf']);
      });

      test('a second refusal mid-retry keeps the rest and sets one new '
          'storageFull', () async {
        // a.pdf is refused; after Free space now a.pdf fits but b.pdf is
        // refused again.
        refuseIds({'file-1'});
        final purger = _FakePurger();
        final n = DiveAttachmentsNotifier(
          dao,
          uploader,
          idGenerator: _FixedIdGenerator(
              ['file-1', 'file-2', 'file-3', 'file-4', 'file-5']),
          purger: purger,
        );
        await n.load('d1');
        await n.addFiles(threePicks());
        final first = n.storageFull;
        expect(first!.remainingFiles, 2);

        var states = 0;
        StorageFullState? last;
        n.addListener(() {
          final s = n.storageFull;
          if (s != null && !identical(s, last)) states++;
          last = s;
        });
        refuseIds({'file-3'});
        await n.freeSpaceAndRetry();

        expect(states, 1);
        expect(identical(n.storageFull, first), isFalse);
        expect(n.storageFull!.fileSizeBytes, 4200000);
        expect(n.storageFull!.remainingFiles, 1);
        expect(uploader.uploads.map((u) => u.attachmentId),
            ['file-1', 'file-2', 'file-3']);

        // Nothing goes on by itself.
        await pumpEventQueue();
        expect(uploader.uploads, hasLength(3));
        expect(purger.purgeCalls, hasLength(1));

        // Free space again adds b.pdf and the still-kept c.pdf.
        refuseIds(const {});
        await n.freeSpaceAndRetry();
        final names = n.attachments
            .map((a) => (a as FileAttachment).originalFilename)
            .toList();
        expect(names, ['a.pdf', 'b.pdf', 'c.pdf']);
      });

      test('OK drops the files that were not added', () async {
        refuseIds({'file-2'});
        final n = DiveAttachmentsNotifier(
          dao,
          uploader,
          idGenerator: _FixedIdGenerator(['file-1', 'file-2']),
          purger: _FakePurger(),
        );
        await n.load('d1');
        await n.addFiles(threePicks());

        n.dismissStorageFull();
        await n.freeSpaceAndRetry();

        expect(uploader.uploads, hasLength(2));
        expect(n.attachments, hasLength(1));
      });
    });

    group('after dispose', () {
      test('a quota refusal leaves the row failed, with no dialog state',
          () async {
        final gate = Completer<void>();
        uploader.uploadStub = (id) async {
          await gate.future;
          await _refuseWith(
              dao, const AttachmentQuotaExceededException(_fullUsage))(id);
        };
        final n = DiveAttachmentsNotifier(
          dao,
          uploader,
          idGenerator: _FixedIdGenerator(['file-1']),
          purger: _FakePurger(),
        );
        await n.load('d1');
        final adding = n.addFile(_picked());
        while (uploader.uploads.isEmpty) {
          await pumpEventQueue();
        }

        // The diver leaves the dive while the sign is in flight.
        n.dispose();
        gate.complete();
        await adding;

        final row = await dao.get('file-1') as FileAttachment;
        expect(row.uploadState, UploadState.failed);
        expect(row.deletedAt, isNull);
        expect(uploader.discards, isEmpty);
        expect(n.storageFull, isNull);
      });

      test('reload and late failures do not notify a disposed notifier',
          () async {
        final gate = Completer<void>();
        uploader.uploadStub = (id) async {
          await gate.future;
          await _refuseWith(dao, Exception('network down'))(id);
        };
        final n = DiveAttachmentsNotifier(
          dao,
          uploader,
          idGenerator: _FixedIdGenerator(['file-1']),
        );
        await n.load('d1');
        final adding = n.addFile(_picked());
        while (uploader.uploads.isEmpty) {
          await pumpEventQueue();
        }

        n.dispose();
        // A notify on a disposed ChangeNotifier throws in debug mode.
        await n.reload();
        gate.complete();
        await adding;
        n.dismissUploadsPaused();
      });
    });
  });

  group('uploads disabled', () {
    test('addFile → uploadsPaused, the row stays failed', () async {
      uploader.uploadStub =
          _refuseWith(dao, const AttachmentUploadsDisabledException());
      final n = DiveAttachmentsNotifier(
        dao,
        uploader,
        idGenerator: _FixedIdGenerator(['file-1', 'file-2']),
      );
      await n.load('d1');

      await n.addFile(_picked());

      expect(n.uploadsPaused, isTrue);
      final row = n.attachments.single as FileAttachment;
      expect(row.uploadState, UploadState.failed);
      expect(row.deletedAt, isNull);
      expect(uploader.discards, isEmpty);
      expect(n.storageFull, isNull);

      n.dismissUploadsPaused();
      expect(n.uploadsPaused, isFalse);
    });

    test('a later successful upload clears uploadsPaused', () async {
      uploader.uploadStub =
          _refuseWith(dao, const AttachmentUploadsDisabledException());
      final n = DiveAttachmentsNotifier(
        dao,
        uploader,
        idGenerator: _FixedIdGenerator(['file-1']),
      );
      await n.load('d1');
      await n.addFile(_picked());
      expect(n.uploadsPaused, isTrue);

      await n.retryUpload('file-1');

      expect(n.uploadsPaused, isFalse);
    });
  });
}
