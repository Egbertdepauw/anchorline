import 'dart:async';

import 'package:ccrlogger/data/db/database.dart';
import 'package:ccrlogger/data/db/dive_annotations_dao.dart';
import 'package:ccrlogger/data/db/equipment_dao.dart';
import 'package:ccrlogger/ui/notifiers/buddies_notifier.dart';
import 'package:ccrlogger/ui/notifiers/equipment_notifiers.dart';
import 'package:ccrlogger/ui/notifiers/sites_notifier.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

/// The change stream and the list read every fake DAO below hands out, so one
/// set of tests can drive all six notifiers.
class _Source {
  final changes = StreamController<void>();
  int reads = 0;
  bool failing = false;

  /// While set, a read waits for it, so a test can act mid-read.
  Completer<void>? gate;

  Future<List<T>> read<T>() async {
    reads++;
    await gate?.future;
    if (failing) throw StateError('read failed');
    return <T>[];
  }
}

class _FakeEquipmentDao extends Fake implements EquipmentDao {
  final _Source source;
  _FakeEquipmentDao(this.source);

  @override
  Stream<void> watchDiveComputers() => source.changes.stream;
  @override
  Stream<void> watchOxygenCells() => source.changes.stream;
  @override
  Stream<void> watchScrubberSessions() => source.changes.stream;
  @override
  Stream<void> watchCylinders() => source.changes.stream;

  @override
  Future<List<DiveComputer>> listDiveComputers() => source.read();
  @override
  Future<List<OxygenCell>> listCells() => source.read();
  @override
  Future<List<ScrubberSession>> listScrubberSessions() => source.read();
  @override
  Future<List<Cylinder>> listCylinders() => source.read();
}

class _FakeAnnotationsDao extends Fake implements DiveAnnotationsDao {
  final _Source source;
  _FakeAnnotationsDao(this.source);

  @override
  Stream<void> watchChanges() => source.changes.stream;
  @override
  Future<List<BuddyStat>> buddyStats() => source.read();
  @override
  Future<List<SiteStat>> siteStats() => source.read();
}

typedef _Subject = ({
  ChangeNotifier notifier,
  Future<void> Function() load,
  bool Function()? loading,
});

_Subject _computers(_Source s) {
  final n = DiveComputersNotifier(_FakeEquipmentDao(s));
  return (notifier: n, load: n.load, loading: () => n.loading);
}

_Subject _cells(_Source s) {
  final n = CellsNotifier(_FakeEquipmentDao(s));
  return (notifier: n, load: n.load, loading: () => n.loading);
}

_Subject _scrubbers(_Source s) {
  final n = ScrubberSessionsNotifier(_FakeEquipmentDao(s));
  return (notifier: n, load: n.load, loading: null);
}

_Subject _cylinders(_Source s) {
  final n = CylindersNotifier(_FakeEquipmentDao(s));
  return (notifier: n, load: n.load, loading: null);
}

_Subject _buddies(_Source s) {
  final n = BuddiesNotifier(_FakeAnnotationsDao(s));
  return (notifier: n, load: n.load, loading: null);
}

_Subject _sites(_Source s) {
  final n = SitesNotifier(_FakeAnnotationsDao(s));
  return (notifier: n, load: n.load, loading: null);
}

void main() {
  const subjects = <String, _Subject Function(_Source)>{
    'computers': _computers,
    'cells': _cells,
    'scrubber sessions': _scrubbers,
    'cylinders': _cylinders,
    'buddies': _buddies,
    'sites': _sites,
  };
  const withLoadingFlag = {'computers', 'cells'};

  for (final MapEntry(key: name, value: create) in subjects.entries) {
    group(name, () {
      late _Source source;
      late _Subject subject;
      late int notified;

      setUp(() {
        source = _Source();
        subject = create(source);
        notified = 0;
        subject.notifier.addListener(() => notified++);
      });

      test('reloads and notifies when the table changes', () async {
        source.changes.add(null);
        await pumpEventQueue();

        expect(source.reads, 1);
        // Notifiers with a loading flag also announce the start of the read.
        expect(notified, subject.loading == null ? 1 : 2);
        subject.notifier.dispose();
      });

      test('a failing read or watch stream does not end the watch', () async {
        source.failing = true;
        source.changes.add(null);
        await pumpEventQueue();
        source.changes.addError(StateError('connection closed'));
        await pumpEventQueue();
        source.failing = false;
        source.changes.add(null);
        await pumpEventQueue();

        expect(source.reads, 2);
        subject.notifier.dispose();
      });

      test('load() passes a read error on to its caller', () async {
        source.failing = true;
        await expectLater(subject.load(), throwsStateError);
        subject.notifier.dispose();
      });

      test('dispose cancels the watch and drops a read in flight', () async {
        source.gate = Completer<void>();
        final pending = subject.load();
        final before = notified;
        subject.notifier.dispose();
        source.gate!.complete();
        await pending;
        await subject.load();

        expect(source.changes.hasListener, isFalse);
        expect(source.reads, 1);
        expect(notified, before);
      });

      if (!withLoadingFlag.contains(name)) return;
      test('loading is true during a read and false after it fails', () async {
        final loading = subject.loading!;
        source
          ..failing = true
          ..gate = Completer<void>();
        source.changes.add(null);
        await pumpEventQueue();
        expect(loading(), isTrue);

        final before = notified;
        source.gate!.complete();
        await pumpEventQueue();
        expect(loading(), isFalse);
        // The screen shows a spinner until it is told to rebuild.
        expect(notified, before + 1);
        subject.notifier.dispose();
      });
    });
  }
}
