/// The save form's side of Log on OK: which [OkLogger] it is the setup of,
/// the outcome of the latest press, and what that press took from the form.
///
/// The states, for one logger ([bind]):
///  - no result: nothing pressed yet, or the entry of the result is gone;
///  - a complete result: the press used up the fields it took;
///  - a result that needs sign-off: the fields stay, so OK on the same
///    cylinder again still has them, until the diver signs off ([useUpTaken],
///    [signedOff]) or the next press replaces the result.
///
/// It has no timers. Finding the presses in the stream, with the tick and
/// the stall limits, is the logger's job (`usb_ok_logger.dart`).
///
/// It has no form either: `AnalysisSaveController` owns the fields and gives
/// the callbacks that read and change them.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../data/db/gas_analyses_dao.dart';
import 'bridge/bridge_protocol.dart';
import 'ok_logger.dart';

/// The per-cylinder fields one OK press took from the form.
typedef TakenFields = ({String? cylinderId, double? pressure, String notes});

class OkPressCoordinator {
  OkPressCoordinator({
    required OkSetup Function() setup,
    required void Function(TakenFields taken) putBack,
    required void Function() changed,
    required void Function() logChanged,
    required Future<GasAnalysis?> Function(String id) readStored,
    required void Function(GasAnalysis stored) residualSaved,
  })  : _setup = setup,
        _putBack = putBack,
        _changed = changed,
        _logChanged = logChanged,
        _readStored = readStored,
        _residualSaved = residualSaved;

  /// The form's fields as they are now; becomes [OkLogger.setupProvider].
  final OkSetup Function() _setup;

  /// Puts the fields still as the press took them back to their start. It
  /// need not notify: [_changed] follows.
  final void Function(TakenFields taken) _putBack;

  /// Something the form shows changed.
  final void Function() _changed;

  /// A press saved an entry: the mix it used may be new to the chips.
  final void Function() _logChanged;

  /// The stored entry with this id, or null when it is gone.
  final Future<GasAnalysis?> Function(String id) _readStored;

  /// A press saved this residual analysis.
  final void Function(GasAnalysis stored) _residualSaved;

  bool _disposed = false;
  OkLogger? _logger;
  StreamSubscription<OkLogResult>? _sub;
  OkLogResult? _result;
  bool _editing = false;

  /// The per-cylinder fields the press of [_result] took (from the setup it
  /// carries), for it to use up: by itself when it saved complete, or from
  /// a sign-off on the result row. Only the fields still as they were are
  /// put back to their start, because the diver may already be typing for
  /// the next cylinder while the label prints. Null once used up.
  TakenFields? _taken;

  /// A Log on OK logger is bound.
  bool get bound => _logger != null;

  /// The latest OK press of this logger, shown with Edit.
  OkLogResult? get result => _result;

  /// Edit of [result] is under way.
  bool get editing => _editing;

  /// Makes the form the setup of [logger] and listens to what its presses
  /// did. A new logger starts a new run, and null ends it. The results are
  /// not replayed, so this listens for as long as it has the logger.
  void bind(OkLogger? logger) {
    if (identical(logger, _logger)) return;
    _unbind();
    _result = null;
    _taken = null;
    if (logger != null) {
      _logger = logger;
      logger.setupProvider = _setup;
      _sub = logger.results.listen(_onResult);
    }
    _changed();
  }

  void _unbind() {
    final logger = _logger;
    _logger = null;
    // Not awaited: cancelling a broadcast subscription returns a root-zone
    // future, which never completes under the fake clock of widget tests.
    unawaited(_sub?.cancel());
    _sub = null;
    // Only this form's own: one that took the logger over has set its own
    // by now.
    if (logger != null && logger.setupProvider == _setup) {
      logger.setupProvider = null;
    }
  }

  /// Keeps the outcome of an OK press. One that saved complete uses up the
  /// per-cylinder fields; a press that needs sign-off leaves them, so OK on
  /// the same cylinder again still has them. The name, desired mix, tapped
  /// role, "for", copies and print switch stay for the next cylinder.
  void _onResult(OkLogResult r) {
    if (_disposed) return;
    _result = r;
    _taken = _takenBy(r);
    if (r.complete) useUpTaken();
    final id = r.analysisId;
    _changed();
    if (id != null) _logChanged();
    if (id != null && r.setupUsed?.setup.residual == true) {
      unawaited(_residualPressed(id));
    }
  }

  /// A residual press saved [id]: its gas is passed on as stored; a read
  /// that fails passes nothing.
  Future<void> _residualPressed(String id) async {
    final GasAnalysis? stored;
    try {
      stored = await _readStored(id);
    } catch (e) {
      debugPrint('Log on OK: reading the residual entry back failed: $e');
      return;
    }
    // A late press is saved as a plain analysis whatever the setup said.
    if (_disposed || stored == null || !stored.isResidual) return;
    _residualSaved(stored);
  }

  /// The per-cylinder fields [r]'s own press took, or null when it did not
  /// get as far as a setup. They come with the result: presses queue up, and
  /// by the time a result arrives the provider may have been asked for the
  /// next press already.
  static TakenFields? _takenBy(OkLogResult r) {
    final used = r.setupUsed?.setup;
    if (used == null) return null;
    return (
      cylinderId: used.cylinderId,
      pressure: used.fillPressureBar,
      notes: used.notes ?? '',
    );
  }

  /// Uses up the fields the kept result's press took, once. The caller
  /// notifies the listeners.
  void useUpTaken() {
    final taken = _taken;
    _taken = null;
    if (taken != null) _putBack(taken);
  }

  /// Starts "Edit" on [result] and returns that result, or null when there
  /// is no saved entry to edit or an edit is under way. [endEdit] ends it.
  OkLogResult? beginEdit() {
    final r = _result;
    if (r == null || r.analysisId == null || _editing) return null;
    _editing = true;
    _changed();
    return r;
  }

  void endEdit() {
    if (_disposed) return;
    _editing = false;
    _changed();
  }

  /// The entry of [r] is gone from the log. A newer result stays.
  void entryGone(OkLogResult r) {
    if (identical(_result, r)) _result = null;
    _changed();
  }

  /// The entry of [r] was signed off and is now the mix named [mixName]:
  /// the result becomes a plain, complete "Saved" (or stays "Printed").
  void signedOff(OkLogResult r, String mixName) {
    _result = OkLogResult(
      code: r.code == FeedbackCode.printed
          ? FeedbackCode.printed
          : FeedbackCode.saved,
      text: mixName,
      analysisId: r.analysisId,
      complete: true,
      setupUsed: r.setupUsed,
    );
    _changed();
  }

  /// Lets go of the logger. A result read back after this is ignored.
  void dispose() {
    _disposed = true;
    _unbind();
  }
}
