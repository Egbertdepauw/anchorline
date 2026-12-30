/// What the full-screen attachment viewers (image and PDF) share: the dark
/// scaffold and an app bar with Info, Share and Delete. Each viewer passes
/// in the media itself as [AttachmentViewerScaffold.body].
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import '../../data/models/dive_attachment.dart';
import '../format/byte_size_format.dart';
import '../theme/media_colors.dart';
import 'background_watermark.dart' show SuppressWatermark;
import 'sheet_grab_handle.dart';

class AttachmentViewerScaffold extends StatelessWidget {
  final File file;
  final String title;

  /// The row behind [file]; the Info sheet shows its metadata.
  final FileAttachment attachment;

  /// Called after the user confirms the deletion. The caller deletes the
  /// row and pops the viewer; the viewer does neither.
  final VoidCallback onDelete;

  /// Heading of the Info sheet, such as "Image info".
  final String infoTitle;

  /// What the delete confirmation calls the file, such as "photo".
  final String mediaNoun;

  final Widget body;

  const AttachmentViewerScaffold({
    super.key,
    required this.file,
    required this.title,
    required this.attachment,
    required this.onDelete,
    required this.infoTitle,
    required this.mediaNoun,
    required this.body,
  });

  Future<void> _showInfo(BuildContext context) async {
    await showModalBottomSheet<void>(
      context: context,
      builder: (ctx) =>
          _AttachmentInfoSheet(title: infoTitle, attachment: attachment),
    );
  }

  Future<void> _confirmDelete(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete this attachment?'),
        content: Text(
          'The $mediaNoun will be removed from this dive. You can re-upload it later if you change your mind.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton.tonal(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    onDelete();
  }

  /// [buttonContext] is the Share button's own: iOS needs its rectangle to
  /// anchor the share sheet.
  void _share(BuildContext buttonContext) {
    final box = buttonContext.findRenderObject() as RenderBox?;
    final origin =
        box != null ? box.localToGlobal(Offset.zero) & box.size : null;
    SharePlus.instance.share(
        ShareParams(files: [XFile(file.path)], sharePositionOrigin: origin));
  }

  @override
  Widget build(BuildContext context) {
    // SuppressWatermark (#70): this route lives on the Dives tab's nested
    // navigator, so the app shell's brand watermark would otherwise
    // composite a visible tint over the full-screen media.
    return SuppressWatermark(
      child: Scaffold(
        backgroundColor: MediaColors.viewerBackground,
        appBar: AppBar(
          backgroundColor: MediaColors.scrim(0.6),
          foregroundColor: MediaColors.viewerForeground,
          title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
          actions: [
            IconButton(
              tooltip: 'Info',
              icon: const Icon(Icons.info_outline),
              onPressed: () => _showInfo(context),
            ),
            Builder(
              builder: (ctx) => IconButton(
                tooltip: 'Share',
                icon: const Icon(Icons.ios_share),
                onPressed: () => _share(ctx),
              ),
            ),
            IconButton(
              tooltip: 'Delete',
              icon: const Icon(Icons.delete_outline),
              onPressed: () => _confirmDelete(context),
            ),
          ],
        ),
        body: body,
      ),
    );
  }
}

/// Filename, type, size, upload time and description. The Media grid has no
/// room for these, so this sheet is the only place that shows them.
class _AttachmentInfoSheet extends StatelessWidget {
  final String title;
  final FileAttachment attachment;

  const _AttachmentInfoSheet({required this.title, required this.attachment});

  @override
  Widget build(BuildContext context) {
    final size = attachment.sizeBytes;
    final description = attachment.description?.trim() ?? '';
    // Scrolls because a short window or a long description leaves the sheet
    // less height than the rows need.
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SheetGrabHandle(),
            const SizedBox(height: 16),
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 12),
            _InfoRow('Filename', attachment.originalFilename ?? '—'),
            _InfoRow('Type', attachment.mimeType),
            if (size != null) _InfoRow('Size', formatBinarySize(size)),
            _InfoRow('Uploaded', _formatTimestamp(attachment.createdAt)),
            if (description.isNotEmpty) _InfoRow('Description', description),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Close'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  final String label;
  final String value;

  const _InfoRow(this.label, this.value);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 96,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12,
                color: scheme.onSurface.withValues(alpha: 0.6),
              ),
            ),
          ),
          Expanded(
            child: SelectableText(
              value,
              style: const TextStyle(fontSize: 14),
            ),
          ),
        ],
      ),
    );
  }
}

/// `YYYY-MM-DD HH:MM` on the device's clock. An upload time is an instant
/// (stored as epoch milliseconds), unlike a dive's start time, which is the
/// wall clock the diver saw and must not be converted.
String _formatTimestamp(DateTime instant) {
  final local = instant.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return '${local.year}-${two(local.month)}-${two(local.day)} '
      '${two(local.hour)}:${two(local.minute)}';
}
