/// Data models for the Dive Plan tab. Plan bodies are JSON-encoded into
/// columns of the `dive_plans` table (see spec). Models are immutable
/// value classes with `==` / `hashCode` so notifier diffs are cheap.
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;

/// Deepest segment the planner accepts. Deeper than any real CCR or
/// trimix dive; it exists to catch typos like 4030 instead of 40, which
/// produce well over a thousand deco stops and make the UI lag for
/// seconds on every rebuild.
const double kMaxPlanDepthMeters = 300;

@immutable
class DivePlanGas {
  /// Whole percent, 0-100. The rest of the mix is nitrogen.
  final int oxygenPercent;
  final int heliumPercent;

  /// On the loop as diluent, not breathed open circuit.
  final bool isDiluent;
  const DivePlanGas({
    required this.oxygenPercent,
    required this.heliumPercent,
    required this.isDiluent,
  });

  Map<String, dynamic> toJson() => {
        'o2': oxygenPercent,
        'he': heliumPercent,
        'dil': isDiluent,
      };

  factory DivePlanGas.fromJson(Map<String, dynamic> j) => DivePlanGas(
        oxygenPercent: j['o2'] as int,
        heliumPercent: j['he'] as int,
        isDiluent: j['dil'] as bool,
      );

  @override
  bool operator ==(Object other) =>
      other is DivePlanGas &&
      other.oxygenPercent == oxygenPercent &&
      other.heliumPercent == heliumPercent &&
      other.isDiluent == isDiluent;

  @override
  int get hashCode => Object.hash(oxygenPercent, heliumPercent, isDiluent);
}

/// [g] as the mix type the analysis layer works with.
DiveGasMix toDiveGasMix(DivePlanGas g) => DiveGasMix(
      oxygenPercent: g.oxygenPercent,
      heliumPercent: g.heliumPercent,
      isDiluent: g.isDiluent,
    );

@immutable
class DivePlanSegment {
  final double depthMeters;

  /// Minutes at [depthMeters], without the travel to it. 0 = no level, only
  /// a gas or setpoint change at that depth.
  final int durationMinutes;

  /// Index into the plan's gas list.
  final int gasMixIndex;

  /// Loop setpoint in bar, CC only. Null = the plan's bottom setpoint on a
  /// level; on a 0-minute change, the setpoint in use stays.
  final double? setpoint;
  const DivePlanSegment({
    required this.depthMeters,
    required this.durationMinutes,
    required this.gasMixIndex,
    this.setpoint,
  });

  Map<String, dynamic> toJson() => {
        'd': depthMeters,
        't': durationMinutes,
        'g': gasMixIndex,
        if (setpoint != null) 'sp': setpoint,
      };

  factory DivePlanSegment.fromJson(Map<String, dynamic> j) => DivePlanSegment(
        depthMeters: (j['d'] as num).toDouble(),
        durationMinutes: j['t'] as int,
        gasMixIndex: j['g'] as int,
        setpoint: (j['sp'] as num?)?.toDouble(),
      );

  @override
  bool operator ==(Object other) =>
      other is DivePlanSegment &&
      other.depthMeters == depthMeters &&
      other.durationMinutes == durationMinutes &&
      other.gasMixIndex == gasMixIndex &&
      other.setpoint == setpoint;

  @override
  int get hashCode =>
      Object.hash(depthMeters, durationMinutes, gasMixIndex, setpoint);
}

@immutable
class DivePlanBailoutBottle {
  /// Index into the plan's gas list.
  final int gasMixIndex;

  /// Water volume of the cylinder in litres, not litres of gas.
  final double waterCapacityL;
  final int fillPressureBar;
  const DivePlanBailoutBottle({
    required this.gasMixIndex,
    required this.waterCapacityL,
    required this.fillPressureBar,
  });

  Map<String, dynamic> toJson() => {
        'g': gasMixIndex,
        'wc': waterCapacityL,
        'fp': fillPressureBar,
      };

  factory DivePlanBailoutBottle.fromJson(Map<String, dynamic> j) =>
      DivePlanBailoutBottle(
        gasMixIndex: j['g'] as int,
        waterCapacityL: (j['wc'] as num).toDouble(),
        fillPressureBar: j['fp'] as int,
      );

  @override
  bool operator ==(Object other) =>
      other is DivePlanBailoutBottle &&
      other.gasMixIndex == gasMixIndex &&
      other.waterCapacityL == waterCapacityL &&
      other.fillPressureBar == fillPressureBar;

  @override
  int get hashCode =>
      Object.hash(gasMixIndex, waterCapacityL, fillPressureBar);
}

/// What this plan sets differently. A null field follows the diver's own
/// planner setting, also when that changes later.
@immutable
class DivePlanSettings {
  /// Gradient factors in percent.
  final int? gfLow;
  final int? gfHigh;

  /// The VPM-B fields are stored, but the planner always computes ZHL-16C.
  final int? vpmbConservatism;
  final bool? useVpmb;

  /// Metres per minute. The planner takes its two ascent rates from the
  /// settings, so this one doesn't change the plan.
  final int? ascentRateMpm;

  /// Metres per minute. Null = 18; there is no setting for it.
  final int? descentRateMpm;

  /// Loop setpoint in bar (CC only) on the levels, and on the final ascent
  /// while deeper than [decoSwitchDepthMeters].
  final double? bottomSetpoint;

  /// Loop setpoint in bar (CC only) on the descent and between levels. The
  /// plan settings call it "Ascent SP" and it is stored as `spAsc`, but the
  /// final ascent never uses it.
  final double? transitSetpoint;

  /// Loop setpoint in bar (CC only) on the final ascent from
  /// [decoSwitchDepthMeters] up.
  final double? decoSetpoint;

  /// The diver surfaces straight from this stop.
  final double? lastStopDepthMeters;

  /// Open-circuit breathing rate, surface litres per minute.
  final int? ocSac;

  /// At and above this depth the loop is on the deco setpoint.
  final double? decoSwitchDepthMeters;
  // Overhead bailout (#417): exit the way in, each step taking
  // [exitTimeFactor] times as long as on the way in.
  final bool overhead;
  final double exitTimeFactor;

  static const double minExitTimeFactor = 0.5;
  static const double maxExitTimeFactor = 2.0;

  const DivePlanSettings({
    this.gfLow,
    this.gfHigh,
    this.vpmbConservatism,
    this.useVpmb,
    this.ascentRateMpm,
    this.descentRateMpm,
    this.bottomSetpoint,
    this.transitSetpoint,
    this.decoSetpoint,
    this.lastStopDepthMeters,
    this.ocSac,
    this.decoSwitchDepthMeters,
    this.overhead = false,
    double exitTimeFactor = 1.0,
  }) : exitTimeFactor = exitTimeFactor < minExitTimeFactor
            ? minExitTimeFactor
            : exitTimeFactor > maxExitTimeFactor
                ? maxExitTimeFactor
                : exitTimeFactor;

  Map<String, dynamic> toJson() {
    final m = <String, dynamic>{};
    if (gfLow != null) m['gfLo'] = gfLow;
    if (gfHigh != null) m['gfHi'] = gfHigh;
    if (vpmbConservatism != null) m['vpmb'] = vpmbConservatism;
    if (useVpmb != null) m['useVpmb'] = useVpmb;
    if (ascentRateMpm != null) m['asc'] = ascentRateMpm;
    if (descentRateMpm != null) m['des'] = descentRateMpm;
    if (bottomSetpoint != null) m['spBot'] = bottomSetpoint;
    if (transitSetpoint != null) m['spAsc'] = transitSetpoint;
    if (decoSetpoint != null) m['spDec'] = decoSetpoint;
    if (lastStopDepthMeters != null) m['last'] = lastStopDepthMeters;
    if (ocSac != null) m['ocSac'] = ocSac;
    if (decoSwitchDepthMeters != null) m['spSwM'] = decoSwitchDepthMeters;
    // Only non-defaults, so plans saved before #417 serialise as before.
    if (overhead) m['ovh'] = true;
    if (exitTimeFactor != 1.0) m['exitF'] = exitTimeFactor;
    return m;
  }

  factory DivePlanSettings.fromJson(Map<String, dynamic> j) =>
      DivePlanSettings(
        gfLow: j['gfLo'] as int?,
        gfHigh: j['gfHi'] as int?,
        vpmbConservatism: j['vpmb'] as int?,
        useVpmb: j['useVpmb'] as bool?,
        ascentRateMpm: j['asc'] as int?,
        descentRateMpm: j['des'] as int?,
        bottomSetpoint: (j['spBot'] as num?)?.toDouble(),
        transitSetpoint: (j['spAsc'] as num?)?.toDouble(),
        decoSetpoint: (j['spDec'] as num?)?.toDouble(),
        lastStopDepthMeters: (j['last'] as num?)?.toDouble(),
        ocSac: j['ocSac'] as int?,
        decoSwitchDepthMeters: (j['spSwM'] as num?)?.toDouble(),
        overhead: j['ovh'] as bool? ?? false,
        exitTimeFactor: (j['exitF'] as num?)?.toDouble() ?? 1.0,
      );

  DivePlanSettings copyWith({
    int? gfLow,
    int? gfHigh,
    int? vpmbConservatism,
    bool? useVpmb,
    int? ascentRateMpm,
    int? descentRateMpm,
    double? bottomSetpoint,
    double? transitSetpoint,
    double? decoSetpoint,
    double? lastStopDepthMeters,
    int? ocSac,
    double? decoSwitchDepthMeters,
    bool? overhead,
    double? exitTimeFactor,
  }) =>
      DivePlanSettings(
        gfLow: gfLow ?? this.gfLow,
        gfHigh: gfHigh ?? this.gfHigh,
        vpmbConservatism: vpmbConservatism ?? this.vpmbConservatism,
        useVpmb: useVpmb ?? this.useVpmb,
        ascentRateMpm: ascentRateMpm ?? this.ascentRateMpm,
        descentRateMpm: descentRateMpm ?? this.descentRateMpm,
        bottomSetpoint: bottomSetpoint ?? this.bottomSetpoint,
        transitSetpoint: transitSetpoint ?? this.transitSetpoint,
        decoSetpoint: decoSetpoint ?? this.decoSetpoint,
        lastStopDepthMeters:
            lastStopDepthMeters ?? this.lastStopDepthMeters,
        ocSac: ocSac ?? this.ocSac,
        decoSwitchDepthMeters:
            decoSwitchDepthMeters ?? this.decoSwitchDepthMeters,
        overhead: overhead ?? this.overhead,
        exitTimeFactor: exitTimeFactor ?? this.exitTimeFactor,
      );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DivePlanSettings &&
          other.gfLow == gfLow &&
          other.gfHigh == gfHigh &&
          other.vpmbConservatism == vpmbConservatism &&
          other.useVpmb == useVpmb &&
          other.ascentRateMpm == ascentRateMpm &&
          other.descentRateMpm == descentRateMpm &&
          other.bottomSetpoint == bottomSetpoint &&
          other.transitSetpoint == transitSetpoint &&
          other.decoSetpoint == decoSetpoint &&
          other.lastStopDepthMeters == lastStopDepthMeters &&
          other.ocSac == ocSac &&
          other.decoSwitchDepthMeters == decoSwitchDepthMeters &&
          other.overhead == overhead &&
          other.exitTimeFactor == exitTimeFactor;

  @override
  int get hashCode => Object.hash(
        gfLow,
        gfHigh,
        vpmbConservatism,
        useVpmb,
        ascentRateMpm,
        descentRateMpm,
        bottomSetpoint,
        transitSetpoint,
        decoSetpoint,
        lastStopDepthMeters,
        ocSac,
        decoSwitchDepthMeters,
        overhead,
        exitTimeFactor,
      );
}

enum DivePlanMode { cc, oc }

/// Encoders / decoders for the JSON columns. Kept as top-level
/// functions so the DAO doesn't reach into instance state.
String encodeGases(List<DivePlanGas> gases) =>
    jsonEncode(gases.map((g) => g.toJson()).toList());

List<DivePlanGas> decodeGases(String s) =>
    (jsonDecode(s) as List).map((j) => DivePlanGas.fromJson(j as Map<String, dynamic>)).toList();

String encodeSegments(List<DivePlanSegment> segs) =>
    jsonEncode(segs.map((s) => s.toJson()).toList());

List<DivePlanSegment> decodeSegments(String s) => (jsonDecode(s) as List)
    .map((j) => DivePlanSegment.fromJson(j as Map<String, dynamic>))
    .toList();

String encodeBailout(List<DivePlanBailoutBottle> bs) =>
    jsonEncode(bs.map((b) => b.toJson()).toList());

List<DivePlanBailoutBottle> decodeBailout(String s) =>
    (jsonDecode(s) as List)
        .map((j) => DivePlanBailoutBottle.fromJson(j as Map<String, dynamic>))
        .toList();

String? encodeSettings(DivePlanSettings? s) =>
    s == null ? null : jsonEncode(s.toJson());

DivePlanSettings? decodeSettings(String? s) =>
    s == null ? null : DivePlanSettings.fromJson(jsonDecode(s) as Map<String, dynamic>);
