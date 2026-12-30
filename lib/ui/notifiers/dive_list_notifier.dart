import 'dart:async';

import 'package:flutter/foundation.dart';
import '../../analysis/merge/merge_validator.dart';
import '../../data/db/database.dart';
import '../../data/db/dive_annotations_dao.dart';
import '../../data/db/dive_dao.dart';
import '../../data/db/dive_merge_dao.dart';
import 'package:subsurface_core/data/models/annotation.dart' as dom;
import '../models/dive_list_item.dart';
import '../util/dive_search.dart';
import '../util/format.dart';
import '../widgets/dive_filter_sheet.dart' show DiveFilterSelection;
import 'dive_renumber.dart';

class DiveListNotifier extends ChangeNotifier {
  final DiveDao _dao;
  final DiveAnnotationsDao _annotationsDao;
  final DiveMergeDao _mergeDao;
  StreamSubscription<void>? _divesWatchSub;
  StreamSubscription<void>? _annotationsWatchSub;
  StreamSubscription<void>? _mergeWatchSub;
  // Every tile reads these two lookups, so they are built once per load.
  // [loadDives] is the only place that may assign the log or the lookups, and
  // it sets them together; every change to the log goes through it.
  List<Dive> _dives = [];
  Map<String, dom.DiveAnnotation> _annotationsByDiveId = const {};
  Map<String, int> _sequenceByDiveId = const {};
  List<MergeLink> _links = [];
  bool _loading = false;
  final _sparklineCache = _LruCache<String, Float32List>(50);

  bool _disposed = false;

  // Selection mode (for creating merges).
  bool _selectionMode = false;
  final Set<String> _selectedDiveIds = {};

  // Kept here rather than in the screen, so the rendered list and the
  // selection actions can't disagree about which dives are visible.
  String _searchQuery = '';
  DiveFilterSelection _filters = const DiveFilterSelection();

  DiveListNotifier(this._dao, this._annotationsDao, this._mergeDao) {
    // A dive imported on another device arrives by sync alone, with no import
    // flow here to call loadDives().
    _divesWatchSub = _dao.watchChanges().listen(
      (_) {
        if (_disposed) return;
        loadDives();
      },
      onError: (_) {},
    );
    // Refresh whenever annotations change locally or arrive from the cloud.
    _annotationsWatchSub = _annotationsDao.watchChanges().listen(
      (_) {
        if (_disposed) return;
        loadDives();
      },
      // Subscription can outlive the underlying psDb during test teardown;
      // swallow the resulting "connection closed" errors instead of
      // surfacing them as unhandled stream errors.
      onError: (_) {},
    );
    _mergeWatchSub = _mergeDao.watchChanges().listen(
      (_) {
        if (_disposed) return;
        loadDives();
      },
      onError: (_) {},
    );
  }

  @override
  void dispose() {
    _disposed = true;
    _divesWatchSub?.cancel();
    _annotationsWatchSub?.cancel();
    _mergeWatchSub?.cancel();
    super.dispose();
  }

  List<Dive> get dives => _dives;
  bool get loading => _loading;
  Map<String, dom.DiveAnnotation> get annotationsByDiveId =>
      _annotationsByDiveId;

  List<MergeLink> get links => List.unmodifiable(_links);

  String get searchQuery => _searchQuery;
  DiveFilterSelection get filters => _filters;

  void setSearchQuery(String query) {
    _searchQuery = query;
    _dropHiddenFromSelection();
    notifyListeners();
  }

  void setFilters(DiveFilterSelection filters) {
    _filters = filters;
    _dropHiddenFromSelection();
    notifyListeners();
  }

  /// The items the list shows: those matching the search and filters.
  ///
  /// Groups are built from the whole log before filtering. Filtering the dives
  /// first could hide a group's earliest member, and annotation writes would
  /// then go to the wrong dive. A group matches when any member does.
  List<DiveListItem> get listItems {
    final items = buildListItems(_dives, _links);
    if (_searchQuery.trim().isEmpty && _filters.isEmpty) return items;
    return items
        .where((item) =>
            item.dives.any((d) => _matches(d, _sequenceByDiveId[d.id])))
        .toList();
  }

  bool _matches(Dive dive, int? sequenceNumber) {
    final ann = _annotationsByDiveId[dive.id];
    return diveMatchesQuery(dive, ann, _searchQuery,
            sequenceNumber: sequenceNumber) &&
        diveMatchesFilters(dive, ann,
            mode: _filters.mode,
            sites: _filters.sites,
            buddies: _filters.buddies,
            tags: _filters.tags);
  }

  /// Renumber and reset write to every selected dive, so a dive the user can
  /// no longer see must not stay selected.
  void _dropHiddenFromSelection() {
    if (!_selectionMode) return;
    _selectedDiveIds.retainAll(listItems.map(_representativeId).toSet());
    if (_selectedDiveIds.isEmpty) _selectionMode = false;
  }

  bool get selectionMode => _selectionMode;
  Set<String> get selectedDiveIds => Set.unmodifiable(_selectedDiveIds);
  bool isSelected(String diveId) => _selectedDiveIds.contains(diveId);

  void enterSelectionMode(String firstDiveId) {
    _selectionMode = true;
    _selectedDiveIds
      ..clear()
      ..add(firstDiveId);
    notifyListeners();
  }

  void exitSelectionMode() {
    _selectionMode = false;
    _selectedDiveIds.clear();
    notifyListeners();
  }

  void toggleSelected(String diveId) {
    if (!_selectedDiveIds.remove(diveId)) {
      _selectedDiveIds.add(diveId);
    }
    if (_selectedDiveIds.isEmpty) {
      _selectionMode = false;
    }
    notifyListeners();
  }

  /// Eligibility of the current selection (drives the Merge button state).
  MergeEligibility get mergeEligibility {
    final selected =
        _dives.where((d) => _selectedDiveIds.contains(d.id)).toList();
    return validateMerge(selected: selected, allDives: _dives);
  }

  /// Merges the current selection (assumes [mergeEligibility].canMerge).
  Future<void> mergeSelected() async {
    final ids = _selectedDiveIds.toList();
    await _mergeDao.mergeDives(ids);
    exitSelectionMode();
    await loadDives();
  }

  /// Unmerges a group and refreshes.
  Future<void> unmergeGroup(String groupId) async {
    await _mergeDao.unmerge(groupId);
    await loadDives();
  }

  /// Representative dive id for a list item (a merged group → its earliest
  /// member, which carries the group's annotation/number).
  String _representativeId(DiveListItem item) => switch (item) {
        SingleDive(:final dive) => dive.id,
        MergedGroupItem(:final group) => group.earliest.id,
      };

  /// Select every visible list item (merged groups via their representative id).
  void selectAll() {
    _selectionMode = true;
    _selectedDiveIds
      ..clear()
      ..addAll(listItems.map(_representativeId));
    notifyListeners();
  }

  /// Renumber the current selection from [start] in date order, persisting
  /// `user_dive_number`. No-op when nothing is selected.
  ///
  /// Selection holds one representative id per visible item (a merged group's
  /// earliest member), so a group is numbered once with no gaps. Non-
  /// representative members of a merged group are not written — harmless while
  /// the group displays via its representative; they fall back to the auto
  /// sequence if ever shown individually (e.g. after unmerge).
  Future<void> renumberSelected(int start) async {
    if (_selectedDiveIds.isEmpty) return;
    final byId = {for (final d in _dives) d.id: d};
    final targets = _selectedDiveIds
        .where(byId.containsKey)
        .map((id) => (diveId: id, startTime: byId[id]!.startTime))
        .toList();
    await _annotationsDao.setUserDiveNumbers(computeRenumber(targets, start));
    exitSelectionMode();
    await loadDives();
  }

  /// Clear custom numbers for the current selection (back to auto sequence).
  Future<void> resetNumberingSelected() async {
    if (_selectedDiveIds.isEmpty) return;
    await _annotationsDao
        .setUserDiveNumbers({for (final id in _selectedDiveIds) id: null});
    exitSelectionMode();
    await loadDives();
  }

  /// Anchorline-internal sequential dive number, keyed by dive id. Computed
  /// over all non-deleted dives sorted by `start_time` ascending. Explicit
  /// `user_dive_number` annotations act as anchors: an unnumbered dive
  /// continues counting from the nearest chronologically-older anchor, so
  /// dives imported after a renumber to 716..718 display #719, #720 rather
  /// than restarting from their position. With no anchors anywhere the
  /// oldest dive is `#1`, newest is `#N`, as before. Stable across filter
  /// changes (filtering hides rows; it doesn't renumber). An unnumbered
  /// dive inserted between two anchors gets previousAnchor+1 even if that
  /// duplicates the next anchor — deliberate; renumbering resolves it.
  ///
  /// Deliberately NOT the dive computer's own counter. dc_dive_number
  /// can have gaps (factory-reset DCs, deleted-on-device dives) and
  /// can collide across multiple dive computers — neither is what the
  /// user wants to see in the dive list. The user explicitly prefers
  /// a continuous sequence even if it disagrees with what the
  /// Petrel and Subsurface display per-dive.
  Map<String, int> get sequenceByDiveId => _sequenceByDiveId;

  Map<String, List<Dive>> get groupedByMonth {
    final groups = <String, List<Dive>>{};
    for (final dive in _dives) {
      final key = formatMonthYear(dive.startTime);
      groups.putIfAbsent(key, () => []).add(dive);
    }
    return groups;
  }

  Future<void> loadDives() async {
    if (_disposed) return;
    _loading = true;
    notifyListeners();
    try {
      final dives = await _dao.getAllDives();
      if (_disposed) return;
      final annotations =
          await _annotationsDao.getAnnotationsForDives(dives.map((d) => d.id));
      if (_disposed) return;
      final links = await _mergeDao.getActiveLinks();
      if (_disposed) return;
      _dives = dives;
      _annotationsByDiveId = Map.unmodifiable(annotations);
      _sequenceByDiveId = Map.unmodifiable(computeSequence([
        for (final d in dives)
          (
            diveId: d.id,
            startTime: d.startTime,
            userNumber: annotations[d.id]?.userDiveNumber,
          ),
      ]));
      _links = links;
      _dropHiddenFromSelection();
      _loading = false;
      notifyListeners();
    } catch (_) {
      // A watch-triggered refresh can still be awaiting a DB read when the
      // notifier is disposed and the underlying psDb is torn down (notably in
      // tests, where the pool closes during teardown). Once disposed the
      // result is discarded anyway, so swallow the resulting "connection
      // closed" error instead of surfacing it as an unhandled async error —
      // same intent as the onError handlers on the watch subscriptions above.
      // A genuine failure while still live is rethrown.
      if (_disposed) return;
      rethrow;
    }
  }

  /// Soft-deletes a dive and refreshes the list. Pair with [restoreDive]
  /// behind a SnackBar UNDO button.
  Future<void> softDeleteDive(String id) async {
    await _dao.softDeleteDive(id);
    await loadDives();
  }

  /// Undoes a [softDeleteDive] — restores the row and refreshes.
  Future<void> restoreDive(String id) async {
    await _dao.restoreDive(id);
    await loadDives();
  }

  Future<Float32List?> getSparklineData(String diveId) async {
    final cached = _sparklineCache.get(diveId);
    if (cached != null) return cached;
    final samples = await _dao.getSamples(diveId);
    if (samples == null) return null;
    _sparklineCache.put(diveId, samples.depthMeters);
    return samples.depthMeters;
  }

  /// Combined depth sparkline for a merge group: each member's depth track
  /// concatenated (no gap — the thumbnail is tiny) so the merged tile shows
  /// both dives' shapes. Reuses the per-dive [getSparklineData] cache.
  Future<Float32List?> getMergedSparklineData(List<String> diveIds) async {
    final parts = <Float32List>[];
    for (final id in diveIds) {
      final part = await getSparklineData(id);
      if (part != null && part.isNotEmpty) parts.add(part);
    }
    if (parts.isEmpty) return null;
    final total = parts.fold<int>(0, (sum, p) => sum + p.length);
    final out = Float32List(total);
    var w = 0;
    for (final p in parts) {
      out.setAll(w, p);
      w += p.length;
    }
    return out;
  }
}

class _LruCache<K, V> {
  final int _maxSize;
  final _map = <K, V>{};

  _LruCache(this._maxSize);

  V? get(K key) {
    final value = _map.remove(key);
    if (value != null) {
      _map[key] = value;
    }
    return value;
  }

  void put(K key, V value) {
    _map.remove(key);
    _map[key] = value;
    while (_map.length > _maxSize) {
      _map.remove(_map.keys.first);
    }
  }
}
