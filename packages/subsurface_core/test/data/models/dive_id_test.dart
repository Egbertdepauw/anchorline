import 'package:subsurface_core/subsurface_core.dart';
import 'package:test/test.dart';

void main() {
  test('generateDiveId keeps its ids; these literals must never change', () {
    // Ids are frozen: a changed one duplicates every dive a user has. If this
    // fails, the code is wrong, not the literal.
    expect(
      generateDiveId(0xB89641E4, 718, 0x69E4A356),
      'ab00bc77ae9d10b58800638afd7842d4',
    );
    expect(
      generateDiveId(0xB89641E4, 0, 1700000000),
      '78f69a62abd2f03c019a158f3e30dbbd',
    );
  });
}
