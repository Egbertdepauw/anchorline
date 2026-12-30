/// Display string for a file's size.
library;

/// Bytes per KB, KB per MB and so on in a binary size.
const int _kBinaryStep = 1024;

/// Binary size with at most one decimal: `512 B`, `12.1 KB`, `1 MB`.
///
/// Attachment storage usage is decimal instead, to match the Worker's
/// limits: see `formatGb` and `formatMb` in `attachment_usage_format.dart`.
String formatBinarySize(int bytes) {
  if (bytes < _kBinaryStep) return '$bytes B';
  const units = ['KB', 'MB', 'GB', 'TB'];
  var size = bytes / _kBinaryStep;
  var unit = 0;
  while (size >= _kBinaryStep && unit < units.length - 1) {
    size /= _kBinaryStep;
    unit++;
  }
  final text = size.toStringAsFixed(1).replaceFirst(RegExp(r'\.0$'), '');
  return '$text ${units[unit]}';
}
