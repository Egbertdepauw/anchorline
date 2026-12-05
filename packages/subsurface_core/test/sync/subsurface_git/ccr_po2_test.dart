// Subsurface has no unit test of its own for core/po2.cpp (checked at
// 01ecbb3f6bf1e41cebcb717f4aa54217ad8e2f05), so these cases are worked out
// by hand from the C code, in integer millibar.
import 'package:subsurface_core/sync/subsurface_git/ccr_po2.dart';
import 'package:test/test.dart';

void main() {
  group('votedCcrPo2Mbar', () {
    test('no valid reading gives null, not zero', () {
      expect(votedCcrPo2Mbar(const [], 3), isNull);
      expect(votedCcrPo2Mbar(const [0, 0, 0], 3), isNull);
    });

    test('one valid reading is used as is', () {
      expect(votedCcrPo2Mbar(const [0, 1510, 0], 3), 1510);
    });

    test('two readings are averaged and never voted', () {
      expect(votedCcrPo2Mbar(const [1500, 1000, 0], 3), 1250);
      expect(votedCcrPo2Mbar(const [1500, 300], 2), 900);
    });

    test('three agreeing readings are averaged with integer division', () {
      expect(votedCcrPo2Mbar(const [1500, 1510, 1490], 3), 1500);
      expect(votedCcrPo2Mbar(const [1001, 1000, 1000], 3), 1000);
    });

    test('a low outlier is voted out', () {
      // sorted 900 1500 1510, limit 3910~/3~/5 = 260, 600 > 260.
      expect(votedCcrPo2Mbar(const [1500, 900, 1510], 3), 1505);
    });

    test('a high outlier is voted out', () {
      // sorted 700 710 1400, limit 2810~/3~/5 = 187; low gap 10, high 690.
      expect(votedCcrPo2Mbar(const [1400, 700, 710], 3), 705);
    });

    test('a gap equal to the limit is kept (strict >)', () {
      // 813 1000 1000: limit 2813~/3~/5 = 187, gap 187 is not > 187.
      expect(votedCcrPo2Mbar(const [813, 1000, 1000], 3), 937);
      // 812 1000 1000: limit 2812~/3~/5 = 187, gap 188 is voted out.
      expect(votedCcrPo2Mbar(const [812, 1000, 1000], 3), 1000);
    });

    test('at most one of three is voted out', () {
      // After 400 goes the two left are never voted, however far apart.
      expect(votedCcrPo2Mbar(const [400, 1000, 1600], 3), 1300);
    });

    test('with four cells, voting repeats while more than two remain', () {
      // 500 out (limit 3530~/4~/5 = 176), then 1000 1010 1020 agree.
      expect(votedCcrPo2Mbar(const [1010, 500, 1020, 1000], 4), 1010);
    });

    test('only the first sensorCount readings count', () {
      expect(votedCcrPo2Mbar(const [1000, 1200, 1400], 2), 1100);
      expect(votedCcrPo2Mbar(const [1000, 1200, 1400], 0), isNull);
    });
  });

  group('CcrPo2Loop', () {
    test('carries each cell forward from its last non-zero reading', () {
      final loop = CcrPo2Loop(3);
      expect(loop.next(const [0, 0, 0], ambientMbar: 5000), isNull);
      expect(loop.next(const [1500, 0, 0], ambientMbar: 5000), 1500);
      expect(loop.next(const [0, 1490, 0], ambientMbar: 5000), 1495);
      expect(loop.next(const [0, 0, 1510], ambientMbar: 5000), 1500);
      // An explicit zero does not erase the cell: po2.cpp:89-92.
      expect(loop.next(const [0, 0, 0], ambientMbar: 5000), 1500);
    });

    test('caps at the ambient pressure', () {
      final loop = CcrPo2Loop(3);
      expect(loop.next(const [1500, 1500, 1500], ambientMbar: 1013), 1013);
    });

    test('a dive without numberofoxygensensors gets no reading', () {
      final loop = CcrPo2Loop(0);
      expect(loop.next(const [1500, 1500, 1500], ambientMbar: 5000), isNull);
    });
  });

  group('inferO2SensorCount', () {
    test('is the most non-zero cells in any one sample', () {
      expect(
          inferO2SensorCount(const [
            [0, 0, 0],
            [700, 0, 0],
            [700, 710, 720],
            [700, 0, 720],
          ]),
          3);
      expect(inferO2SensorCount(const <List<int>>[]), 0);
      expect(
          inferO2SensorCount(const [
            [0, 0, 0]
          ]),
          0);
    });

    test('counts cells, not positions, as Subsurface does', () {
      // Cells 1 and 3 only: the count is 2, so the vote then looks at
      // cells 1 and 2 (po2.cpp:47) and never sees cell 3.
      final n = inferO2SensorCount(const [
        [700, 0, 1500],
      ]);
      expect(n, 2);
      expect(votedCcrPo2Mbar(const [700, 0, 1500], n), 700);
    });
  });

  group('subsurfaceAmbientMbar', () {
    test('matches calculate_depth_to_mbarf', () {
      // 10 m sea water: 1013 + 10000 * 10300 * 0.981 / 100000 = 2023.43.
      expect(
        subsurfaceAmbientMbar(
            depthMeters: 10, surfaceMbar: 0, salinityGPer10L: 0),
        2023,
      );
      // 6 m in 1020 g/l at 1004 mbar: 1004 + 6000 * 0.100062 = 1604.37.
      expect(
        subsurfaceAmbientMbar(
            depthMeters: 6, surfaceMbar: 1004, salinityGPer10L: 10200),
        1604,
      );
      expect(
        subsurfaceAmbientMbar(
            depthMeters: 0, surfaceMbar: 1004, salinityGPer10L: 10200),
        1004,
      );
    });
  });
}
