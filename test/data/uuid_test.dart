import 'package:ccrlogger/data/uuid.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('uuidV4', () {
    test('is 36 lowercase characters with version 4 and the RFC variant', () {
      final v4 = RegExp(
        r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-'
        r'[0-9a-f]{12}$',
      );
      for (var i = 0; i < 1000; i++) {
        final id = uuidV4();
        expect(id, hasLength(36));
        expect(id, matches(v4));
      }
    });

    test('does not repeat', () {
      const calls = 10000;
      expect({for (var i = 0; i < calls; i++) uuidV4()}, hasLength(calls));
    });
  });

  group('uuidFromBytes', () {
    test('stamps version and variant and keeps every other bit', () {
      expect(
        uuidFromBytes(List<int>.generate(16, (i) => i), version: 4),
        '00010203-0405-4607-8809-0a0b0c0d0e0f',
      );
      expect(
        uuidFromBytes(List<int>.filled(16, 0xff), version: 5),
        'ffffffff-ffff-5fff-bfff-ffffffffffff',
      );
    });

    test('reads only the first 16 bytes and leaves the input alone', () {
      final digest = List<int>.filled(20, 0);
      expect(
        uuidFromBytes(digest, version: 5),
        '00000000-0000-5000-8000-000000000000',
      );
      expect(digest, List<int>.filled(20, 0));
    });
  });
}
