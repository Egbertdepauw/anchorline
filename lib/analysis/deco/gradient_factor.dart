/// Gradient factor of one tissue compartment, as a percentage of the
/// Bühlmann M-value gradient at a given ambient pressure.
///
/// Evaluated at the current ambient pressure this is GF99 as a Shearwater
/// shows it; evaluated at the surface pressure it is SurfGF ("what GF would
/// this tissue be at if you surfaced now").
library;

/// `(P_tissue − P_amb) / (M(P_amb) − P_amb) × 100`, with
/// `M(P_amb) = a + P_amb / b`. [a] and [b] are the coefficients already
/// blended by the tissue's N2/He share.
///
/// Returns 0 when the tissue is not supersaturated: an on-gassing tissue
/// has no gradient to compare, and a negative GF only confuses a reader.
/// Also 0 when the allowed gradient is not positive, which the ZHL-16C
/// coefficients never produce at diving pressures but would divide by zero.
///
/// [allowedScale] shrinks the allowed gradient (VPM-B conservatism); 1.0 is
/// plain Bühlmann.
double gradientFactorPct({
  required double tissueLoadBar,
  required double ambientBar,
  required double a,
  required double b,
  double allowedScale = 1.0,
}) {
  final supersat = tissueLoadBar - ambientBar;
  if (supersat <= 0) return 0.0;
  final allowed = (a + ambientBar / b - ambientBar) * allowedScale;
  if (allowed <= 0) return 0.0;
  return supersat / allowed * 100.0;
}
