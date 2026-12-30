import 'dart:async';

import 'package:ccrlogger/analyzer/bridge/bridge_protocol.dart';
import 'package:ccrlogger/analyzer/bridge/record_to_analysis.dart';
import 'package:ccrlogger/analyzer/ok_logger.dart';
import 'package:ccrlogger/analyzer/ok_press_coordinator.dart';
import 'package:ccrlogger/data/db/gas_analyses_dao.dart';
import 'package:flutter_test/flutter_test.dart';

class _Logger implements OkLogger {
  final _sent = StreamController<OkLogResult>.broadcast(sync: true);

  @override
  OkSetup Function()? setupProvider;

  @override
  Stream<OkLogResult> get results => _sent.stream;

  void send(OkLogResult r) => _sent.add(r);
}

const OkSetup _setup = (
  setup: LogOnOkSetup(cylinderId: 'c1', fillPressureBar: 210, notes: 'left'),
  copies: 2,
);
const OkSetup _residualSetup = (
  setup: LogOnOkSetup(residual: true),
  copies: 1,
);

const TakenFields _taken = (cylinderId: 'c1', pressure: 210.0, notes: 'left');

OkLogResult _result({
  bool complete = true,
  FeedbackCode? code,
  String? id = 'a1',
  OkSetup? setup = _setup,
}) =>
    OkLogResult(
      code: code ?? (complete ? FeedbackCode.saved : FeedbackCode.check),
      text: complete ? 'EAN32' : 'MISMATCH',
      analysisId: id,
      complete: complete,
      setupUsed: setup,
    );

GasAnalysis _stored({required bool residual}) => GasAnalysis.fromNew(
      'a1',
      NewGasAnalysis(
        analysedAt: DateTime(2026, 12, 30),
        o2Percent: 32,
        hePercent: 0,
        stable: true,
        isResidual: residual,
      ),
    );

/// A coordinator with callbacks that write down what it asked for, in order.
class _Form {
  final calls = <String>[];
  final putBack = <TakenFields>[];
  final residuals = <GasAnalysis>[];
  Future<GasAnalysis?> Function(String id) read = (_) async => null;

  OkSetup setup() => _setup;

  late final ok = OkPressCoordinator(
    setup: setup,
    putBack: (t) {
      calls.add('putBack');
      putBack.add(t);
    },
    changed: () => calls.add('changed'),
    logChanged: () => calls.add('logChanged'),
    readStored: (id) => read(id),
    residualSaved: residuals.add,
  );
}

void main() {
  late _Form form;
  late _Logger logger;

  setUp(() {
    form = _Form();
    logger = _Logger();
    form.ok.bind(logger);
    form.calls.clear();
  });

  group('bind', () {
    test('gives the logger the form\'s setup, and null takes it away', () {
      expect(form.ok.bound, isTrue);
      expect(logger.setupProvider!(), _setup);
      form.ok.bind(null);
      expect(form.ok.bound, isFalse);
      expect(logger.setupProvider, isNull);
      expect(form.calls, ['changed']);
    });

    test('the same logger again changes nothing', () {
      logger.send(_result());
      form.calls.clear();
      form.ok.bind(logger);
      expect(form.calls, isEmpty);
      expect(form.ok.result, isNotNull);
    });

    test('a new logger starts a new run and the old one is not heard', () {
      logger.send(_result(complete: false));
      form.ok.bind(_Logger());
      expect(form.ok.result, isNull);
      form.ok.useUpTaken();
      expect(form.putBack, isEmpty, reason: 'the old press took nothing now');
      logger.send(_result());
      expect(form.ok.result, isNull);
    });

    test('leaves the setup of a form that took the logger over', () {
      final next = _Form();
      next.ok.bind(logger);
      form.ok.dispose();
      expect(logger.setupProvider, isNotNull);
      next.ok.dispose();
      expect(logger.setupProvider, isNull);
    });
  });

  group('a press', () {
    test('saved complete uses up its fields before the form is told', () {
      logger.send(_result());
      expect(form.putBack, [_taken]);
      expect(form.calls, ['putBack', 'changed', 'logChanged']);
      form.ok.useUpTaken();
      expect(form.putBack, hasLength(1), reason: 'used up only once');
    });

    test('that needs sign-off keeps its fields until the sign-off', () {
      final r = _result(complete: false);
      logger.send(r);
      expect(form.ok.result, same(r));
      expect(form.calls, ['changed', 'logChanged']);
      form.ok.useUpTaken();
      expect(form.putBack, [_taken]);
    });

    test('that saved nothing does not reload the log', () {
      logger.send(_result(complete: false, id: null, setup: null));
      expect(form.calls, ['changed']);
      form.ok.useUpTaken();
      expect(form.putBack, isEmpty);
    });

    test('replaces the result and the fields of the press before', () {
      logger.send(_result(complete: false));
      logger.send(_result(complete: false, id: 'a2', setup: _residualSetup));
      expect(form.ok.result?.analysisId, 'a2');
      form.ok.useUpTaken();
      expect(form.putBack, [(cylinderId: null, pressure: null, notes: '')]);
    });

    test('after dispose is not heard', () {
      form.ok.dispose();
      logger.send(_result());
      expect(form.calls, isEmpty);
      expect(form.ok.result, isNull);
    });
  });

  group('a residual press', () {
    Future<void> press() async {
      logger.send(_result(setup: _residualSetup));
      await pumpEventQueue();
    }

    test('passes on the entry as stored', () async {
      form.read = (_) async => _stored(residual: true);
      await press();
      expect(form.residuals.single.o2Percent, 32);
    });

    test('stored as a plain analysis, gone or unreadable passes nothing',
        () async {
      form.read = (_) async => _stored(residual: false);
      await press();
      form.read = (_) async => null;
      await press();
      form.read = (_) async => throw StateError('no database');
      await press();
      expect(form.residuals, isEmpty);
    });

    test('read back after dispose passes nothing', () async {
      final read = Completer<GasAnalysis?>();
      form.read = (_) => read.future;
      await press();
      form.ok.dispose();
      read.complete(_stored(residual: true));
      await pumpEventQueue();
      expect(form.residuals, isEmpty);
    });
  });

  group('edit', () {
    test('needs a saved entry, and runs one at a time', () {
      expect(form.ok.beginEdit(), isNull);
      logger.send(_result(complete: false, id: null));
      expect(form.ok.beginEdit(), isNull);
      expect(form.ok.editing, isFalse);

      final r = _result();
      logger.send(r);
      form.calls.clear();
      expect(form.ok.beginEdit(), same(r));
      expect(form.ok.editing, isTrue);
      expect(form.ok.beginEdit(), isNull);
      expect(form.calls, ['changed']);
      form.ok.endEdit();
      expect(form.ok.editing, isFalse);
      expect(form.calls, ['changed', 'changed']);
    });

    test('ending after dispose tells nobody', () {
      logger.send(_result());
      form.ok.beginEdit();
      form.ok.dispose();
      form.calls.clear();
      form.ok.endEdit();
      expect(form.calls, isEmpty);
    });

    test('an entry that is gone drops its own result, not a newer one', () {
      final first = _result();
      logger.send(first);
      final second = _result(id: 'a2');
      logger.send(second);
      form.ok.entryGone(first);
      expect(form.ok.result, same(second));
      form.ok.entryGone(second);
      expect(form.ok.result, isNull);
    });

    test('a sign-off makes the result complete, with the entry\'s mix', () {
      final r = _result(complete: false);
      logger.send(r);
      form.ok.signedOff(r, 'EAN50');
      final after = form.ok.result!;
      expect(after.complete, isTrue);
      expect(after.code, FeedbackCode.saved);
      expect(after.text, 'EAN50');
      expect(after.analysisId, 'a1');
      expect(after.setupUsed, _setup);
    });

    test('a sign-off keeps "printed" when the label did print', () {
      final r = _result(complete: false, code: FeedbackCode.printed);
      logger.send(r);
      form.ok.signedOff(r, 'EAN32');
      expect(form.ok.result!.code, FeedbackCode.printed);
    });
  });
}
