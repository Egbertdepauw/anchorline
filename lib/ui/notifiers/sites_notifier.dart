import 'named_stats_notifier.dart';

/// Drives the Dive sites list. Sites aren't a table — they're the distinct
/// `site_name` values across every dive annotation. The list shows no
/// coordinates, so they are dropped here; the map reads them from the DAO.
class SitesNotifier extends NamedStatsNotifier {
  SitesNotifier(super.dao);

  @override
  Future<List<NamedStat>> fetch() async => [
        for (final s in await dao.siteStats())
          (
            name: s.name,
            firstDiveTime: s.firstDiveTime,
            lastDiveTime: s.lastDiveTime,
            diveCount: s.diveCount,
          ),
      ];

  @override
  Future<int> renameOnDives(String from, String to) =>
      dao.renameSite(from, to);

  /// Clears the coordinates along with the name, so the map marker goes too.
  @override
  Future<int> removeFromDives(String name) => dao.deleteSite(name);
}
