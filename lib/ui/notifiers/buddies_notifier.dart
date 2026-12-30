import 'named_stats_notifier.dart';

/// Drives the Buddies list screen. Buddies aren't a table — they're the
/// distinct names across every dive annotation's `buddies_json`.
class BuddiesNotifier extends NamedStatsNotifier {
  BuddiesNotifier(super.dao);

  @override
  Future<List<NamedStat>> fetch() => dao.buddyStats();

  @override
  Future<int> renameOnDives(String from, String to) =>
      dao.renameBuddy(from, to);

  @override
  Future<int> removeFromDives(String name) => dao.deleteBuddy(name);
}
