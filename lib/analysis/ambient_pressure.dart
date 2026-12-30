/// Depth to ambient pressure and back. Pure Dart, the one place this
/// conversion is written (#516).
///
/// The surface pressure is always an explicit argument, because the app uses
/// three: the pressure a dive computer recorded, the standard atmosphere
/// ([kStandardAtmosphereBar]) and the round 1 bar of the ppO₂ and MOD tables
/// ([kPpo2TableSurfaceBar]).
library;

/// The standard atmosphere at sea level in whole millibar, the unit dive
/// computers record. Used when a dive has no usable recorded pressure.
const int kStandardAtmosphericPressureMbar = 1013;

/// The standard atmosphere at sea level (bar). Plans use it for tissue
/// loading, gas volumes, density and CNS/OTU.
const double kStandardAtmosphereBar = kStandardAtmosphericPressureMbar / 1000.0;

/// The surface pressure (bar) behind every open-circuit ppO₂ limit, MOD and
/// switch depth: dive tables count 1 bar at the surface, which makes O₂ at
/// 6 m exactly 1.6 bar (#292). It differs from [kStandardAtmosphereBar],
/// which the same screens use for density and volume: kept as found; see #516.
const double kPpo2TableSurfaceBar = 1.0;

/// Metres of sea water that add one bar. The round figure of dive tables,
/// used for every dive whatever its recorded water density.
const double kMetersSeaWaterPerBar = 10.0;

/// Ambient pressure (bar) at [depthMeters], under [surfacePressureBar] at
/// the surface.
double ambientPressureBar(double depthMeters,
        {required double surfacePressureBar}) =>
    surfacePressureBar + depthMeters / kMetersSeaWaterPerBar;

/// The depth (m) at which the ambient pressure is [ambientBar]: the inverse
/// of [ambientPressureBar]. Negative when [ambientBar] is below
/// [surfacePressureBar].
double depthMetersAtPressure(double ambientBar,
        {required double surfacePressureBar}) =>
    (ambientBar - surfacePressureBar) * kMetersSeaWaterPerBar;
