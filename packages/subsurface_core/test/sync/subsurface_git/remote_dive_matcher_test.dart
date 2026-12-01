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
}
