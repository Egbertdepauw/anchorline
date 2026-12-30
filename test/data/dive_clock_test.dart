import 'package:ccrlogger/data/dive_clock.dart';
import 'package:ccrlogger/ui/util/format.dart';
import 'package:flutter_test/flutter_test.dart';

import '../_helpers/host_time_zone.dart';

int _seconds(DateTime t) => t.millisecondsSinceEpoch ~/ 1000;

void main() {
  for (final zone in [kEastZone, kWestZone]) {
    group('in ${zone.tz}', () {
      // One value near each end of the day: a local conversion moves one of
      // them to another date on either side of UTC.
      final late = _seconds(DateTime.utc(2026, 6, 14, 23, 30));
      final early = _seconds(DateTime.utc(2026, 6, 15, 0, 30));

      setUp(() => forceTimeZone(zone));

      test('formatDiveDate shows the date on the diver\'s clock', () {
        expect(formatDiveDate(late), '2026-06-14');
        expect(formatDiveDate(early), '2026-06-15');
      });

      test('diveStartAsLocal keeps the clock reading', () {
        expect(diveStartAsLocal(late), DateTime(2026, 6, 14, 23, 30));
      });

      test('instantAsDiveSeconds is its inverse', () {
        final instant = DateTime(2026, 6, 15, 0, 30).millisecondsSinceEpoch;
        expect(instantAsDiveSeconds(instant), early);
      });
    }, skip: kNoForcedZone);
  }
}
