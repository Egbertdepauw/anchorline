import '../../data/db/dive_annotations_dao.dart';
import 'watched_list_notifier.dart';

/// Drives the Buddies list screen. Buddies aren't a table — they're the
/// distinct names across every dive annotation's `buddies_json` — so this
/// notifier loads aggregated [BuddyStat]s and exposes the bulk rename /
/// delete operations that span every dive a buddy is named on.
class BuddiesNotifier extends WatchedListNotifier<BuddyStat> {
  final DiveAnnotationsDao _dao;

  BuddiesNotifier(this._dao) : super(_dao.watchChanges());

  List<BuddyStat> get buddies => items;

  @override
  Future<List<BuddyStat>> fetch() => _dao.buddyStats();

  /// Renames (and merges, when the target already exists) buddy [from] →
  /// [to] across every dive. Returns the number of annotations changed.
  Future<int> rename(String from, String to) async {
    final changed = await _dao.renameBuddy(from, to);
    await load();
    return changed;
  }

  /// Removes buddy [name] from every dive that names them.
  Future<void> remove(String name) async {
    await _dao.deleteBuddy(name);
    await load();
  }
}
