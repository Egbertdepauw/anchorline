/// Status, line and dispose behaviour each transport had before they shared a
/// base (#498), including where they differ from each other.
library;

import 'dart:io';

import 'package:ccrlogger/analyzer/bridge/bridge_link.dart';
import 'package:ccrlogger/analyzer/transport/analyzer_transport.dart';
import 'package:ccrlogger/analyzer/transport/android_usb_transport.dart';
import 'package:ccrlogger/analyzer/transport/ble_bridge_transport.dart';
import 'package:ccrlogger/analyzer/transport/demo_transport.dart';
import 'package:ccrlogger/analyzer/transport/desktop_serial_transport.dart';
import 'package:ccrlogger/analyzer/transport/usb_device_selection.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../_helpers/fake_bridge_link.dart';
import 'android_usb_transport_test.dart' show FakeUsbSerialPlatform;

const _hello =
    'HELLO proto=1 fw=0.1.0 bridge=a0b1c2d3e4f5 epoch=1a2b3c4d boot=7 '
    'up=123456 solo=1 rec=off vbus=off batt=3987 pending=0';

const _solo = UsbDeviceInfo(
  deviceName: '/dev/bus/usb/001/004',
  vendorId: 0x1234,
  productId: 0x0001,
  interfaceClasses: [kUsbClassCdcComm, kUsbClassCdcData],
);

/// Lets queued stream events arrive.
Future<void> _settle() => Future<void>.delayed(Duration.zero);

/// Records a transport's streams, and whether they were closed.
class _Seen {
  _Seen(AnalyzerTransport t) {
    t.statusChanges.listen(statuses.add, onDone: () => statusDone = true);
    t.lines.listen(lines.add, onDone: () => linesDone = true);
  }

  final statuses = <AnalyzerConnectionStatus>[];
  final lines = <String>[];
  bool statusDone = false;
  bool linesDone = false;
}

void main() {
  test('Demo: dispose disconnects, closes both streams, and can repeat',
      () async {
    final t = DemoAnalyzerTransport();
    final seen = _Seen(t);
    await t.connect();
    await t.connect();
    await t.dispose();
    await t.dispose();
    await _settle();
    t.emitSample(); // a late sample is dropped, not thrown

    expect(seen.statuses, [
      AnalyzerConnectionStatus.connecting,
      AnalyzerConnectionStatus.connected,
      AnalyzerConnectionStatus.disconnected,
    ]);
    expect(seen.lines, isEmpty);
    expect(seen.statusDone, isTrue);
    expect(seen.linesDone, isTrue);
    expect(t.errorMessage, isNull);
  });

  test('Android USB: dispose from an error reports disconnected, closes both '
      'streams, and can repeat', () async {
    final p = FakeUsbSerialPlatform();
    final t = AndroidUsbTransport(platform: p);
    final seen = _Seen(t);
    await t.connect();
    await t.dispose();
    await t.dispose();
    await _settle();

    expect(seen.statuses, [
      AnalyzerConnectionStatus.connecting,
      AnalyzerConnectionStatus.error,
      AnalyzerConnectionStatus.disconnected,
    ]);
    expect(t.errorMessage, isNull);
    expect(seen.statusDone, isTrue);
    expect(seen.linesDone, isTrue);
  });

  test('Android USB: a second failure repeats the error status', () async {
    final p = FakeUsbSerialPlatform(
      devices: [_solo],
      openError: PlatformException(code: 'X', message: 'open failed'),
    );
    final t = AndroidUsbTransport(platform: _ErrorOnListen(p));
    final seen = _Seen(t);
    await t.connect();
    await _settle();

    expect(seen.statuses, [
      AnalyzerConnectionStatus.connecting,
      AnalyzerConnectionStatus.error,
      AnalyzerConnectionStatus.error,
    ]);
    await t.dispose();
  });

  test('Desktop serial: dispose keeps the error text, closes both streams, '
      'and can repeat', () async {
    final t = DesktopSerialTransport(
        portPath: Platform.isWindows ? 'COM250' : '/dev/cu.no-such-port');
    final seen = _Seen(t);
    await t.connect();
    final message = t.errorMessage;
    await t.dispose();
    await t.dispose();
    await _settle();

    expect(seen.statuses, [
      AnalyzerConnectionStatus.connecting,
      AnalyzerConnectionStatus.error,
    ]);
    expect(message, startsWith('Could not open the analyzer port.'));
    expect(t.errorMessage, message);
    expect(seen.statusDone, isTrue);
    expect(seen.linesDone, isTrue);
  }, skip: !(Platform.isMacOS || Platform.isLinux || Platform.isWindows));

  test('Bridge: a status is reported once, and the error text stays after '
      'disconnect', () async {
    final link = FakeBridgeLink();
    final t = BleBridgeTransport(
        link: link, recording: () => false, vbusOn: () => false);
    final seen = _Seen(t);
    final done = t.connect();
    await _settle();
    link.pushLine(_hello);
    await done;
    link.pushState(BridgeLinkState.connecting);
    link.pushState(BridgeLinkState.connecting);
    link.pushState(BridgeLinkState.connected);
    link.pushLine(_hello.replaceFirst('proto=1', 'proto=2'));
    link.pushLine(_hello.replaceFirst('proto=1', 'proto=2'));
    await _settle();
    await t.disconnect();
    await _settle();

    expect(seen.statuses, [
      AnalyzerConnectionStatus.connecting,
      AnalyzerConnectionStatus.connected,
      AnalyzerConnectionStatus.connecting,
      AnalyzerConnectionStatus.error,
      AnalyzerConnectionStatus.disconnected,
    ]);
    expect(t.errorMessage, startsWith('Bridge firmware speaks protocol 2.'));
    await t.dispose();
  });

  test('Bridge: dispose closes all four streams once and the link, and '
      'connect afterwards does nothing', () async {
    final link = FakeBridgeLink();
    final t = BleBridgeTransport(
        link: link, recording: () => false, vbusOn: () => false);
    final seen = _Seen(t);
    var messagesDone = false;
    var bridgeDone = false;
    t.messages.listen((_) {}, onDone: () => messagesDone = true);
    t.bridgeChanges.listen((_) {}, onDone: () => bridgeDone = true);
    await t.dispose();
    await t.dispose();
    await t.connect();
    await _settle();

    expect(seen.statuses, isEmpty);
    expect(t.status, AnalyzerConnectionStatus.disconnected);
    expect(seen.statusDone, isTrue);
    expect(seen.linesDone, isTrue);
    expect(messagesDone, isTrue);
    expect(bridgeDone, isTrue);
  });
}

/// Reports a read error as soon as the transport listens, so that a failing
/// open is the second failure of the session.
class _ErrorOnListen implements UsbSerialPlatform {
  _ErrorOnListen(this._inner);

  final FakeUsbSerialPlatform _inner;

  @override
  Future<List<UsbDeviceInfo>> listDevices() => _inner.listDevices();

  @override
  Future<bool> requestPermission(String deviceName) =>
      _inner.requestPermission(deviceName);

  @override
  Future<void> open(String deviceName, {required int baudRate}) async {
    await _settle();
    return _inner.open(deviceName, baudRate: baudRate);
  }

  @override
  Future<void> close() => _inner.close();

  @override
  Stream<UsbSerialEvent> get events => Stream.error(StateError('read'));
}
