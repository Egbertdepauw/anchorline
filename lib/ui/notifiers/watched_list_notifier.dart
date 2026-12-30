import 'dart:async';

import 'package:flutter/foundation.dart';

/// A list read from a DAO that reloads whenever its table changes, including
/// through a PowerSync pull. This class owns the watch subscription, the
/// dispose guard and the loading flag; a subclass names the read ([fetch])
/// and adds its own mutations, each followed by [load].
abstract class WatchedListNotifier<T> extends ChangeNotifier {
  StreamSubscription<void>? _watchSub;
  final bool _announcesLoading;
  bool _disposed = false;
  bool _loading = false;
  List<T> _items = [];

  /// Reloads on every event of [changes]. Set [announcesLoading] when the
  /// screen shows a spinner while [loading]: listeners then also hear that a
  /// read starts. Other screens keep the old list up and need no extra rebuild.
  WatchedListNotifier(Stream<void> changes, {bool announcesLoading = false})
      : _announcesLoading = announcesLoading {
    _watchSub = changes.listen(
      (_) async {
        try {
          await load();
        } catch (_) {
          // Nobody awaits a reload the watch started, so its error would be
          // an unhandled one. It is expected when the database closes while a
          // write is still propagating; the last list stays, and the next
          // change reads again.
        }
      },
      // The subscription can outlive the database during teardown, which
      // surfaces here as a connection-closed error nobody can act on.
      onError: (_) {},
    );
  }

  /// Reads the current list from the DAO.
  @protected
  Future<List<T>> fetch();

  /// Whether [dispose] has run, after which listeners must not be notified.
  @protected
  bool get isDisposed => _disposed;

  @protected
  List<T> get items => List.unmodifiable(_items);

  bool get loading => _loading;

  /// Reads the list again. A read error goes to the caller, and the previous
  /// list stays.
  Future<void> load() async {
    if (_disposed) return;
    if (_announcesLoading) {
      _loading = true;
      notifyListeners();
    }
    try {
      final list = await fetch();
      if (_disposed) return;
      _items = list;
    } finally {
      // Also after a failed read: the spinner would otherwise stay forever.
      _loading = false;
      if (!_disposed) notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _watchSub?.cancel();
    super.dispose();
  }
}
