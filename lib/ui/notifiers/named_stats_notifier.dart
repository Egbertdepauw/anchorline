import 'package:flutter/foundation.dart';

import '../../data/db/dive_annotations_dao.dart';
import 'watched_list_notifier.dart';

/// One name used across the dives, with how often and over what period. Buddies
/// and sites both reduce to this; what only one of them has (a site's
/// coordinates) stays in its own DAO record.
typedef NamedStat = ({
  String name,
  int firstDiveTime,
  int lastDiveTime,
  int diveCount,
});

/// The names of one kind (buddies, sites) across every dive annotation, with
/// the bulk rename and removal that span every dive carrying a name. A
/// subclass names the DAO calls.
abstract class NamedStatsNotifier extends WatchedListNotifier<NamedStat> {
  @protected
  final DiveAnnotationsDao dao;

  NamedStatsNotifier(this.dao) : super(dao.watchChanges());

  List<NamedStat> get stats => items;

  @protected
  Future<int> renameOnDives(String from, String to);

  @protected
  Future<int> removeFromDives(String name);

  /// Renames (and merges, when the target already exists) [from] → [to] across
  /// every dive. Returns the number of annotations changed.
  Future<int> rename(String from, String to) async {
    final changed = await renameOnDives(from, to);
    await load();
    return changed;
  }

  /// Takes [name] off every dive that carries it.
  Future<void> remove(String name) async {
    await removeFromDives(name);
    await load();
  }
}
