class TankSpec {
  final String name;
  final double waterCapacityL;
  final int ratedPressureBar;

  /// True for the aluminium stages, whose fill limit is the diver's setting
  /// (#380).
  final bool aluminium;
  const TankSpec({
    required this.name,
    required this.waterCapacityL,
    required this.ratedPressureBar,
    this.aluminium = false,
  });

  /// Gas capacity at rated pressure (L).
  double get capacityL => waterCapacityL * ratedPressureBar.toDouble();
}

/// The pressure most aluminium cylinders are stamped for. It is the default
/// of the "Max fill for aluminium cylinders" setting and the point above
/// which a recommendation carries a note (#380).
const kAluminiumStampedBar = 207;

/// The highest fill the aluminium setting allows (the 232 bar / 3360 psi
/// convention of European cylinders).
const kAluminiumMaxFillBar = 232;

// Aluminium bailout stages, sized in cuft per US convention, water capacity
// in litres for the math. The generic tanks stand in for cylinders of any
// make, so their fill limit is the diver's choice (#380); these constants
// are at the stamped default. Never recommend a fill above what the cylinder
// is stamped for unless the diver raised the setting (#298).
const kAl40 = TankSpec(
    name: 'AL40', waterCapacityL: 5.7, ratedPressureBar: kAluminiumStampedBar, aluminium: true);
const kAl50 = TankSpec(
    name: 'AL50', waterCapacityL: 7.0, ratedPressureBar: kAluminiumStampedBar, aluminium: true);
const kAl80 = TankSpec(
    name: 'AL80', waterCapacityL: 11.1, ratedPressureBar: kAluminiumStampedBar, aluminium: true);

/// AL40, AL50 and AL80 with [maxFillBar] (clamped to the setting's range) as
/// their fill limit.
List<TankSpec> aluminiumTanks({int maxFillBar = kAluminiumStampedBar}) {
  final bar = maxFillBar.clamp(kAluminiumStampedBar, kAluminiumMaxFillBar);
  return [
    for (final t in const [kAl40, kAl50, kAl80])
      TankSpec(
        name: t.name,
        waterCapacityL: t.waterCapacityL,
        ratedPressureBar: bar,
        aluminium: true,
      ),
  ];
}

/// One line for a recommendation that fills an aluminium cylinder above the
/// stamped pressure; null otherwise.
String? aluminiumFillNote(TankRecommendation rec) =>
    rec.tank.aluminium && rec.minFillPressureBar > kAluminiumStampedBar
        ? 'above the $kAluminiumStampedBar bar stamped on most AL80s'
        : null;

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

/// The highest "Bailout reserve per cylinder" setting (bar). The reserve
/// defaults to 0: no reserve unless the diver asks for one (#298).
const kBailoutReserveMaxBar = 100;

/// Litres of a cylinder the diver counts on: [waterCapacityL] times the
/// fill above [reserveBar], and none when the fill is at or below it.
double usableGasLitres({
  required double waterCapacityL,
  required num fillBar,
  int reserveBar = 0,
}) =>
    waterCapacityL * (fillBar - reserveBar).clamp(0, double.infinity);

/// Pick the smallest single tank in [availableTanks] (by water capacity)
/// that can hold [volumeLitres] above [reserveBar] at-or-below its rated
/// pressure. If no single tank fits, use the fewest tanks of one kind
/// (ties: the one that holds the most gas, so the fill stays lowest), each
/// filled alike.
///
/// [reserveBar] stays in every cylinder unused, so the minimum fill is
/// the volume's pressure plus the reserve and a tank fits only if that is
/// within its rating. Tanks rated at or below the reserve hold nothing
/// usable and are skipped.
///
/// [availableTanks] may come in any order (#298).
///
/// Returns null only when [availableTanks] has no tank with usable gas.
TankRecommendation? recommend({
  required double volumeLitres,
  required List<TankSpec> availableTanks,
  int reserveBar = 0,
}) {
  final usable =
      availableTanks.where((t) => t.ratedPressureBar > reserveBar).toList();
  if (usable.isEmpty) return null;
  final bySize = [...usable]
    ..sort((a, b) => a.waterCapacityL.compareTo(b.waterCapacityL));
  // Single-tank pass — smallest tank that fits.
  for (final tank in bySize) {
    final minFill = (volumeLitres / tank.waterCapacityL).ceil() + reserveBar;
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
  double capacityL(TankSpec t) =>
      t.waterCapacityL * (t.ratedPressureBar - reserveBar);
  int countFor(TankSpec t) => (volumeLitres / capacityL(t)).ceil();
  var pick = bySize.first;
  for (final t in bySize) {
    final c = countFor(t), best = countFor(pick);
    if (c < best || (c == best && capacityL(t) > capacityL(pick))) pick = t;
  }
  final count = countFor(pick);
  final minFillPerTank =
      (volumeLitres / count / pick.waterCapacityL).ceil() + reserveBar;
  return TankRecommendation(
    tank: pick,
    minFillPressureBar: minFillPerTank,
    count: count,
  );
}
