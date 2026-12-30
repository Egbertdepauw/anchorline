import 'package:ccrlogger/analysis/oxygen_toxicity.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('CNS limits: the NOAA points, and linear in between', () {
    expect(cnsLimitMinutes(0.5), 720);
    expect(cnsLimitMinutes(1.0), closeTo(300, 1e-9));
    expect(cnsLimitMinutes(1.3), closeTo(180, 1e-9));
    expect(cnsLimitMinutes(1.35), closeTo(165, 1e-9));
    expect(cnsLimitMinutes(1.6), 45);
  });

  test('CNS: no clock below 0.5 bar, and the 1.6 limit above 1.6', () {
    expect(cnsLimitMinutes(0.49), isNull);
    expect(cnsLimitMinutes(1.8), 45);
  });

  test('OTU per minute: 1 at 1.0 bar, 0 up to 0.5 bar', () {
    expect(otuPerMinute(0.21), 0);
    expect(otuPerMinute(0.5), 0);
    expect(otuPerMinute(1.0), 1);
    // 1.6 to the power 5/6.
    expect(otuPerMinute(1.3), closeTo(1.479, 0.001));
  });

  test('legs add up', () {
    final e = OxygenExposure()
      ..addLeg(ppo2Bar: 1.3, seconds: 90 * 60)
      ..addLeg(ppo2Bar: 1.0, seconds: 30 * 60)
      ..addLeg(ppo2Bar: 0.21, seconds: 3600);
    expect(e.cnsPercent, closeTo(50 + 10, 1e-9));
    expect(e.otu, closeTo(90 * otuPerMinute(1.3) + 30, 1e-9));
  });
}
