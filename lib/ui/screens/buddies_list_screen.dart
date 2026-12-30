import 'package:material_ui/material_ui.dart';

import '../../data/db/dive_annotations_dao.dart';
import '../notifiers/buddies_notifier.dart';
import '../widgets/named_stats_list.dart';

/// The "Buddies list" (issue #15): the distinct names across every dive
/// annotation's `buddies_json`, edited in bulk.
class BuddiesListScreen extends StatelessWidget {
  final DiveAnnotationsDao dao;

  const BuddiesListScreen({super.key, required this.dao});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Buddies')),
      body: NamedStatsList(
        createNotifier: () => BuddiesNotifier(dao),
        texts: NamedStatsListTexts(
          emptyIcon: Icons.people_outline,
          emptyMessage: 'No buddies recorded yet.\n'
              'Add buddies to your dives and they\'ll show up here.',
          renameTitle: 'Rename buddy',
          removeTitle: 'Remove buddy',
          removeQuestion: (name, dives) => 'Remove $name from all $dives? '
              "This doesn't delete the dives.",
        ),
      ),
    );
  }
}
