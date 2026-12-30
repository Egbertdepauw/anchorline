/// Full-screen image viewer for attached photos. Wraps the file in an
/// `InteractiveViewer` so the user gets pinch-to-zoom + pan for free,
/// without pulling in a third-party gallery widget for v1.
///
/// We deliberately avoid the iOS share sheet for image previews — the
/// share sheet is the right exit for "send this to someone", but it
/// makes the simple "let me see the photo full-size" path two extra
/// taps. The viewer keeps Share available via the AppBar action so
/// neither path is lost.
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../../data/models/dive_attachment.dart';
import '../widgets/attachment_viewer_scaffold.dart';

class ImageViewerScreen extends StatelessWidget {
  final File file;
  final String title;
  final FileAttachment attachment;

  /// See [AttachmentViewerScaffold.onDelete].
  final VoidCallback onDelete;

  const ImageViewerScreen({
    super.key,
    required this.file,
    required this.title,
    required this.attachment,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    return AttachmentViewerScaffold(
      file: file,
      title: title,
      attachment: attachment,
      onDelete: onDelete,
      infoTitle: 'Image info',
      mediaNoun: 'photo',
      body: InteractiveViewer(
        minScale: 1,
        maxScale: 5,
        child: Center(
          child: Image.file(file, fit: BoxFit.contain),
        ),
      ),
    );
  }
}
