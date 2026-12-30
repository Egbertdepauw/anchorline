/// BLE transport for the Phomemo M110 label printer (issue #114).
///
/// A thin layer over the shared [BleCentral] seam (`lib/ble/`), which is
/// `flutter_blue_plus` on Android, iOS, macOS and Linux and the in-app
/// WinRT channel on Windows: it connects, runs the write plan
/// from [planPhomemoM110Writes] and turns notifications into
/// [PrinterFault]s with [parsePhomemoNotification]. It holds no protocol
/// logic, so it has no unit tests; everything testable is in
/// `phomemo_encoder.dart` and `phomemo_status.dart`. It is checked on the
/// hardware in Task 15 of the issue #114 plan.
///
/// This directory is the only place under `lib/label_printer/` that may
/// import Flutter or the BLE seam.
library;

import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart' show PlatformException;

import '../../../ble/ble_central.dart';
import '../../../ble/ble_central_default.dart';
import '../../label_bitmap.dart';
import '../../label_printer.dart';
import '../phomemo_encoder.dart';
import '../phomemo_status.dart';
import '../../../ble/ble_log.dart';

/// How long [PhomemoBlePrinter.connect] and the scanner wait for the
/// Bluetooth adapter to be on. The 2026-10-31 label printing plan takes the
/// 10 s from the dive import scan; why that long: Source not recorded.
const Duration kBluetoothOnTimeout = Duration(seconds: 10);

/// How long one connection to the printer may take, over LE or classic
/// serial, before it counts as not found. The value is in the 2026-10-31
/// label printing plan; why 10 s: Source not recorded.
const Duration _kConnectTimeout = Duration(seconds: 10);

/// How long turning on the status notifications may take. On Windows an
/// unpaired M110 can leave it waiting on the system's pairing prompt; the
/// printer then prints without status (see [PhomemoBlePrinter.notifying]).
/// Why 8 s: Source not recorded.
const Duration _kNotifyTimeout = Duration(seconds: 8);

/// ATT MTU in bytes asked for on Android, as `ble_io_impl.dart` does, so a
/// write can carry a whole raster chunk ([kPhomemoChunkSize]). iOS, macOS and
/// Windows negotiate it themselves; the request is a no-op there. Why 247:
/// Source not recorded.
const int _kAndroidMtu = 247;

/// Gap between the three status queries before a print. The value is in the
/// 2026-10-31 label printing plan; why 100 ms: Source not recorded.
const Duration _kQueryGap = Duration(milliseconds: 100);

/// How long the answers to the status queries get after the last one, before
/// the raster is sent. The value is in the 2026-10-31 label printing plan; why
/// 300 ms: Source not recorded.
const Duration _kQueryAnswerWait = Duration(milliseconds: 300);

/// Pause before a failed write is tried again. A write that throws is back
/// pressure (SpoolmanScale saw this on an M220). Why 25 ms: Source not
/// recorded.
const Duration _kWriteRetryDelay = Duration(milliseconds: 25);

/// Most retries of one write (a count, about 1 s of [_kWriteRetryDelay]
/// pauses) before the connection counts as lost. Why 40: Source not recorded.
const int _kWriteRetries = 40;

/// Per-write timeout. A write normally completes within one connection
/// interval. A timed-out write is not retried: it may have reached the
/// printer, and a resent chunk would corrupt the raster. Why 5 s: Source not
/// recorded.
const Duration _kWriteTimeout = Duration(seconds: 5);

const LabelPrinterException _kNotFound = LabelPrinterException(
  'Printer not found',
);
const LabelPrinterException _kNotSupported = LabelPrinterException(
  'Not a supported Phomemo printer',
);
const LabelPrinterException _kConnectionLost = LabelPrinterException(
  'Printer connection lost',
);

/// A Phomemo M110 reached over BLE by its remote id.
///
/// Call [connect], then [printLabel], then [disconnect]. [disconnect] is
/// safe at any time, including while [connect] or [printLabel] is still
/// running: those then fail and leave the link closed. The instance can be
/// connected again after a [disconnect].
class PhomemoBlePrinter implements LabelPrinter {
  PhomemoBlePrinter({required String remoteId, BleCentral? central})
    : _central = central ?? defaultBleCentral(),
      _remoteId = remoteId {
    _le = _central.peripheral(remoteId);
    _device = _le;
  }

  final BleCentral _central;
  final String _remoteId;
  late final BlePeripheral _le;

  /// The link in use: [_le], or the classic serial link where the LE side
  /// refuses to work without pairing (the M110 on Windows).
  late BlePeripheral _device;

  /// Printers whose classic serial link worked: tried first from then on,
  /// for every instance (the app makes one per print), this run.
  static final Set<String> _serialFirst = {};

  bool get _serialPreferred => _serialFirst.contains(_remoteId);
  set _serialPreferred(bool on) =>
      on ? _serialFirst.add(_remoteId) : _serialFirst.remove(_remoteId);

  /// Forgets which printers go over classic serial.
  @visibleForTesting
  static void resetSerialPreference() => _serialFirst.clear();

  /// Whether this connection runs over classic Bluetooth serial.
  @visibleForTesting
  bool get usingClassicSerial => !identical(_device, _le);

  /// Everything the printer has told us, as it arrives. Closed by
  /// [disconnect]; [connect] opens a new one.
  StreamController<PhomemoEvent> _events =
      StreamController<PhomemoEvent>.broadcast();

  StreamSubscription<List<int>>? _notifySub;
  BleCharacteristic? _writeChar;
  bool _writeWithoutResponse = false;

  /// Whether the printer's status notifications are on for this connection.
  /// Without them a job can't see faults or job done, so it waits a fixed
  /// time instead.
  bool get notifying => _notifying;
  bool _notifying = false;

  /// Whether label data goes out as writes without response.
  @visibleForTesting
  bool get writesWithoutResponse => _writeWithoutResponse;

  /// Bumped by every [connect] and [disconnect]. A [connect] or
  /// [printLabel] that sees a newer value was overtaken and stops.
  int _session = 0;

  /// The session of the latest [connect]. Only that one may close the
  /// link when it fails; an older one would cut a newer connection.
  int _latestConnect = 0;

  /// The printer's faults, as they arrive. Listen after [connect]: each
  /// connection has its own stream, and [disconnect] ends it.
  @override
  Stream<PrinterFault> get faults => _events.stream
      .map(_faultFor)
      .where((fault) => fault != null)
      .cast<PrinterFault>();

  /// Throws `LabelPrinterException('Bluetooth is off')` when the adapter
  /// isn't on within 10 s, `'Not a supported Phomemo printer'` when the
  /// device lacks the Phomemo service or characteristics, and `'Printer
  /// not found'` for any BLE failure. On failure the link is closed.
  @override
  Future<void> connect() async {
    final session = ++_session;
    _latestConnect = session;
    if (_events.isClosed) {
      _events = StreamController<PhomemoEvent>.broadcast();
    }

    final problem = bleAdapterProblem(
      await waitForAdapterOn(_central, kBluetoothOnTimeout),
    );
    if (problem != null) throw LabelPrinterException(problem);
    // Overtaken while waiting: the link hasn't been touched, so there is
    // nothing to close.
    _ensureCurrent(session);

    StreamSubscription<List<int>>? sub;
    _device = _le;
    try {
      if (_serialPreferred) {
        final serial = await _connectSerial(session);
        if (serial != null) {
          _commit(serial.notify.notifications.listen(
            _onNotification,
            onError: (Object e) => bleLog('Phomemo BLE: serial error: $e'),
          ), serial.write, notifying: false);
          return;
        }
        _serialPreferred = false;
      }

      // The central connects without an MTU request (a refusal would fail
      // the connect). We ask for 247 ourselves below and ignore a refusal.
      try {
        await _device.connect(timeout: _kConnectTimeout);
      } on Object catch (e) {
        if (e is! BleException && e is! TimeoutException) rethrow;
        // LE out of reach (a dual-mode printer may stop answering on LE
        // once its classic side is in use): try the classic serial link.
        bleLog('Phomemo BLE: LE connect failed ($e), trying classic serial');
        await _le.disconnect();
        final serial = await _connectSerial(session);
        if (serial == null) rethrow;
        _serialPreferred = true;
        _commit(serial.notify.notifications.listen(
          _onNotification,
          onError: (Object e) => bleLog('Phomemo BLE: serial error: $e'),
        ), serial.write, notifying: false);
        return;
      }
      _ensureCurrent(session);

      try {
        final mtu = await _device.requestMtu(_kAndroidMtu);
        bleLog('Phomemo BLE: MTU=${mtu}B');
      } catch (e) {
        bleLog('Phomemo BLE: requestMtu failed: $e');
      }
      _ensureCurrent(session);

      var chars = await _device.discoverServices();
      _ensureCurrent(session);
      var (:write, :notify) = _findCharacteristics(chars);

      // Listen before enabling notifications so an answer that arrives
      // straight away isn't lost.
      sub = notify.notifications.listen(
        _onNotification,
        onError: (Object e) => bleLog('Phomemo BLE: notify error: $e'),
      );
      var notifying = true;
      try {
        await notify.setNotify(true).timeout(_kNotifyTimeout);
      } on Object catch (e) {
        if (e is! BleException && e is! TimeoutException) rethrow;
        // Print without status rather than not at all.
        notifying = false;
        bleLog('Phomemo BLE: notifications unavailable, printing blind: $e');
      }
      _ensureCurrent(session);

      // Refused status over LE (the M110 wants LE pairing, which Windows
      // can't do for it): its classic side takes the same bytes over a
      // serial link, once paired in Windows Settings.
      if (!notifying) {
        final serial = await _connectSerial(session);
        if (serial != null) {
          await sub.cancel();
          await _le.disconnect();
          _serialPreferred = true;
          _commit(serial.notify.notifications.listen(
            _onNotification,
            onError: (Object e) => bleLog('Phomemo BLE: serial error: $e'),
          ), serial.write, notifying: false);
          return;
        }
      }

      // A refused subscribe can take the link down with it (on Windows a
      // failed pairing attempt does). Connect once more and print blind.
      if (!_device.isConnected) {
        bleLog('Phomemo BLE: link dropped while connecting, reconnecting');
        notifying = false;
        await sub.cancel();
        sub = null;
        await _device.connect(timeout: _kConnectTimeout);
        _ensureCurrent(session);
        chars = await _device.discoverServices();
        _ensureCurrent(session);
        (write: write, notify: notify) = _findCharacteristics(chars);
        if (!_device.isConnected) {
          throw const BleException(kBleErrorNotConnected, 'link dropped');
        }
      }

      _commit(sub, write, notifying: notifying);
    } catch (e) {
      await _abandon(session, sub);
      if (e is LabelPrinterException) rethrow;
      if (e is BleException) {
        // Keep the platform's reason visible: on desktop it is the only
        // clue to why a printer the scan found can't be reached.
        bleLog('Phomemo BLE: connect failed: $e');
        throw LabelPrinterException('${_kNotFound.message} (${e.message})');
      }
      if (e is TimeoutException ||
          e is PlatformException) {
        bleLog('Phomemo BLE: connect failed: $e');
        throw _kNotFound;
      }
      rethrow;
    }
  }

  /// Prints [copies] (clamped to 1-[kPhomemoMaxCopies]) of [bitmap].
  ///
  /// Asks the printer for paper, cover and battery first (while
  /// [kPhomemoPrePrintStatusQuery] is on), and throws before sending any
  /// raster when it reports no labels or an open cover. A fatal fault
  /// later stops the writes and throws too. Returns the
  /// warnings (low battery) seen. Throws `'Printer connection lost'` when
  /// writes keep failing or the link goes down.
  @override
  Future<List<PrinterFault>> printLabel(
    LabelBitmap bitmap, {
    int copies = 1,
  }) async {
    final write = _writeChar;
    if (write == null) {
      throw StateError('PhomemoBlePrinter is not connected');
    }
    final session = _session;
    final count = copies.clamp(1, kPhomemoMaxCopies).toInt();
    final plan = planPhomemoM110Writes(
      bitmap,
      copies: count,
      chunkSize: min(kPhomemoChunkSize, _device.maxWritePayload),
    );

    // Watch the printer for the whole job, from the status queries on, so
    // faults and job-done events during the writes count too.
    final job = _PrintJob(count);
    final sub = _events.stream.listen(job.onEvent, onDone: job.onClosed);
    try {
      // 1. Pre-print check. No answer is fine: the printer may not answer.
      // The bench may turn it off: the queries share the media-type opcode
      // (see kPhomemoPrePrintStatusQuery).
      if (kPhomemoPrePrintStatusQuery) {
        const queries = [
          kPhomemoQueryPaper,
          kPhomemoQueryCover,
          kPhomemoQueryBattery,
        ];
        for (var i = 0; i < queries.length; i++) {
          await _send(write, queries[i], session, job);
          await Future<void>.delayed(
            i < queries.length - 1 ? _kQueryGap : _kQueryAnswerWait,
          );
          job.throwIfFatal();
        }
      }

      // 2. The label(s), paced as the plan says.
      for (final step in plan) {
        await _send(write, step.bytes, session, job);
        await Future<void>.delayed(step.pauseAfter);
        job.throwIfFatal();
      }

      // 3. Wait for the printer to finish before anyone disconnects:
      // vivier found that closing the link early stops the print. Reaching
      // the timeout counts as printed, since the M110 may never send
      // job done.
      await job.waitForDone(kPhomemoDoneTimeout * count);
      job.throwIfFatal();
      if (!job.allDone && (session != _session || !_device.isConnected)) {
        throw _kConnectionLost;
      }

      // 4. Job done comes before the label is fed out to the tear-off edge;
      // keep the link open while it feeds.
      // Without notifications job done never comes: the timeout above
      // stands in for it, and the label still needs time to feed out.
      if (job.allDone || !_notifying) {
        await Future<void>.delayed(kPhomemoAfterDoneFeedPause);
      }
      return job.warnings;
    } finally {
      job.dispose();
      await sub.cancel();
    }
  }

  /// Closes the link. Never throws; safe to call more than once, before
  /// [connect], and while [connect] or [printLabel] is running.
  @override
  Future<void> disconnect() async {
    _session++;
    final sub = _notifySub;
    _notifySub = null;
    _writeChar = null;
    try {
      await sub?.cancel();
    } catch (e) {
      bleLog('Phomemo BLE: cancel notify failed: $e');
    }
    if (!_events.isClosed) unawaited(_events.close());
    await _closeLink();
  }

  /// Writes [bytes], retrying while the printer pushes back.
  Future<void> _send(
    BleCharacteristic c,
    List<int> bytes,
    int session,
    _PrintJob job,
  ) async {
    for (var retry = 0; ; retry++) {
      if (session != _session || !_device.isConnected) {
        bleLog('Phomemo BLE: link down before write');
        throw _kConnectionLost;
      }
      try {
        await c.write(
          bytes,
          withoutResponse: _writeWithoutResponse,
          timeout: _kWriteTimeout,
        );
        return;
      } on Exception catch (e) {
        if (retry >= _kWriteRetries || _isTimeout(e)) {
          bleLog('Phomemo BLE: write failed after $retry retries: $e');
          throw _kConnectionLost;
        }
      }
      await Future<void>.delayed(_kWriteRetryDelay);
      job.throwIfFatal();
    }
  }

  void _onNotification(List<int> value) {
    final hex = value.map((b) => b.toRadixString(16).padLeft(2, '0'));
    bleLog('Phomemo BLE: notify ${hex.join(' ')}');
    final event = parsePhomemoNotification(value);
    if (event == null || _events.isClosed) return;
    _events.add(event);
  }

  /// Throws when a [disconnect] or a newer [connect] overtook [session].
  /// Makes the connection just set up the current one. Synchronous from
  /// the caller's last session check, so a disconnect() can't slip in.
  void _commit(
    StreamSubscription<List<int>>? sub,
    BleCharacteristic write, {
    required bool notifying,
  }) {
    final previous = _notifySub;
    _notifySub = sub;
    _writeChar = write;
    // Blind, a write without response that the printer refuses (it wants
    // pairing, say) is lost without a word; with response it fails, and
    // Windows can pair and retry.
    _writeWithoutResponse = write.properties.writeWithoutResponse &&
        (notifying || !write.properties.write);
    _notifying = notifying;
    unawaited(previous?.cancel());
    bleLog(
      'Phomemo BLE: connected${usingClassicSerial ? ' (classic serial)' : ''}. '
      'MTU=${_device.mtu}B, '
      'write ${_writeWithoutResponse ? 'without' : 'with'} response',
    );
  }

  /// Opens the printer's classic Bluetooth serial link where the platform
  /// has one, and makes it [_device]. Null (with [_device] left alone)
  /// when there is none or it can't be opened.
  Future<({BleCharacteristic write, BleCharacteristic notify})?>
      _connectSerial(int session) async {
    final serial = _central.classicSerialPeripheral(
      _remoteId,
      serviceUuid: kPhomemoServiceUuid,
      writeUuid: kPhomemoWriteUuid,
      notifyUuid: kPhomemoNotifyUuid,
    );
    if (serial == null) return null;
    try {
      await serial.connect(timeout: _kConnectTimeout);
      _ensureCurrent(session);
      final found = _findCharacteristics(await serial.discoverServices());
      _ensureCurrent(session);
      _device = serial;
      return found;
    } on LabelPrinterException {
      await serial.disconnect();
      rethrow;
    } on Object catch (e) {
      if (e is! BleException && e is! TimeoutException) rethrow;
      bleLog('Phomemo BLE: classic serial unavailable: $e');
      await serial.disconnect();
      return null;
    }
  }

  void _ensureCurrent(int session) {
    if (session != _session) throw _kNotFound;
  }

  /// Cleans up after a failed [connect]. The link is closed only when no
  /// newer [connect] has started, since that one owns it now.
  Future<void> _abandon(int session, StreamSubscription<List<int>>? sub) async {
    try {
      await sub?.cancel();
    } catch (e) {
      bleLog('Phomemo BLE: cancel notify failed: $e');
    }
    if (session == _latestConnect) await _closeLink();
  }

  /// Also cancels a connect that is still in progress. Never throws.
  Future<void> _closeLink() => _device.disconnect();
}

/// The Phomemo service's write and notify characteristics in [chars].
/// Throws `'Not a supported Phomemo printer'` when either is missing or
/// can't be written to or notify.
({BleCharacteristic write, BleCharacteristic notify}) _findCharacteristics(
  List<BleCharacteristic> chars,
) {
  final write = findCharacteristic(
    chars,
    kPhomemoServiceUuid,
    kPhomemoWriteUuid,
  );
  final notify = findCharacteristic(
    chars,
    kPhomemoServiceUuid,
    kPhomemoNotifyUuid,
  );
  if (write == null || notify == null) throw _kNotSupported;
  if (!write.properties.canWrite || !notify.properties.canNotify) {
    throw _kNotSupported;
  }
  return (write: write, notify: notify);
}

/// A write that ran out of time: not retried, since it may have reached
/// the printer.
bool _isTimeout(Exception e) =>
    e is TimeoutException || (e is BleException && e.code == kBleErrorTimeout);

PrinterFault? _faultFor(PhomemoEvent event) => switch (event) {
  PhomemoEvent.jobDone => null,
  PhomemoEvent.noLabels => PrinterFault.noLabels,
  PhomemoEvent.lowBattery => PrinterFault.lowBattery,
};

/// What the printer has said during one [PhomemoBlePrinter.printLabel].
/// Nothing here throws on its own: a fatal fault is stored and only
/// thrown by [throwIfFatal], so an event after the job ends is harmless.
class _PrintJob {
  _PrintJob(this._copies);

  final int _copies;
  int _done = 0;
  bool _closed = false;
  PrinterFault? _fatal;
  final List<PrinterFault> warnings = [];
  Completer<void>? _waiter;
  Timer? _timer;

  bool get allDone => _done >= _copies;

  bool get _finished => allDone || _fatal != null || _closed;

  void onEvent(PhomemoEvent event) {
    if (event == PhomemoEvent.jobDone) {
      _done++;
    } else if (_faultFor(event) case final fault?) {
      if (isFatalPrinterFault(fault)) {
        _fatal ??= fault;
      } else if (!warnings.contains(fault)) {
        warnings.add(fault);
      }
    }
    _wake();
  }

  /// The event stream ended: the printer was disconnected.
  void onClosed() {
    _closed = true;
    _wake();
  }

  /// Completes when every copy is done, a fatal fault arrives, the link
  /// closes, or [timeout] passes. Never completes with an error.
  Future<void> waitForDone(Duration timeout) {
    if (_finished) return Future<void>.value();
    final waiter = _waiter = Completer<void>();
    _timer = Timer(timeout, () {
      if (!waiter.isCompleted) waiter.complete();
    });
    return waiter.future;
  }

  void throwIfFatal() {
    final fault = _fatal;
    if (fault != null) {
      throw LabelPrinterException(printerFaultMessage(fault), fault: fault);
    }
  }

  void dispose() {
    _timer?.cancel();
    _timer = null;
    final waiter = _waiter;
    if (waiter != null && !waiter.isCompleted) waiter.complete();
  }

  void _wake() {
    final waiter = _waiter;
    if (_finished && waiter != null && !waiter.isCompleted) {
      waiter.complete();
    }
  }
}
