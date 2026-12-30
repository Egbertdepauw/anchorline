/// The tabs of the dive detail screen. The pager and the single screen both
/// draw the bar, and only the screen builds the bodies, so the set and its
/// order live here.
library;

import 'package:material_ui/material_ui.dart';

/// In display order. Every dive has the same tabs, open circuit too.
enum DiveDetailTab {
  details(Icons.info_outline, 'Details'),
  information(Icons.thermostat_outlined, 'Information'),
  media(Icons.photo_library_outlined, 'Media'),
  equipment(Icons.scuba_diving_outlined, 'Equipment');

  const DiveDetailTab(this.icon, this.label);

  final IconData icon;
  final String label;
}

/// Tab bar over [DiveDetailTab], driven by the inherited
/// [DefaultTabController].
class DiveDetailTabBar extends StatelessWidget {
  const DiveDetailTabBar({super.key});

  // Hide tab labels on narrow viewports — icons alone keep the bar from
  // overflowing on phones in portrait.
  static const double _labelsMinWidth = 480;

  @override
  Widget build(BuildContext context) {
    final compact = MediaQuery.of(context).size.width < _labelsMinWidth;
    return TabBar(
      tabs: [
        for (final tab in DiveDetailTab.values)
          Tab(icon: Icon(tab.icon), text: compact ? null : tab.label),
      ],
    );
  }
}
