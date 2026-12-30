/// The stream and disposal bookkeeping every [AnalyzerTransport] shares.
///
/// Pure Dart. Subclasses keep their own I/O and error handling.
library;

import 'dart:async';

import 'analyzer_transport.dart';

/// Owns the [lines] and [statusChanges] controllers.
///
/// [setStatus] reports every call, so a transport that must not repeat a
/// status checks that itself.
abstract class AnalyzerTransportBase implements AnalyzerTransport {
  final StreamController<String> _lines = StreamController.broadcast();
  final StreamController<AnalyzerConnectionStatus> _statusChanges =
      StreamController.broadcast();

  AnalyzerConnectionStatus _status = AnalyzerConnectionStatus.disconnected;
  bool _disposed = false;

  @override
  Stream<String> get lines => _lines.stream;

  @override
  AnalyzerConnectionStatus get status => _status;

  @override
  Stream<AnalyzerConnectionStatus> get statusChanges => _statusChanges.stream;

  /// True once [dispose] has disconnected and is releasing the instance.
  bool get isDisposed => _disposed;

  /// Emits one received line; dropped after [dispose], since reads can still
  /// be in flight.
  void emitLine(String line) {
    if (!_lines.isClosed) _lines.add(line);
  }

  /// Sets [status] and emits it.
  void setStatus(AnalyzerConnectionStatus s) {
    _status = s;
    if (!_statusChanges.isClosed) _statusChanges.add(s);
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    await disconnect();
    _disposed = true;
    final released = releaseResources();
    if (released is Future<void>) await released;
    // Not awaited: a broadcast controller's done future only completes once
    // the done event is delivered, which callers need not wait for.
    unawaited(_lines.close());
    unawaited(_statusChanges.close());
  }

  /// What a subclass releases besides the two streams, between [disconnect]
  /// and closing them.
  FutureOr<void> releaseResources() {}
}
