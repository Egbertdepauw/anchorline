import 'dart:async';

import 'package:ccrlogger/data/models/dive_attachment.dart';
import 'package:ccrlogger/sync/attachments/attachment_uploader.dart';
import 'package:ccrlogger/ui/notifiers/dive_attachments_notifier.dart';
import 'package:flutter/foundation.dart';

/// Records every call. It lists [initial] and behaves as loaded for dive 'd1'.
/// Implements only the public API the widgets consume, so their behaviour is
/// testable without a real DAO.
class FakeDiveAttachmentsNotifier extends ChangeNotifier
    implements DiveAttachmentsNotifier {
  final List<DiveAttachment> _attachments;
  bool _loading = false;
  String? _error;
  String? _diveId = 'd1';

  final List<({String url, String? title, String? description})> addLinkCalls =
      [];
  final List<PickedAttachmentFile> addFileCalls = [];
  final List<List<PickedAttachmentFile>> addFilesCalls = [];
  final List<String> softDeleteCalls = [];
  final List<String> restoreCalls = [];
  final List<String> retryCalls = [];
  final List<({String id, String? title, String? description, String? url})>
      updateCalls = [];

  /// While set, [addLink] and [updateMetadata] wait for it after recording.
  Completer<void>? gate;
  int reloadCalls = 0;

  FakeDiveAttachmentsNotifier({List<DiveAttachment>? initial})
      : _attachments = initial ?? const [];

  @override
  List<DiveAttachment> get attachments => List.unmodifiable(_attachments);
  @override
  bool get loading => _loading;
  @override
  String? get error => _error;
  @override
  bool get loaded => _diveId != null && !_loading;
  @override
  String? get diveId => _diveId;

  void setLoading(bool v) {
    _loading = v;
    notifyListeners();
  }

  void setError(String? e) {
    _error = e;
    notifyListeners();
  }

  @override
  Future<void> load(String diveId) async {
    _diveId = diveId;
    notifyListeners();
  }

  @override
  Future<void> reload() async {
    reloadCalls++;
    notifyListeners();
  }

  @override
  Future<void> addLink({
    required String url,
    String? title,
    String? description,
  }) async {
    addLinkCalls.add((url: url, title: title, description: description));
    await gate?.future;
  }

  @override
  Future<void> addFile(PickedAttachmentFile picked) async {
    addFileCalls.add(picked);
    final refusal = refuseAddsWith;
    if (refusal != null) setStorageFull(refusal);
  }

  /// Mirrors the real batch: adds in order and stops at the first
  /// refusal, which counts the picks after it.
  @override
  Future<void> addFiles(List<PickedAttachmentFile> picks) async {
    addFilesCalls.add(picks);
    for (var i = 0; i < picks.length; i++) {
      addFileCalls.add(picks[i]);
      final refusal = refuseAddsWith;
      if (refusal != null) {
        setStorageFull(StorageFullState(
          usage: refusal.usage,
          fileSizeBytes: refusal.fileSizeBytes,
          canFreeSpace: refusal.canFreeSpace,
          remainingFiles: picks.length - i - 1,
        ));
        return;
      }
    }
  }

  @override
  Future<void> updateMetadata(
    String id, {
    String? title,
    String? description,
    String? url,
  }) async {
    updateCalls.add(
        (id: id, title: title, description: description, url: url));
    await gate?.future;
  }

  @override
  Future<void> reorder(int oldIndex, int newIndex) async {}

  @override
  Future<void> softDelete(String id) async {
    softDeleteCalls.add(id);
  }

  @override
  Future<void> restore(String id) async {
    restoreCalls.add(id);
  }

  @override
  Future<void> retryUpload(String id) async {
    retryCalls.add(id);
  }

  StorageFullState? storageFullValue;

  /// When set, every [addFile] is refused for quota with this state.
  StorageFullState? refuseAddsWith;
  bool uploadsPausedValue = false;
  final Set<String> storageFullIds = {};
  int freeSpaceCalls = 0;
  int dismissStorageFullCalls = 0;
  int dismissPausedCalls = 0;

  void setStorageFull(StorageFullState? s) {
    storageFullValue = s;
    notifyListeners();
  }

  void setUploadsPaused(bool v) {
    uploadsPausedValue = v;
    notifyListeners();
  }

  @override
  StorageFullState? get storageFull => storageFullValue;
  @override
  bool get uploadsPaused => uploadsPausedValue;
  @override
  bool isStorageFull(String id) => storageFullIds.contains(id);

  @override
  Future<void> freeSpaceAndRetry() async {
    freeSpaceCalls++;
    storageFullValue = null;
    notifyListeners();
  }

  @override
  void dismissStorageFull() {
    dismissStorageFullCalls++;
    storageFullValue = null;
    notifyListeners();
  }

  @override
  void dismissUploadsPaused() {
    dismissPausedCalls++;
    uploadsPausedValue = false;
    notifyListeners();
  }

  @override
  noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
