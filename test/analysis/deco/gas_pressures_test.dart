import 'package:ccrlogger/analysis/deco/gas_pressures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;

void main() {
  group('effectivePpo2Bar', () {
    const mix =
        DiveGasMix(oxygenPercent: 18, heliumPercent: 45, isDiluent: true);
    double at(double ambientBar, double setpointBar) => effectivePpo2Bar(
        ambientBar: ambientBar, mix: mix, setpointBar: setpointBar);

    test('on the loop it is the setpoint, capped at ambient', () {
      expect(at(7.013, 1.3), 1.3);
      expect(at(1.313, 1.6), 1.313);
    });

    test('on open circuit it is the O2 fraction times ambient', () {
      expect(at(7.013, 0), closeTo(0.18 * 7.013, 1e-12));
    });
  });
}
