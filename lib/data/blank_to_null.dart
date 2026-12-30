/// [s], or null when it holds only whitespace. The text is kept as typed.
String? blankToNull(String? s) => s == null || s.trim().isEmpty ? null : s;

/// [s] without surrounding whitespace, or null when nothing is left.
String? trimmedOrNull(String? s) => blankToNull(s)?.trim();
