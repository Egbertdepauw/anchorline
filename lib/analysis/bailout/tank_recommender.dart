class TankSpec {
  final String name;
  final double waterCapacityL;
  final int ratedPressureBar;
  const TankSpec({
    required this.name,
    required this.waterCapacityL,
    required this.ratedPressureBar,
  });

  /// Gas capacity at rated pressure (L).
  double get capacityL => waterCapacityL * ratedPressureBar.toDouble();
}

// Aluminium bailout stages — sized in cuft per US convention, water
// capacity in litres for the math. Rated pressure is the operational
// fill cap (the European 232 bar / 3360 psi convention; some regulators
// allow up to 3300 psi on US-spec AL tanks).
const kAl40 = TankSpec(name: 'AL40', waterCapacityL: 5.7, ratedPressureBar: 232);
const kAl50 = TankSpec(name: 'AL50', waterCapacityL: 7.0, ratedPressureBar: 232);
// 207 bar, not 232: the generic AL80 stands in for 11.1 L cylinders of any
// make, and the common CE ones are stamped 207 bar. A recommended fill must
// never exceed what the cylinder is stamped for (#298).
const kAl80 = TankSpec(name: 'AL80', waterCapacityL: 11.1, ratedPressureBar: 207);
const kTank68L300 = TankSpec(name: '6.8L/300', waterCapacityL: 6.8, ratedPressureBar: 300);
const kTank12L300 = TankSpec(name: '12L/300', waterCapacityL: 12.0, ratedPressureBar: 300);

class TankRecommendation {
  final TankSpec tank;
  final int minFillPressureBar;
  /// How many of [tank] are needed. ≥ 1. Larger than 1 when the gas
  /// volume exceeds the largest single tank's capacity — the diver
  /// has to carry multiple stages of the same gas (typical for deep
  /// dives on a helium-rich bottom mix).
  final int count;
  const TankRecommendation({
    required this.tank,
    required this.minFillPressureBar,
    this.count = 1,
  });
}

/// Pick the smallest single tank in [availableTanks] (by water capacity)
/// that can hold [volumeLitres] at-or-below its rated pressure. If no
/// single tank fits, use the fewest tanks of one kind (ties: the one that
/// holds the most gas, so the fill stays lowest), each filled alike.
///
/// [availableTanks] may come in any order (#298).
///
/// Returns null only when [availableTanks] itself is empty.
TankRecommendation? recommend({
  required double volumeLitres,
  required List<TankSpec> availableTanks,
}) {
  if (availableTanks.isEmpty) return null;
  final bySize = [...availableTanks]
    ..sort((a, b) => a.waterCapacityL.compareTo(b.waterCapacityL));
  // Single-tank pass — smallest tank that fits.
  for (final tank in bySize) {
    final minFill = (volumeLitres / tank.waterCapacityL).ceil();
    if (minFill <= tank.ratedPressureBar) {
      return TankRecommendation(
        tank: tank,
        minFillPressureBar: minFill,
        count: 1,
      );
    }
  }
  // Multi-tank fallback: the kind that needs the fewest tanks; on a tie
  // the one holding the most gas, so each fill stays furthest below its
  // rating. Each carries volume / count litres, which fits below the
  // rated pressure by construction.
  double capacityL(TankSpec t) => t.waterCapacityL * t.ratedPressureBar;
  int countFor(TankSpec t) => (volumeLitres / capacityL(t)).ceil();
  var pick = bySize.first;
  for (final t in bySize) {
    final c = countFor(t), best = countFor(pick);
    if (c < best || (c == best && capacityL(t) > capacityL(pick))) pick = t;
  }
  final count = countFor(pick);
  final minFillPerTank =
      (volumeLitres / count / pick.waterCapacityL).ceil();
  return TankRecommendation(
    tank: pick,
    minFillPressureBar: minFillPerTank,
    count: count,
  );
}
