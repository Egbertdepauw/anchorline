import 'dart:async';

import 'package:ccrlogger/analyzer/transport/analyzer_transport.dart';

/// Transport driven by hand: the test pushes lines with [emitLine].
///
/// Delivery is synchronous by default, so a line arrives while a test's
/// manual clock still shows the time it was "received" at.
class FakeAnalyzerTransport implements AnalyzerTransport {
  FakeAnalyzerTransport({
    this.name = 'Fake SOLO',
    this.failWith,
    this.gate,
    bool sync = true,
    AnalyzerConnectionStatus status = AnalyzerConnectionStatus.disconnected,
  })  : _status = status,
        _lines = StreamController<String>.broadcast(sync: sync),
        _statuses =
            StreamController<AnalyzerConnectionStatus>.broadcast(sync: sync);

  @override
  final String name;

  /// When set, [connect] ends in an error with this message.
  final String? failWith;

  /// While set, connect() waits for it (status stays "connecting").
  final Completer<void>? gate;

  final StreamController<String> _lines;
  final StreamController<AnalyzerConnectionStatus> _statuses;
  AnalyzerConnectionStatus _status;
  String? _error;
  bool disposed = false;

  bool get hasLineListener => _lines.hasListener;

  void emitLine(String line) => _lines.add(line);

  void emitStatus(AnalyzerConnectionStatus s) {
    _status = s;
    if (!_statuses.isClosed) _statuses.add(s);
  }

  @override
  Stream<String> get lines => _lines.stream;
  @override
  AnalyzerConnectionStatus get status => _status;
  @override
  Stream<AnalyzerConnectionStatus> get statusChanges => _statuses.stream;
  @override
  String? get errorMessage => _error;

  @override
  Future<void> connect() async {
    emitStatus(AnalyzerConnectionStatus.connecting);
    await gate?.future;
    if (failWith != null) {
      _error = failWith;
      emitStatus(AnalyzerConnectionStatus.error);
      return;
    }
    emitStatus(AnalyzerConnectionStatus.connected);
  }

  @override
  Future<void> disconnect() async {
    if (_status != AnalyzerConnectionStatus.disconnected) {
      emitStatus(AnalyzerConnectionStatus.disconnected);
    }
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    // Not awaited: a broadcast controller's done future only completes
    // once the done event is delivered, which callers need not wait for.
    unawaited(_lines.close());
    unawaited(_statuses.close());
  }
}
