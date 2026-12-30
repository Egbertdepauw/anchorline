import 'package:intl/intl.dart';
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;
import '../../analysis/gas_naming.dart';
import '../../data/models/dive_plan.dart' show DivePlanGas;

String formatDepth(int depthMm) {
  final meters = depthMm / 1000.0;
  return '${meters.toStringAsFixed(1)}m';
}

String formatDuration(int seconds) {
  final hours = seconds ~/ 3600;
  final minutes = (seconds % 3600) ~/ 60;
  if (hours > 0) {
    return '${hours}h ${minutes}min';
  }
  return '${minutes}min';
}

final _dayMonth = DateFormat('d MMM');
final _monthYear = DateFormat('MMMM yyyy');
final _isoDate = DateFormat('yyyy-MM-dd');

/// The date of a dive start as "2026-04-19". `dives.start_time` is the clock
/// the diver saw, stored as UTC, so it is read as UTC: a local conversion
/// would move late or early dives to another day.
String formatDiveDate(int startTimeSeconds) {
  final dt = DateTime.fromMillisecondsSinceEpoch(
      startTimeSeconds * Duration.millisecondsPerSecond,
      isUtc: true);
  return _isoDate.format(dt);
}

String formatDateShort(int unixSeconds) {
  final dt = DateTime.fromMillisecondsSinceEpoch(unixSeconds * 1000, isUtc: true);
  return _dayMonth.format(dt);
}

String formatMonthYear(int unixSeconds) {
  final dt = DateTime.fromMillisecondsSinceEpoch(unixSeconds * 1000, isUtc: true);
  return _monthYear.format(dt);
}

String formatGf(int? low, int? high) {
  if (low == null || high == null) return '';
  return 'GF $low/$high';
}

/// Format a scrubber time, given in seconds, as "h:mm" (23777 → "6:36",
/// 3484 → "0:58"). Every scrubber time in the app goes through here (stack
/// configured, remaining, used and a pack's total), so that one value never
/// reads two ways.
///
/// Truncates to whole minutes: half a minute is noise on a multi-hour total.
/// A negative value (stack time that rose during a dive) is the formatted
/// magnitude with a leading "-"; under a minute it is plain "0:00".
String formatStackHm(int seconds) {
  final minutes = seconds.abs() ~/ Duration.secondsPerMinute;
  final sign = seconds < 0 && minutes > 0 ? '-' : '';
  final h = minutes ~/ Duration.minutesPerHour;
  final m = minutes % Duration.minutesPerHour;
  return '$sign$h:${m.toString().padLeft(2, '0')}';
}

/// Format a date+time from unix seconds: "19 Apr 2026 · 10:38"
String formatDateTime(int unixSeconds) {
  final dt = DateTime.fromMillisecondsSinceEpoch(unixSeconds * 1000, isUtc: true);
  final date = _dayMonth.format(dt);
  final year = dt.year;
  final time =
      '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
  return '$date $year · $time';
}

/// The wall-clock start of a dive as "2026-04-19 10:38". Read as UTC for the
/// same reason as [formatDiveDate].
String formatDiveStartDateTime(int startTimeSeconds) {
  final dt = DateTime.fromMillisecondsSinceEpoch(
      startTimeSeconds * Duration.millisecondsPerSecond,
      isUtc: true);
  return '${_ymd(dt)} ${_twoDigits(dt.hour)}:${_twoDigits(dt.minute)}';
}

/// The day of [instant] on the device's clock as "2026-04-19". For real
/// instants (install date, pack start), not for dive start times: those are
/// [formatDiveDate]'s.
String formatLocalDate(DateTime instant) => _ymd(instant.toLocal());

String _ymd(DateTime d) => '${d.year.toString().padLeft(4, '0')}-'
    '${_twoDigits(d.month)}-${_twoDigits(d.day)}';

String _twoDigits(int n) => n.toString().padLeft(2, '0');

/// When a sync last ran, in the locale's numeric date and 24-hour time
/// ("4/18/2026 12:00"). Uses the fields of [when] as they are.
String formatSyncTimestamp(DateTime when) =>
    DateFormat.yMd().add_Hm().format(when);

/// How long before [now] something happened, for a list subtitle: "just now",
/// "5m ago", "3h ago", "2d ago", "4w ago", "13mo ago". Months are 30 days.
String formatTimeAgoCompact(DateTime then, DateTime now) {
  final delta = now.difference(then);
  if (delta.inMinutes < 1) return 'just now';
  if (delta.inMinutes < Duration.minutesPerHour) {
    return '${delta.inMinutes}m ago';
  }
  if (delta.inHours < Duration.hoursPerDay) return '${delta.inHours}h ago';
  if (delta.inDays < DateTime.daysPerWeek) return '${delta.inDays}d ago';
  if (delta.inDays < _daysPerMonth) {
    return '${delta.inDays ~/ DateTime.daysPerWeek}w ago';
  }
  return '${delta.inDays ~/ _daysPerMonth}mo ago';
}

const _daysPerMonth = 30;

/// Below this a sync status says "just now" rather than counting seconds.
const _justNowSeconds = 45;

/// How long before [now] something happened, for a status row: "just now"
/// (also for a time in the future), "50 sec ago", "5 min ago", "1 hour ago",
/// "3 hours ago", and from a day on the [formatSyncTimestamp] of [when].
String formatTimeAgo(DateTime when, DateTime now) {
  final diff = now.difference(when);
  if (diff.inSeconds < _justNowSeconds) return 'just now';
  if (diff.inMinutes < 1) return '${diff.inSeconds} sec ago';
  if (diff.inMinutes < Duration.minutesPerHour) {
    return '${diff.inMinutes} min ago';
  }
  if (diff.inHours < Duration.hoursPerDay) {
    final h = diff.inHours;
    return h == 1 ? '1 hour ago' : '$h hours ago';
  }
  return formatSyncTimestamp(when);
}

/// An age without "ago", as shown for open blends: "just now" under a minute
/// (or below zero), "12 min", "1 h 05 min".
String formatElapsed(Duration d) {
  final minutes = d.inMinutes;
  if (d.isNegative || minutes < 1) return 'just now';
  if (minutes < Duration.minutesPerHour) return '$minutes min';
  final m = _twoDigits(minutes % Duration.minutesPerHour);
  return '${minutes ~/ Duration.minutesPerHour} h $m min';
}

/// A time in **seconds** as the nearest whole minute, "65 min". For values the
/// dive computer records in whole minutes (deco, NDL, TTS) and listing
/// durations.
String formatRoundedMinutes(int seconds) =>
    '${(seconds / Duration.secondsPerMinute).round()} min';

/// A planned [Duration] in completed minutes, "65 min"; seconds are dropped.
String formatWholeMinutes(Duration d) => '${d.inMinutes} min';

/// [gasMixName] of a recorded gas.
String formatDiveGasMix(DiveGasMix gas) =>
    gasMixName(gas.oxygenPercent, gas.heliumPercent);

/// [gasMixName] of a planned gas.
String formatPlanGasMix(DivePlanGas gas) =>
    gasMixName(gas.oxygenPercent, gas.heliumPercent);
