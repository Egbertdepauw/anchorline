import 'package:ccrlogger/data/models/stored_gas_json.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:subsurface_core/data/models/dive.dart' show DiveGasMix;

const _mixes = '[{"o2":10,"he":70,"dil":true},{"o2":50,"he":0,"dil":false}]';
const _tanks = '[{"slot":0,"usage":0,"name":"T1","serial":7,"beginBar":200,'
    '"endBar":150.5,"maxBar":232,"reserveBar":50}]';

const _malformed = {
  'not JSON': '{oops',
  'not a list': '{"o2":10}',
  'an entry that is no object': '[1]',
  'an entry with a field missing': '[{}]',
};

void main() {
  for (final onMalformed in OnMalformedJson.values) {
    group('$onMalformed', () {
      test('reads valid gas mixes', () {
        expect(decodeGasMixesJson(_mixes, onMalformed: onMalformed), const [
          DiveGasMix(oxygenPercent: 10, heliumPercent: 70, isDiluent: true),
          DiveGasMix(oxygenPercent: 50, heliumPercent: 0, isDiluent: false),
        ]);
      });

      test('reads valid tanks', () {
        final tank =
            decodeTanksJson(_tanks, onMalformed: onMalformed).single;
        expect(tank.name, 'T1');
        expect(tank.endPressureBar, 150.5);
      });

      test('no stored tanks is an empty list', () {
        expect(decodeTanksJson(null, onMalformed: onMalformed), isEmpty);
        expect(decodeTanksJson('', onMalformed: onMalformed), isEmpty);
      });
    });
  }

  for (final MapEntry(key: what, value: json) in _malformed.entries) {
    test('$what: fail throws, returnEmpty gives an empty list', () {
      expect(() => decodeGasMixesJson(json, onMalformed: OnMalformedJson.fail),
          throwsA(anything));
      expect(() => decodeTanksJson(json, onMalformed: OnMalformedJson.fail),
          throwsA(anything));
      expect(
          decodeGasMixesJson(json, onMalformed: OnMalformedJson.returnEmpty),
          isEmpty);
      expect(decodeTanksJson(json, onMalformed: OnMalformedJson.returnEmpty),
          isEmpty);
    });
  }

  test('an empty gas mix column is malformed', () {
    expect(() => decodeGasMixesJson('', onMalformed: OnMalformedJson.fail),
        throwsFormatException);
    expect(decodeGasMixesJson('', onMalformed: OnMalformedJson.returnEmpty),
        isEmpty);
  });
}
