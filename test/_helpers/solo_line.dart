/// A SOLO line as the trimix model prints it. A gas value may be a number or
/// the text the analyzer shows for it, such as `***.*`.
String soloLine(
  Object o2,
  Object he, {
  String ti = '22.0',
  String hPa = '1029.5',
  String time = '2026/11/03 15:21:00',
}) =>
    'He  ${_field(he)} %  O2  ${_field(o2)} %  Ti  $ti ~C  $hPa hPa   $time';

String _field(Object value) =>
    (value is num ? value.toStringAsFixed(1) : '$value').padLeft(5);
