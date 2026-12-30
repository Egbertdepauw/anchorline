import 'package:material_ui/material_ui.dart';

import '../../data/db/dive_annotations_dao.dart';
import '../notifiers/sites_notifier.dart';
import 'named_stats_list.dart';

/// The "Dive sites list" body (issue #16): the distinct `site_name` values
/// across every dive annotation, edited in bulk. Removing a site clears its
/// coordinates too.
///
/// This is a reusable body widget (NOT a full Scaffold) so it can be embedded
/// inside the map screen's map/list toggle.
class SitesListView extends StatelessWidget {
  final DiveAnnotationsDao dao;

  const SitesListView({super.key, required this.dao});

  @override
  Widget build(BuildContext context) {
    return NamedStatsList(
      createNotifier: () => SitesNotifier(dao),
      texts: NamedStatsListTexts(
        emptyIcon: Icons.place_outlined,
        emptyMessage: 'No dive sites recorded yet.\n'
            'Add a site to your dives and they\'ll show up here.',
        renameTitle: 'Rename site',
        removeTitle: 'Remove site',
        removeQuestion: (name, dives) => 'Remove site $name from all $dives? '
            "This doesn't delete the dives.",
      ),
    );
  }
}
