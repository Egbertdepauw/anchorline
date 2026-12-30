/// Converts between `dives.start_time` and real instants.
///
/// `dives.start_time` is the clock the diver saw, stored as if it were UTC
/// epoch seconds. Equipment dates (a cell installed, retired) are real
/// instants in the device's zone. Comparing the two directly moves dives
/// across a day boundary, so convert first. The dive's own zone is not
/// stored: these assume the device is in the zone the equipment date was
/// picked in.
library;

/// The dive start as a local [DateTime] with the same clock reading.
DateTime diveStartAsLocal(int startTimeSeconds) {
  final wall = DateTime.fromMillisecondsSinceEpoch(
      startTimeSeconds * Duration.millisecondsPerSecond,
      isUtc: true);
  return DateTime(wall.year, wall.month, wall.day, wall.hour, wall.minute,
      wall.second);
}

/// A real instant (epoch milliseconds) on the `dives.start_time` scale.
int instantAsDiveSeconds(int epochMillis) {
  final local = DateTime.fromMillisecondsSinceEpoch(epochMillis);
  return DateTime.utc(local.year, local.month, local.day, local.hour,
              local.minute, local.second)
          .millisecondsSinceEpoch ~/
      Duration.millisecondsPerSecond;
}
