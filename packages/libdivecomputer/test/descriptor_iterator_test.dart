import 'dart:ffi';

import 'package:libdivecomputer/src/bindings.g.dart';
import 'package:libdivecomputer/src/descriptor_iterator.dart';
import 'package:test/test.dart';

void main() {
  late int freed;
  late int visited;

  setUp(() {
    freed = 0;
    visited = 0;
  });

  int countingFree(Pointer<dc_iterator_t> it) {
    freed++;
    return dc_iterator_free(it);
  }

  void visit(Pointer<dc_descriptor_t> d) {
    visited++;
    dc_descriptor_free(d);
  }

  test('reads the list to its end and frees the iterator', () {
    final status = forEachDescriptor(nullptr, visit, free: countingFree);
    expect(status, dc_status_t.DC_STATUS_SUCCESS);
    expect(visited, greaterThan(100));
    expect(freed, 1);
  });

  test('returns the status when the iterator cannot be made', () {
    final status = forEachDescriptor(
      nullptr,
      visit,
      create: (_, _) => dc_status_t.DC_STATUS_NOMEMORY,
      free: countingFree,
    );
    expect(status, dc_status_t.DC_STATUS_NOMEMORY);
    expect(visited, 0);
    expect(freed, 0, reason: 'there is no iterator to free');
  });

  test('stops at a failed step, returns its status and frees the iterator',
      () {
    var steps = 0;
    final status = forEachDescriptor(
      nullptr,
      visit,
      next: (it, item) => ++steps > 2
          ? dc_status_t.DC_STATUS_IO
          : dc_iterator_next(it, item),
      free: countingFree,
    );
    expect(status, dc_status_t.DC_STATUS_IO);
    expect(visited, 2);
    expect(freed, 1);
  });

  test('frees the iterator when the visitor throws', () {
    expect(
      () => forEachDescriptor(
        nullptr,
        (_) => throw const FormatException('bad'),
        free: countingFree,
      ),
      throwsFormatException,
    );
    expect(freed, 1);
  });
}
