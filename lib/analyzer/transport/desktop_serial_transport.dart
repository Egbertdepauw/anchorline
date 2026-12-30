/// USB serial transport for the gas analyzer on macOS, Windows and Linux.
///
/// The Divesoft SOLO is a native USB CDC-ACM device: 115200 baud, 8N1, no
/// flow control, DTR raised, ~5 text lines per second (trimix model) while
/// "Send data to USB" is on. The port is opened with [NativeSerialPort] (dart:ffi, no
/// plugin) on a background isolate that loops on short blocking reads and
/// posts the raw chunks back; this isolate splits them into lines with
/// [SerialLineBuffer].
///
/// Unplugging the analyzer ends the session with
/// [AnalyzerConnectionStatus.error] and a diver-facing [errorMessage].
///
/// Pure Dart (no Flutter imports). Only constructed on desktop; see
/// `defaultAnalyzerTransportOptions` in the analyzer screen.
library;

import 'dart:async';
import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'analyzer_transport.dart';
import 'analyzer_transport_base.dart';
import 'native_serial_port.dart';
import 'serial_line_buffer.dart';
import 'serial_port_selection.dart';

/// Candidate analyzer ports on this machine, likely-analyzer ports first.
List<String> listDesktopSerialPorts() =>
    rankSerialPorts(listNativeSerialPorts());

class DesktopSerialTransport extends AnalyzerTransportBase {
  DesktopSerialTransport({required this.portPath});

  /// `/dev/cu.usbmodem101`, `/dev/ttyACM0`, `COM3`, ...
  final String portPath;

  /// How long [disconnect] waits for the reader isolate to close the port
  /// before killing it. A read blocks for at most [kSerialReadTimeoutMs].
  static const Duration _stopTimeout = Duration(seconds: 2);

  final SerialLineBuffer _splitter = SerialLineBuffer();

  String? _error;

  // Per-session state.
  ReceivePort? _inbox;
  Isolate? _isolate;
  Pointer<Uint8>? _stopFlag;
  Completer<void>? _exited;

  @override
  String get name => 'USB';

  @override
  String? get errorMessage => _error;

  @override
  Future<void> connect() async {
    if (_isolate != null) return;
    _error = null;
    _splitter.clear();
    setStatus(AnalyzerConnectionStatus.connecting);

    final inbox = ReceivePort();
    // A one-byte flag in native memory: the reader isolate is busy in
    // blocking reads and never services its event loop, so it polls this
    // between reads instead of receiving a message.
    final stop = calloc<Uint8>();
    final opened = Completer<void>();
    final exited = Completer<void>();
    _inbox = inbox;
    _stopFlag = stop;
    _exited = exited;
    inbox.listen((message) => _onMessage(message, opened, exited));

    try {
      _isolate = await Isolate.spawn(
        _readerMain,
        [inbox.sendPort, portPath, stop.address],
        onExit: inbox.sendPort,
        debugName: 'analyzer-serial',
      );
    } catch (e) {
      _endSession(freeFlag: true);
      _fail('Could not start the serial reader: $e');
      return;
    }
    await opened.future;
  }

  void _onMessage(
      Object? message, Completer<void> opened, Completer<void> exited) {
    if (message is Uint8List) {
      _splitter.add(message).forEach(emitLine);
      return;
    }
    if (message is List && message.isNotEmpty) {
      switch (message[0]) {
        case 'opened':
          setStatus(AnalyzerConnectionStatus.connected);
          if (!opened.isCompleted) opened.complete();
        case 'failed':
          final detail = message.length > 1 ? '${message[1]}' : '';
          if (status == AnalyzerConnectionStatus.connected) {
            _fail('The analyzer was disconnected. $detail Check the USB '
                'cable and connect again.');
          } else {
            _fail('Could not open the analyzer port. $detail');
          }
          if (!opened.isCompleted) opened.complete();
      }
      return;
    }
    if (message == null) {
      // onExit: the reader isolate is gone (normally or not).
      if (!exited.isCompleted) exited.complete();
      if (!opened.isCompleted) {
        _fail('The serial reader stopped unexpectedly.');
        opened.complete();
      }
      // Only this session's state; a disconnect() may already have
      // started a new one.
      if (identical(_exited, exited)) {
        _endSession(freeFlag: true);
        if (status == AnalyzerConnectionStatus.connected) {
          setStatus(AnalyzerConnectionStatus.disconnected);
        }
      }
    }
  }

  @override
  Future<void> disconnect() async {
    final stop = _stopFlag;
    final exited = _exited;
    if (stop != null && exited != null) {
      stop.value = 1;
      var clean = true;
      try {
        await exited.future.timeout(_stopTimeout);
      } on TimeoutException {
        clean = false;
        _isolate?.kill(priority: Isolate.immediate);
      }
      // After a kill the isolate may still be inside a read and touch the
      // flag later, so it is leaked (one byte) rather than freed.
      _endSession(freeFlag: clean);
    }
    if (status != AnalyzerConnectionStatus.disconnected &&
        status != AnalyzerConnectionStatus.error) {
      setStatus(AnalyzerConnectionStatus.disconnected);
    }
  }

  void _endSession({required bool freeFlag}) {
    _inbox?.close();
    _inbox = null;
    _isolate = null;
    final stop = _stopFlag;
    _stopFlag = null;
    if (stop != null && freeFlag) calloc.free(stop);
    _exited = null;
  }

  void _fail(String message) {
    _error = message.replaceAll(RegExp(r'\s+'), ' ').trim();
    setStatus(AnalyzerConnectionStatus.error);
  }
}

/// Reader isolate entry point: `[SendPort out, String path, int stopFlag]`.
///
/// Posts `['opened']` once the port is configured, then every non-empty
/// chunk as a [Uint8List] (minus the stale burst the analyzer sends on
/// open, see [OpenBurstFilter]), and `['failed', message]` if opening or reading
/// fails. Returns (closing the port) when the stop flag becomes non-zero.
void _readerMain(List<Object?> args) {
  final out = args[0] as SendPort;
  final path = args[1] as String;
  final stop = Pointer<Uint8>.fromAddress(args[2] as int);

  final NativeSerialPort port;
  try {
    port = NativeSerialPort.open(path);
  } catch (e) {
    out.send(['failed', '$e']);
    return;
  }
  out.send(['opened']);
  final burst = OpenBurstFilter();
  try {
    while (stop.value == 0) {
      final chunk = burst.filter(port.read());
      if (chunk.isNotEmpty) out.send(Uint8List.fromList(chunk));
    }
  } catch (e) {
    out.send(['failed', '$e']);
  } finally {
    port.close();
  }
}
