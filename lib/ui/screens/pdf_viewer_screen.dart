/// In-app full-screen PDF viewer for attached documents — same shape
/// as [ImageViewerScreen] so opening a PDF from the Media tab feels
/// like opening a photo, not like dropping into the OS share sheet.
///
/// Backed by `pdfx`, which uses PDFKit on iOS/macOS and PdfRenderer on
/// Android. The pinch viewport gives us zoom + pan + page swipe out of the
/// box, but pdfx doesn't support it on Windows, and has no Linux renderer.
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:pdfx/pdfx.dart';

import '../../data/models/dive_attachment.dart';
import '../widgets/attachment_viewer_scaffold.dart';

class PdfViewerScreen extends StatefulWidget {
  final File file;
  final String title;
  final FileAttachment attachment;

  /// See [AttachmentViewerScaffold.onDelete].
  final VoidCallback onDelete;

  const PdfViewerScreen({
    super.key,
    required this.file,
    required this.title,
    required this.attachment,
    required this.onDelete,
  });

  @override
  State<PdfViewerScreen> createState() => _PdfViewerScreenState();
}

class _PdfViewerScreenState extends State<PdfViewerScreen> {
  late final PdfControllerPinch _controller;

  @override
  void initState() {
    super.initState();
    _controller = PdfControllerPinch(
      document: PdfDocument.openFile(widget.file.path),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AttachmentViewerScaffold(
      file: widget.file,
      title: widget.title,
      attachment: widget.attachment,
      onDelete: widget.onDelete,
      infoTitle: 'PDF info',
      mediaNoun: 'PDF',
      body: PdfViewPinch(controller: _controller),
    );
  }
}
