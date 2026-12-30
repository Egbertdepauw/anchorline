/// What the panels of the dive detail screen share: the dive's gas lists, the
/// GF high its readouts are coloured against, and the replay callback.
library;

import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix, DiveTank;
import 'package:subsurface_core/data/models/sample_set.dart';

import '../../../analysis/deco/replay_result.dart';
import '../../../data/db/database.dart';
import '../../../data/models/stored_gas_json.dart';
import '../../notifiers/settings_notifier.dart';

/// Replays the dive on screen under the algorithm and settings in force now.
/// The screen owns the engine, so every panel gets the same cached result.
/// [triggerSampleIdx] also captures the tissue state at that sample.
typedef ReplayDeco = DecoReplayResult Function(
  SampleSet samples,
  List<DiveGasMix> gasMixes, {
  int? triggerSampleIdx,
});

/// Decode gas mixes from the dive's JSON column.
List<DiveGasMix> decodeDiveGasMixes(Dive dive) =>
    decodeGasMixesJson(dive.gasMixesJson, onMalformed: OnMalformedJson.fail);

/// Decode tanks from the dive's JSON column. Returns `[]` when null.
List<DiveTank> decodeDiveTanks(Dive dive) =>
    decodeTanksJson(dive.tanksJson, onMalformed: OnMalformedJson.fail);

/// GF high (percent) that GF99 readouts are coloured against: the one the
/// computer logged for this dive, else the planner's. One value for the GF
/// tile and every crosshair so they never disagree on a colour.
double effectiveGfHigh(Dive dive, SettingsNotifier settings) =>
    (dive.gfHigh ?? settings.plannerGfHigh).toDouble();
