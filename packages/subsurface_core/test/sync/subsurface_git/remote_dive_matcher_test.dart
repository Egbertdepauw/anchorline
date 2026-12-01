import 'package:subsurface_core/sync/subsurface_git/remote_dive_matcher.dart';
import 'package:test/test.dart';

const _t = 1700000000;

LocalDiveKey _local(String id,
        {String? vendor = 'Shearwater',
        int serial = 1234,
        int at = _t,
        bool deleted = false}) =>
    LocalDiveKey(
        id: id, vendor: vendor, serial: serial, startTime: at, deleted: deleted);

({int startTime, List<RemoteRecording> recordings}) _remote(
        {String? vendor = 'Shearwater', int serial = 1234, int at = _t}) =>
    (
      startTime: at,
      recordings: [RemoteRecording(vendor: vendor, serial: serial)]
    );

Map<String, RemoteMatch> _run(List<LocalDiveKey> l,
        List<({int startTime, List<RemoteRecording> recordings})> r) =>
    matchRemoteDives(locals: l, remotes: r);

void _matched(RemoteMatch m, int index) {
  expect(m, isA<Matched>());
  expect((m as Matched).index, index);
}

void main() {
  test('effectiveVendor: null is Shearwater on a download, unknown on a copy',
      () {
    expect(effectiveVendor(null, 1), 'Shearwater');
    expect(effectiveVendor(null, -1), isNull);
    expect(effectiveVendor('Suunto', -1), 'Suunto');
  });
  test('exact match', () {
    _matched(_run([_local('a')], [_remote()])['a']!, 0);
  });
  test('40 s apart matches', () {
    _matched(_run([_local('a')], [_remote(at: _t + 40)])['a']!, 0);
  });
  test('61 s apart does not', () {
    expect(_run([_local('a')], [_remote(at: _t + 61)])['a'], isA<NoMatch>());
  });
  test('60 s apart matches, 60 s earlier too', () {
    _matched(_run([_local('a')], [_remote(at: _t + 60)])['a']!, 0);
    _matched(_run([_local('a')], [_remote(at: _t - 60)])['a']!, 0);
  });
  test('the second recording in a folder matches', () {
    final r = (startTime: _t, recordings: [
      const RemoteRecording(vendor: 'Shearwater', serial: 999),
      const RemoteRecording(vendor: 'Shearwater', serial: 1234),
    ]);
    _matched(_run([_local('a')], [r])['a']!, 0);
  });
  test('a different serial does not match', () {
    expect(_run([_local('a')], [_remote(serial: 5)])['a'], isA<NoMatch>());
  });
  test('two remotes 40 s apart, each with its exact local: both Matched to '
      'their own', () {
    final res = _run([
      _local('a'),
      _local('b', at: _t + 40)
    ], [
      _remote(),
      _remote(at: _t + 40)
    ]);
    _matched(res['a']!, 0);
    _matched(res['b']!, 1);
  });
  test('two remotes within tolerance of one local: Ambiguous', () {
    final res = _run([_local('a')], [_remote(at: _t + 20), _remote(at: _t - 20)]);
    expect(res['a'], isA<Ambiguous>());
  });
  test('two exact remotes for one local: Ambiguous', () {
    expect(_run([_local('a')], [_remote(), _remote()])['a'], isA<Ambiguous>());
  });
  test('exact beats tolerance', () {
    _matched(_run([_local('a')], [_remote(at: _t + 20), _remote()])['a']!, 1);
  });
  test('two locals on one remote: both Ambiguous', () {
    final res = _run([_local('a'), _local('b')], [_remote()]);
    expect(res['a'], isA<Ambiguous>());
    expect(res['b'], isA<Ambiguous>());
  });
  test('the same with one deleted: both Ambiguous', () {
    final res = _run([_local('a'), _local('b', deleted: true)], [_remote()]);
    expect(res['a'], isA<Ambiguous>());
    expect(res['b'], isA<Ambiguous>());
  });
  test('a deleted local within tolerance of the live one\'s remote: both '
      'Ambiguous', () {
    final res =
        _run([_local('a'), _local('b', at: _t + 40, deleted: true)], [_remote()]);
    expect(res['a'], isA<Ambiguous>());
    expect(res['b'], isA<Ambiguous>());
  });
  test('a deleted local alone, within tolerance: Matched', () {
    _matched(
        _run([_local('a', deleted: true)], [_remote(at: _t + 40)])['a']!, 0);
  });
  test('one local exact and another within tolerance on the same remote: '
      'both Ambiguous', () {
    final res = _run([_local('a'), _local('b', at: _t + 30)], [_remote()]);
    expect(res['a'], isA<Ambiguous>());
    expect(res['b'], isA<Ambiguous>());
  });
  test('a local that is Ambiguous over several remotes claims them', () {
    final res = _run([
      _local('a'),
      _local('b', at: _t + 100)
    ], [
      _remote(at: _t + 10),
      _remote(at: _t - 10),
      _remote(at: _t + 100 - 10)
    ]);
    expect(res['a'], isA<Ambiguous>());
    _matched(res['b']!, 2);
    // b is within tolerance of both remotes a is Ambiguous over
    final res2 = _run([
      _local('a'),
      _local('b', at: _t + 30)
    ], [
      _remote(at: _t + 10),
      _remote(at: _t - 10),
    ]);
    expect(res2['a'], isA<Ambiguous>());
    expect(res2['b'], isA<Ambiguous>());
  });
  test('serial 0 or no vendor, 1 s apart: NoMatch', () {
    expect(
        _run([_local('a', serial: 0)], [_remote(serial: 0, at: _t + 1)])['a'],
        isA<NoMatch>());
    expect(
        _run([_local('a')], [_remote(vendor: null, at: _t + 1)])['a'],
        isA<NoMatch>());
  });
  test('no serial on either side, same vendor: exact candidates stay best, the '
      'others NoMatch', () {
    final res = _run([
      _local('a', serial: 0)
    ], [
      _remote(serial: 0, at: _t + 1),
      _remote(serial: 0),
    ]);
    _matched(res['a']!, 1);
    expect(
        _run([_local('a', serial: 0, vendor: null)],
            [_remote(serial: 0, at: _t + 60)])['a'],
        isA<NoMatch>());
  });
  test('neither side has a vendor, 1 s apart: NoMatch', () {
    expect(
        _run([_local('a', vendor: null)],
            [_remote(vendor: null, at: _t + 1)])['a'],
        isA<NoMatch>());
  });
  test('serial 0 or no vendor in the same second still matches', () {
    _matched(_run([_local('a', serial: 0)], [_remote(serial: 0)])['a']!, 0);
    _matched(_run([_local('a')], [_remote(vendor: null)])['a']!, 0);
  });
  test('a local without a vendor matches a vendor 1 s apart', () {
    _matched(
        _run([_local('a', vendor: null)], [_remote(at: _t + 1)])['a']!, 0);
  });
  test('decimal serial stored as hex reading matches', () {
    final res = _run([
      _local('a', vendor: 'Heinrichs Weikamp OSTC', serial: 0x1234567)
    ], [
      _remote(vendor: 'Heinrichs Weikamp OSTC', serial: 1234567, at: _t + 5)
    ]);
    _matched(res['a']!, 0);
  });
  test('decimal serial stored as hex reading matches at the same second', () {
    final res = _run([
      _local('a', vendor: 'Heinrichs Weikamp OSTC', serial: 0x1234567)
    ], [
      _remote(vendor: 'Heinrichs Weikamp OSTC', serial: 1234567)
    ]);
    _matched(res['a']!, 0);
  });
  test('different vendor, same serial, same second: Matched', () {
    _matched(_run([_local('a')], [_remote(vendor: 'Perdix')])['a']!, 0);
  });
  test('the same 1 s apart: NoMatch', () {
    expect(
        _run([_local('a')], [_remote(vendor: 'Perdix', at: _t + 1)])['a'],
        isA<NoMatch>());
  });
  test('every local id has a result, deleted ones too', () {
    final res = _run([_local('a', deleted: true), _local('b', serial: 7)], []);
    expect(res.keys, {'a', 'b'});
  });

  test('an Ambiguous local claims its remotes: a at 100, b at 160, remotes at '
      '70 and 130', () {
    final res = _run([_local('a', at: 100), _local('b', at: 160)],
        [_remote(at: 70), _remote(at: 130)]);
    expect(res['a'], isA<Ambiguous>());
    expect(res['b'], isA<Ambiguous>());
  });

  group('one folder, several recordings', () {
    ({int startTime, List<RemoteRecording> recordings}) folder(
            List<RemoteRecording> r,
            {int at = _t + 1}) =>
        (startTime: at, recordings: r);

    test('vendor of one recording and serial of another do not combine', () {
      final res = _run([
        _local('a')
      ], [
        folder([
          const RemoteRecording(vendor: 'Shearwater', serial: 999),
          const RemoteRecording(vendor: 'Perdix', serial: 1234),
        ])
      ]);
      expect(res['a'], isA<NoMatch>());
    });
    test('the serial forms come from the recording, not the first one', () {
      final res = _run([
        _local('a', vendor: 'Heinrichs Weikamp OSTC', serial: 0x1234567)
      ], [
        folder([
          const RemoteRecording(vendor: 'Shearwater', serial: 1234567),
          const RemoteRecording(
              vendor: 'Heinrichs Weikamp OSTC', serial: 1234567),
        ])
      ]);
      _matched(res['a']!, 0);
    });
  });

  for (final gap in [0, 30]) {
    test('two recordings of one computer in one folder, $gap s away: Matched',
        () {
      const rec = RemoteRecording(vendor: 'Shearwater', serial: 1234);
      final res = _run(
          [_local('a')], [(startTime: _t + gap, recordings: const [rec, rec])]);
      _matched(res['a']!, 0);
    });
  }

  group('fittingRemotes', () {
    test('nothing local, nothing remote, nothing that fits', () {
      expect(fittingRemotes(locals: [], remotes: [_remote()]), isEmpty);
      expect(fittingRemotes(locals: [_local('a')], remotes: []), isEmpty);
      expect(
          fittingRemotes(
              locals: [_local('a')], remotes: [_remote(at: _t + 61)]),
          isEmpty);
    });
    test('a Matched remote', () {
      expect(
          fittingRemotes(
              locals: [_local('a')],
              remotes: [_remote(serial: 5), _remote(at: _t + 40)]),
          {1});
    });
    test('every remote a local is Ambiguous over', () {
      expect(
          fittingRemotes(
              locals: [_local('a')],
              remotes: [_remote(at: _t + 20), _remote(at: _t - 20)]),
          {0, 1});
      expect(
          fittingRemotes(
              locals: [_local('a')], remotes: [_remote(), _remote()]),
          {0, 1});
    });
    test('a remote two locals are Ambiguous over', () {
      expect(
          fittingRemotes(
              locals: [_local('a'), _local('b', deleted: true)],
              remotes: [_remote()]),
          {0});
    });
    test('a remote within tolerance, next to an exact one', () {
      expect(
          fittingRemotes(
              locals: [_local('a')],
              remotes: [_remote(), _remote(at: _t + 40)]),
          {0, 1});
    });
    test('a deleted local counts', () {
      expect(
          fittingRemotes(
              locals: [_local('a', deleted: true)],
              remotes: [_remote(at: _t + 40)]),
          {0});
    });
    test('without a serial: within the window, with an equal or unknown local '
        'vendor', () {
      Set<int> at(int gap,
              {String? local = 'Shearwater', String? remote = 'Shearwater'}) =>
          fittingRemotes(
              locals: [_local('a', vendor: local, serial: 0)],
              remotes: [_remote(vendor: remote, serial: 0, at: _t + gap)]);
      expect(at(60), {0});
      expect(at(-60), {0});
      expect(at(61), isEmpty);
      expect(at(60, local: null), {0});
      expect(at(60, local: 'Suunto'), isEmpty);
      expect(at(1, remote: null), isEmpty);
      expect(at(1, local: null, remote: null), isEmpty);
      expect(at(0, local: null, remote: null), {0});
    });
    test('a remote without a readable recording never fits', () {
      expect(
          fittingRemotes(locals: [
            _local('a')
          ], remotes: [
            (startTime: _t, recordings: const <RemoteRecording>[])
          ]),
          isEmpty);
    });
  });

  group('window borders', () {
    for (final base in [0, 59, 60, 61, 119, 120, 1700000040, -1, -60, -61, -90]) {
      for (final gap in [-61, -60, 60, 61]) {
        test('start $base, remote $gap s away', () {
          final res = _run([_local('a', at: base)], [_remote(at: base + gap)]);
          if (gap.abs() <= 60) {
            _matched(res['a']!, 0);
          } else {
            expect(res['a'], isA<NoMatch>());
          }
        });
      }
    }
  });

  test('40,000 dives from one computer are matched without an all-pairs scan',
      () {
    const n = 40000;
    final locals = [for (var i = 0; i < n; i++) _local('l$i', at: i * 100)];
    final remotes = [for (var i = 0; i < n; i++) _remote(at: i * 100 + 30)];
    final sw = Stopwatch()..start();
    final res = _run(locals, remotes);
    sw.stop();
    for (var i = 0; i < n; i += 997) {
      _matched(res['l$i']!, i);
    }
    expect(res.length, n);
    expect(sw.elapsed, lessThan(const Duration(seconds: 5)));
  });
}
