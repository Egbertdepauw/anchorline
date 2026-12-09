import 'package:ccrlogger/analysis/bailout/overhead_default.dart';
import 'package:flutter_test/flutter_test.dart';

OverheadCandidate _c(String? site, int t, bool v) =>
    (siteName: site, startTime: t, overhead: v);

void main() {
  bool resolve({
    bool? stored,
    String? site = 'Ressel',
    int start = 1000,
    List<OverheadCandidate> candidates = const [],
  }) =>
      resolveOverhead(
        stored: stored,
        siteName: site,
        startTime: start,
        candidates: candidates,
      );

  test('a stored value wins over the site default', () {
    final c = [_c('Ressel', 500, true)];
    expect(resolve(stored: false, candidates: c), isFalse);
    expect(resolve(stored: true, candidates: const []), isTrue);
  });

  test('inherits the most recent earlier dive at the same site', () {
    expect(
      resolve(candidates: [
        _c('Ressel', 100, false),
        _c('Ressel', 500, true),
        _c('Ressel', 300, false),
      ]),
      isTrue,
    );
    expect(
      resolve(candidates: [_c('Ressel', 100, true), _c('Ressel', 500, false)]),
      isFalse,
    );
  });

  test('a later or simultaneous dive is ignored', () {
    expect(resolve(candidates: [_c('Ressel', 2000, true)]), isFalse);
    expect(resolve(candidates: [_c('Ressel', 1000, true)]), isFalse);
  });

  test('other sites are ignored', () {
    expect(resolve(candidates: [_c('Landenouse', 500, true)]), isFalse);
  });

  test('site match is trimmed and case-insensitive', () {
    expect(
      resolve(site: '  RESSEL ', candidates: [_c('ressel', 500, true)]),
      isTrue,
    );
    expect(
      resolve(site: 'Ressel', candidates: [_c(' Ressel  ', 500, true)]),
      isTrue,
    );
  });

  test('a missing or blank site gives false', () {
    final c = [_c(null, 500, true), _c('  ', 600, true)];
    expect(resolve(site: null, candidates: c), isFalse);
    expect(resolve(site: '   ', candidates: c), isFalse);
  });
}
