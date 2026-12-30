/// Forces the time zone of the test process, so a test of local-time handling
/// fails on a UTC host (CI) as well as on a developer's machine.
library;

import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';

/// POSIX zone strings, so no tz database is needed. The sign is inverted:
/// "-14" means 14 hours *ahead* of UTC.
const kEastZone = (tz: '<+14>-14', offset: Duration(hours: 14));
const kWestZone = (tz: '<-12>12', offset: Duration(hours: -12));

/// setenv/tzset are POSIX only.
final String? kNoForcedZone =
    Platform.isWindows ? 'needs POSIX setenv/tzset' : null;

typedef _SetenvC = Int32 Function(Pointer<Utf8>, Pointer<Utf8>, Int32);
typedef _Setenv = int Function(Pointer<Utf8>, Pointer<Utf8>, int);
typedef _UnsetenvC = Int32 Function(Pointer<Utf8>);
typedef _Unsetenv = int Function(Pointer<Utf8>);

void _setTz(String? value) {
  final libc = DynamicLibrary.process();
  using((arena) {
    final name = 'TZ'.toNativeUtf8(allocator: arena);
    if (value == null) {
      libc.lookupFunction<_UnsetenvC, _Unsetenv>('unsetenv')(name);
    } else {
      libc.lookupFunction<_SetenvC, _Setenv>('setenv')(
          name, value.toNativeUtf8(allocator: arena), 1);
    }
  });
  libc.lookupFunction<Void Function(), void Function()>('tzset')();
}

/// Runs the rest of the current test in [zone]; the old zone comes back after.
void forceTimeZone(({String tz, Duration offset}) zone) {
  final previous = Platform.environment['TZ'];
  addTearDown(() => _setTz(previous));
  _setTz(zone.tz);
  // Without this a platform that ignored the change would pass vacuously.
  expect(DateTime(2026, 6, 1).timeZoneOffset, zone.offset);
}
