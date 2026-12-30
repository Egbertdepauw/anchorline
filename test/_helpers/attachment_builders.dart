import 'package:ccrlogger/data/models/dive_attachment.dart';

/// A dive's file attachment; [createdAt] defaults to now.
FileAttachment testFileAttachment({
  String id = 'f1',
  String diveId = 'd1',
  String? title,
  String? description,
  int displayOrder = 0,
  String? storageKey,
  String mimeType = 'application/pdf',
  int? sizeBytes = 1024,
  String? originalFilename = 'plan.pdf',
  UploadState uploadState = UploadState.uploaded,
  DateTime? createdAt,
}) {
  final at = createdAt ?? DateTime.now();
  return FileAttachment(
    id: id,
    parentKind: DiveAttachmentParentKind.dive,
    parentId: diveId,
    title: title,
    description: description,
    displayOrder: displayOrder,
    storageKey: storageKey ?? 'attachments/o/$diveId/$id.pdf',
    mimeType: mimeType,
    sizeBytes: sizeBytes,
    originalFilename: originalFilename,
    uploadState: uploadState,
    createdAt: at,
    updatedAt: at,
  );
}

/// A dive's link attachment; [createdAt] defaults to now.
LinkAttachment testLinkAttachment({
  String id = 'l1',
  String diveId = 'd1',
  String? title,
  String? description,
  int displayOrder = 0,
  String url = 'https://example.com',
  DateTime? createdAt,
}) {
  final at = createdAt ?? DateTime.now();
  return LinkAttachment(
    id: id,
    parentKind: DiveAttachmentParentKind.dive,
    parentId: diveId,
    title: title,
    description: description,
    displayOrder: displayOrder,
    url: url,
    createdAt: at,
    updatedAt: at,
  );
}
