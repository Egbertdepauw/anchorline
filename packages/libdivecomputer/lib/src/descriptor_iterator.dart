import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:meta/meta.dart';

import 'bindings.g.dart' as c;

/// Calls [visit] with every descriptor libdivecomputer has, in its order.
/// [visit] owns the descriptor it gets and frees it.
///
/// Returns `DC_STATUS_SUCCESS` when the list was read to its end, else the
/// status of the call that failed: [visit] has then seen none or only some of
/// the descriptors. The iterator is freed on every path, also when [visit]
/// throws.
///
/// The three native calls are parameters only so a test can make them fail.
@useResult
int forEachDescriptor(
  Pointer<c.dc_context_t> context,
  void Function(Pointer<c.dc_descriptor_t> descriptor) visit, {
  @visibleForTesting
  int Function(Pointer<Pointer<c.dc_iterator_t>>, Pointer<c.dc_context_t>)
      create = c.dc_descriptor_iterator_new,
  @visibleForTesting
  int Function(Pointer<c.dc_iterator_t>, Pointer<Void>) next =
      c.dc_iterator_next,
  @visibleForTesting
  int Function(Pointer<c.dc_iterator_t>) free = c.dc_iterator_free,
}) => using((arena) {
  final iterator = arena<Pointer<c.dc_iterator_t>>();
  final item = arena<Pointer<c.dc_descriptor_t>>();
  final created = create(iterator, context);
  if (created != c.dc_status_t.DC_STATUS_SUCCESS) return created;
  final it = iterator.value;
  try {
    while (true) {
      final status = next(it, item.cast());
      if (status == c.dc_status_t.DC_STATUS_DONE) {
        return c.dc_status_t.DC_STATUS_SUCCESS;
      }
      if (status != c.dc_status_t.DC_STATUS_SUCCESS) return status;
      visit(item.value);
    }
  } finally {
    free(it);
  }
});
