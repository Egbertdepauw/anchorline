/// The bottom sheet for a [DiveAttachment]'s metadata: adding a link and
/// editing an existing link or file use the same form.
library;

import 'package:material_ui/material_ui.dart';

import '../../data/models/dive_attachment.dart';
import '../notifiers/dive_attachments_notifier.dart';
import '../widgets/sheet_grab_handle.dart';

/// Adds a link to the notifier's dive.
Future<void> showAddLinkSheet(
  BuildContext context, {
  required DiveAttachmentsNotifier notifier,
}) =>
    _showSheet(
      context,
      _AttachmentMetadataSheet(
        heading: 'Add link',
        submitLabel: 'Add link',
        failureMessage: 'Could not add link',
        initialUrl: '',
        urlHint: 'https://example.com/wreck-report',
        autofocusUrl: true,
        onSubmit: ({url, required title, required description}) =>
            notifier.addLink(
          url: url!,
          title: title.isEmpty ? null : title,
          description: description.isEmpty ? null : description,
        ),
      ),
    );

/// Edits [attachment]. Only a link shows the URL field: a file has an
/// immutable storage key instead and no URL the user could see.
Future<void> showEditAttachmentSheet(
  BuildContext context, {
  required DiveAttachmentsNotifier notifier,
  required DiveAttachment attachment,
}) =>
    _showSheet(
      context,
      _AttachmentMetadataSheet(
        heading: attachment is LinkAttachment ? 'Edit link' : 'Edit file',
        submitLabel: 'Save',
        failureMessage: 'Could not save changes',
        initialUrl: attachment is LinkAttachment ? attachment.url : null,
        initialTitle: attachment.title,
        initialDescription: attachment.description,
        titleInputAction: TextInputAction.next,
        onSubmit: ({url, required title, required description}) =>
            notifier.updateMetadata(
                attachment.id,
                title: title,
                description: description,
                url: url),
      ),
    );

Future<void> _showSheet(BuildContext context, Widget sheet) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => sheet,
    );

/// Saves the form. Texts are trimmed, so an empty one means the user left it
/// blank or cleared it; `url` is null only when the form has no URL field.
typedef _SubmitMetadata = Future<void> Function({
  String? url,
  required String title,
  required String description,
});

class _AttachmentMetadataSheet extends StatefulWidget {
  final String heading;
  final String submitLabel;

  /// Shown with the error when [onSubmit] throws.
  final String failureMessage;

  /// Null leaves the URL field out.
  final String? initialUrl;
  final String? initialTitle;
  final String? initialDescription;
  final String? urlHint;
  final bool autofocusUrl;
  final TextInputAction? titleInputAction;
  final _SubmitMetadata onSubmit;

  const _AttachmentMetadataSheet({
    required this.heading,
    required this.submitLabel,
    required this.failureMessage,
    required this.initialUrl,
    this.initialTitle,
    this.initialDescription,
    this.urlHint,
    this.autofocusUrl = false,
    this.titleInputAction,
    required this.onSubmit,
  });

  @override
  State<_AttachmentMetadataSheet> createState() =>
      _AttachmentMetadataSheetState();
}

class _AttachmentMetadataSheetState extends State<_AttachmentMetadataSheet> {
  final _formKey = GlobalKey<FormState>();
  late final _url = TextEditingController(text: widget.initialUrl);
  late final _title = TextEditingController(text: widget.initialTitle);
  late final _description =
      TextEditingController(text: widget.initialDescription);
  bool _saving = false;

  bool get _hasUrl => widget.initialUrl != null;

  @override
  void dispose() {
    _url.dispose();
    _title.dispose();
    _description.dispose();
    super.dispose();
  }

  String? _validateUrl(String? raw) {
    final v = (raw ?? '').trim();
    if (v.isEmpty) return 'URL is required';
    final uri = Uri.tryParse(v);
    if (uri == null || uri.scheme.isEmpty) return 'Enter a valid URL';
    return null;
  }

  Future<void> _save() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    final sheet = ModalRoute.of(context)!;
    setState(() => _saving = true);
    try {
      await widget.onSubmit(
        url: _hasUrl ? _url.text.trim() : null,
        title: _title.text.trim(),
        description: _description.text.trim(),
      );
      _close(navigator, sheet);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      messenger.showSnackBar(
          SnackBar(content: Text('${widget.failureMessage}: $e')));
    }
  }

  /// Closes [sheet] and nothing else. By the time a save ends the user may
  /// have swiped the sheet away, and a plain pop would then close the page
  /// under it. `mounted` can't tell: it stays true while the sheet slides
  /// out.
  void _close(NavigatorState navigator, ModalRoute<Object?> sheet) {
    if (sheet.isCurrent) {
      navigator.pop();
    } else if (sheet.isActive) {
      // Something opened on top of the sheet, such as the storage-full
      // dialog; that has to stay.
      navigator.removeRoute(sheet);
    }
  }

  @override
  Widget build(BuildContext context) {
    final viewInsets = MediaQuery.of(context).viewInsets;
    return Padding(
      padding: EdgeInsets.only(bottom: viewInsets.bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Form(
            key: _formKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const SheetGrabHandle(),
                const SizedBox(height: 16),
                Text(widget.heading,
                    style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 12),
                if (_hasUrl) ...[
                  TextFormField(
                    controller: _url,
                    autofocus: widget.autofocusUrl,
                    keyboardType: TextInputType.url,
                    textInputAction: TextInputAction.next,
                    decoration: InputDecoration(
                      labelText: 'URL',
                      hintText: widget.urlHint,
                    ),
                    validator: _validateUrl,
                  ),
                  const SizedBox(height: 12),
                ],
                TextFormField(
                  controller: _title,
                  textInputAction: widget.titleInputAction,
                  decoration: const InputDecoration(
                    labelText: 'Title (optional)',
                  ),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _description,
                  decoration: const InputDecoration(
                    labelText: 'Description (optional)',
                  ),
                  maxLines: 3,
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    const Spacer(),
                    TextButton(
                      onPressed: _saving
                          ? null
                          : () => Navigator.of(context).pop(),
                      child: const Text('Cancel'),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      onPressed: _saving ? null : _save,
                      child: _saving
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Text(widget.submitLabel),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
