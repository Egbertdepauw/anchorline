import '../../data/db/dive_annotations_dao.dart';
import 'watched_list_notifier.dart';

/// Drives the Dive sites list. Sites aren't a table — they're the distinct
/// `site_name` values across every dive annotation — so this notifier loads
/// aggregated [SiteStat]s and exposes the bulk rename / delete operations
/// that span every dive a site is named on.
class SitesNotifier extends WatchedListNotifier<SiteStat> {
  final DiveAnnotationsDao _dao;

  SitesNotifier(this._dao) : super(_dao.watchChanges());

  List<SiteStat> get sites => items;

  @override
  Future<List<SiteStat>> fetch() => _dao.siteStats();

  /// Renames (and merges, when the target already exists) site [from] → [to]
  /// across every dive. Returns the number of annotations changed.
  Future<int> rename(String from, String to) async {
    final changed = await _dao.renameSite(from, to);
    await load();
    return changed;
  }

  /// Clears site [name] from every dive that names it (name + coords).
  Future<void> remove(String name) async {
    await _dao.deleteSite(name);
    await load();
  }
}
