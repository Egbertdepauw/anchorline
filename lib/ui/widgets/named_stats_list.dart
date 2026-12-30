import 'package:material_ui/material_ui.dart';

import '../notifiers/named_stats_notifier.dart';
import '../util/format.dart';

/// The texts and icon that differ between the kinds of names a
/// [NamedStatsList] can show.
class NamedStatsListTexts {
  final IconData emptyIcon;
  final String emptyMessage;
  final String renameTitle;
  final String removeTitle;

  /// The question in the remove dialog; `dives` is a count such as '2 dives'.
  final String Function(String name, String dives) removeQuestion;

  const NamedStatsListTexts({
    required this.emptyIcon,
    required this.emptyMessage,
    required this.renameTitle,
    required this.removeTitle,
    required this.removeQuestion,
  });
}

/// The names of one kind (buddies, sites) with their dive count and date
/// range, each with a menu to rename or remove it. The names live on the dive
/// annotations, so both are bulk operations: a rename rewrites every dive that
/// carries the name (and merges when the target name already exists), a
/// removal takes it off every dive without touching the dives themselves.
///
/// This is a body widget, not a Scaffold. It owns the notifier that
/// [createNotifier] returns.
class NamedStatsList extends StatefulWidget {
  final NamedStatsNotifier Function() createNotifier;
  final NamedStatsListTexts texts;

  const NamedStatsList({
    super.key,
    required this.createNotifier,
    required this.texts,
  });

  @override
  State<NamedStatsList> createState() => _NamedStatsListState();
}

class _NamedStatsListState extends State<NamedStatsList> {
  late final NamedStatsNotifier _n;

  @override
  void initState() {
    super.initState();
    _n = widget.createNotifier();
    _n.addListener(_onChanged);
    _n.load();
  }

  void _onChanged() => setState(() {});

  @override
  void dispose() {
    _n.removeListener(_onChanged);
    _n.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _n.stats.isEmpty ? _emptyState() : _list();
  }

  Widget _emptyState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(widget.texts.emptyIcon, size: 48),
            const SizedBox(height: 16),
            Text(widget.texts.emptyMessage, textAlign: TextAlign.center),
          ],
        ),
      ),
    );
  }

  Widget _list() {
    final stats = _n.stats;
    return ListView.builder(
      itemCount: stats.length,
      itemBuilder: (context, i) {
        final s = stats[i];
        final first = formatDiveDate(s.firstDiveTime);
        final last = formatDiveDate(s.lastDiveTime);
        final range = first == last ? first : '$first → $last';
        return ListTile(
          title: Text(s.name),
          subtitle: Text('${_diveCount(s)} · $range'),
          trailing: PopupMenuButton<String>(
            onSelected: (value) {
              if (value == 'rename') {
                _promptRename(s);
              } else if (value == 'delete') {
                _promptRemove(s);
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'rename', child: Text('Rename')),
              PopupMenuItem(value: 'delete', child: Text('Delete')),
            ],
          ),
        );
      },
    );
  }

  String _diveCount(NamedStat s) =>
      s.diveCount == 1 ? '1 dive' : '${s.diveCount} dives';

  Future<void> _promptRename(NamedStat s) async {
    final newName = await showDialog<String>(
      context: context,
      builder: (_) =>
          _RenameDialog(title: widget.texts.renameTitle, name: s.name),
    );
    if (newName == null || newName.isEmpty || newName == s.name) return;

    // If the target already exists, the rename merges into it.
    final mergesInto = _n.stats.any((other) => other.name == newName);

    await _n.rename(s.name, newName);
    if (!mounted) return;
    if (mergesInto) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Merged into $newName')),
      );
    }
  }

  Future<void> _promptRemove(NamedStat s) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          title: Text(widget.texts.removeTitle),
          content: Text(widget.texts.removeQuestion(s.name, _diveCount(s))),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Remove'),
            ),
          ],
        );
      },
    );
    if (confirmed != true) return;
    await _n.remove(s.name);
  }
}

/// Pops the trimmed new name, or null on cancel. A widget of its own so the
/// controller lives until the closing animation ends: the text field still
/// builds during it, and a controller disposed by the caller throws there.
class _RenameDialog extends StatefulWidget {
  final String title;
  final String name;

  const _RenameDialog({required this.title, required this.name});

  @override
  State<_RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<_RenameDialog> {
  late final _controller = TextEditingController(text: widget.name);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        autofocus: true,
        decoration: const InputDecoration(labelText: 'Name'),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(_controller.text.trim()),
          child: const Text('Rename'),
        ),
      ],
    );
  }
}
