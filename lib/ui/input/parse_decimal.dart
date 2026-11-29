/// Parses a number a diver typed. Both `,` and `.` are accepted as the decimal
/// separator because the iOS decimal keypad types `,` in Dutch, German and
/// French locales and `double.tryParse` only knows `.`.
///
/// Returns null for empty input, for anything that is not a plain number
/// (`1,2,3`, `21o`) and for NaN or infinity.
double? parseDecimal(String s) {
  final t = s.trim();
  if (t.isEmpty) return null;
  if ('.'.allMatches(t).length + ','.allMatches(t).length > 1) return null;
  final v = double.tryParse(t.replaceAll(',', '.'));
  if (v == null || !v.isFinite) return null;
  return v;
}
