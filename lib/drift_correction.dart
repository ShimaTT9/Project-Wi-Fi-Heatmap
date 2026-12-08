import 'dart:math';
import 'dart:ui' show Offset;
import 'signal_point.dart';

/// A walked path and its points after a drift correction.
class DriftFix {
  final List<Offset> path;
  final List<SignalPoint> points;
  const DriftFix(this.path, this.points);
}

/// Spreads a drift correction back along the walked path.
///
/// Dead reckoning adds a small error at every step, so when the user taps
/// the true position, the whole stretch walked since the last known position
/// is off, not only its end. The stretch starts at path index [from]: the
/// start point or the previous correction. The end of the path moves to
/// [target], [from] stays where it is, and every vertex between moves by the
/// same correction scaled by its share of the distance walked along the
/// stretch: a vertex half-way along moves half as far. When nothing was
/// walked since [from] (it is the last vertex), only that vertex moves.
///
/// Points recorded on the stretch ([pointPathIndex] gives each point's
/// vertex) move with their vertex. Points before [firstPoint] were recorded
/// on an earlier path, and stay where they are.
///
/// Distances use real proportions: [aspect] is the plan's height / width, as
/// in the heatmap. Coordinates stay within 0–1.
DriftFix spreadDriftCorrection({
  required List<Offset> path,
  required List<SignalPoint> points,
  required List<int> pointPathIndex,
  required int from,
  required Offset target,
  double aspect = 1,
  int firstPoint = 0,
}) {
  if (path.isEmpty) return DriftFix(const [], List.of(points));
  final last = path.length - 1;
  final start = from.clamp(0, last);
  final shift = target - path[last];

  // Share of the correction at each vertex: 0 up to the start of the
  // stretch, then the distance walked from there over the stretch's length
  final share = List<double>.filled(path.length, 0);
  if (start == last) {
    share[last] = 1;
  } else {
    final along = List<double>.filled(path.length, 0);
    var walked = 0.0;
    for (var k = start + 1; k <= last; k++) {
      final d = path[k] - path[k - 1];
      walked += sqrt(d.dx * d.dx + (d.dy * aspect) * (d.dy * aspect));
      along[k] = walked;
    }
    for (var k = start + 1; k <= last; k++) {
      // Steps held at the edge of the plan have no length: share by steps
      share[k] = walked > 0 ? along[k] / walked : (k - start) / (last - start);
    }
  }

  Offset moved(Offset p, double s) =>
      Offset((p.dx + shift.dx * s).clamp(0.0, 1.0), (p.dy + shift.dy * s).clamp(0.0, 1.0));

  final newPath = [
    for (var k = 0; k < last; k++) share[k] == 0 ? path[k] : moved(path[k], share[k]),
    Offset(target.dx.clamp(0.0, 1.0), target.dy.clamp(0.0, 1.0)),
  ];
  SignalPoint movedPoint(int i) {
    final p = points[i];
    if (i < firstPoint || i >= pointPathIndex.length) return p;
    final k = pointPathIndex[i];
    if (k < 0 || k > last || share[k] == 0) return p;
    final to = moved(Offset(p.x, p.y), share[k]);
    return p.movedTo(to.dx, to.dy);
  }

  return DriftFix(newPath, [for (var i = 0; i < points.length; i++) movedPoint(i)]);
}
