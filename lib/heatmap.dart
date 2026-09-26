import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

@immutable
class SignalPoint {
  final double x; // 0–1 relative to image width
  final double y; // 0–1 relative to image height
  final double rssi;
  const SignalPoint(this.x, this.y, this.rssi);

  @override
  bool operator ==(Object other) =>
      other is SignalPoint && other.x == x && other.y == y && other.rssi == rssi;

  @override
  int get hashCode => Object.hash(x, y, rssi);
}

const double kRssiStrong = -30;
const double kRssiWeak = -90;

// Band centres line up with the Excellent / Good / Fair / Dead-zone thresholds
const List<(double, Color)> _colorStops = [
  (-30.0, Color(0xFF00873D)),
  (-50.0, Color(0xFF4CAF50)),
  (-60.0, Color(0xFFFFEB3B)),
  (-70.0, Color(0xFFFF9800)),
  (-78.0, Color(0xFFF44336)),
  (-90.0, Color(0xFF8E0000)),
];

// FR-13: continuous scale — dead zone (< −75 dBm) falls in the red range
Color rssiColor(double rssi) {
  final v = rssi.clamp(kRssiWeak, kRssiStrong);
  for (var i = 0; i < _colorStops.length - 1; i++) {
    final (hi, cHi) = _colorStops[i];
    final (lo, cLo) = _colorStops[i + 1];
    if (v >= lo) return Color.lerp(cLo, cHi, (v - lo) / (hi - lo))!;
  }
  return _colorStops.last.$2;
}

String rssiQuality(double rssi) {
  if (rssi >= -55) return 'Excellent';
  if (rssi >= -65) return 'Good';
  if (rssi >= -75) return 'Fair';
  return 'Dead zone';
}

// Inverse Distance Weighting (power 2). `aspect` = height / width, so distances
// are measured in real proportions on non-square floor plans.
double interpolateRssi(List<SignalPoint> points, double rx, double ry, double aspect) {
  double weightSum = 0, valueSum = 0;
  for (final p in points) {
    final dx = rx - p.x;
    final dy = (ry - p.y) * aspect;
    final d2 = dx * dx + dy * dy;
    if (d2 < 1e-8) return p.rssi;
    final w = 1 / d2;
    valueSum += w * p.rssi;
    weightSum += w;
  }
  return valueSum / weightSum;
}

// ── FR-12: smooth heatmap ────────────────────────────────────────────────────
// IDW is sampled on a coarse mesh and the GPU blends colours across each
// triangle, giving continuous gradients. Wrap in a RepaintBoundary so it only
// recomputes when the points change.

class HeatmapPainter extends CustomPainter {
  final List<SignalPoint> points;
  HeatmapPainter(List<SignalPoint> points) : points = List.unmodifiable(points);

  static const _cols = 60;

  @override
  void paint(Canvas canvas, Size size) {
    if (points.isEmpty || size.isEmpty) return;
    final aspect = size.height / size.width;
    final rows = max(1, min(200, (_cols * aspect).round()));
    final nodes = (_cols + 1) * (rows + 1);

    final positions = Float32List(nodes * 2);
    final colors = Int32List(nodes);
    var n = 0;
    for (var j = 0; j <= rows; j++) {
      final ry = j / rows;
      for (var i = 0; i <= _cols; i++) {
        final rx = i / _cols;
        positions[n * 2] = rx * size.width;
        positions[n * 2 + 1] = ry * size.height;
        colors[n] = rssiColor(interpolateRssi(points, rx, ry, aspect)).toARGB32();
        n++;
      }
    }

    final indices = Uint16List(_cols * rows * 6);
    var k = 0;
    for (var j = 0; j < rows; j++) {
      for (var i = 0; i < _cols; i++) {
        final a = j * (_cols + 1) + i;
        final b = a + 1;
        final c = a + _cols + 1;
        final d = c + 1;
        indices[k++] = a;
        indices[k++] = b;
        indices[k++] = c;
        indices[k++] = b;
        indices[k++] = d;
        indices[k++] = c;
      }
    }

    final vertices = ui.Vertices.raw(
      ui.VertexMode.triangles,
      positions,
      colors: colors,
      indices: indices,
    );
    canvas.drawVertices(vertices, BlendMode.dst, Paint());
    vertices.dispose();
  }

  @override
  bool shouldRepaint(HeatmapPainter old) => !listEquals(old.points, points);
}

// ── Grid overlay ─────────────────────────────────────────────────────────────
// With a known real-world width the grid is in metres (like a ruler);
// otherwise it is a lettered table: columns A–J, rows 1, 2, 3…

const _letterColumns = 10;
const _meterSteps = [0.5, 1.0, 2.0, 5.0, 10.0, 20.0, 50.0];
const _minCellPx = 28.0;

({double cellPx, double? stepMeters}) _gridSpec(Size size, double? widthMeters) {
  if (widthMeters == null || widthMeters <= 0) {
    return (cellPx: size.width / _letterColumns, stepMeters: null);
  }
  final pxPerMeter = size.width / widthMeters;
  final step = _meterSteps.firstWhere(
    (s) => s * pxPerMeter >= _minCellPx,
    orElse: () => _meterSteps.last,
  );
  return (cellPx: step * pxPerMeter, stepMeters: step);
}

String _fmtMeters(double v) =>
    v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);

// Human-readable location of a relative point, matching the grid labels
String gridPositionLabel(Offset rel, Size size, double? widthMeters) {
  final spec = _gridSpec(size, widthMeters);
  if (spec.stepMeters == null) {
    final col = min(_letterColumns - 1, (rel.dx * _letterColumns).floor());
    final row = (rel.dy * size.height / spec.cellPx).floor() + 1;
    return 'Cell ${String.fromCharCode(65 + col)}$row';
  }
  final heightMeters = widthMeters! * size.height / size.width;
  return 'x ${(rel.dx * widthMeters).toStringAsFixed(1)} m, '
      'y ${(rel.dy * heightMeters).toStringAsFixed(1)} m';
}

class GridPainter extends CustomPainter {
  final double? widthMeters;
  const GridPainter({this.widthMeters});

  @override
  void paint(Canvas canvas, Size size) {
    final spec = _gridSpec(size, widthMeters);
    final cell = spec.cellPx;
    final line = Paint()
      ..color = Colors.black.withValues(alpha: 0.2)
      ..strokeWidth = 0.8;

    for (var x = cell; x < size.width; x += cell) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), line);
    }
    for (var y = cell; y < size.height; y += cell) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), line);
    }

    final step = spec.stepMeters;
    if (step == null) {
      final rows = (size.height / cell).ceil();
      for (var i = 0; i < _letterColumns; i++) {
        _label(canvas, String.fromCharCode(65 + i), Offset(cell * (i + 0.5), 8));
      }
      for (var j = 0; j < rows; j++) {
        _label(canvas, '${j + 1}', Offset(8, cell * (j + 0.5)));
      }
    } else {
      _label(canvas, '0 m', const Offset(12, 8));
      var i = 1;
      for (var x = cell; x < size.width - 8; x += cell, i++) {
        _label(canvas, _fmtMeters(i * step), Offset(x, 8));
      }
      var j = 1;
      for (var y = cell; y < size.height - 8; y += cell, j++) {
        _label(canvas, _fmtMeters(j * step), Offset(10, y));
      }
    }
  }

  void _label(Canvas canvas, String text, Offset center) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: const TextStyle(fontSize: 9, color: Colors.black87, fontWeight: FontWeight.w600),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final box = Rect.fromCenter(center: center, width: tp.width + 6, height: tp.height + 2);
    canvas.drawRRect(
      RRect.fromRectAndRadius(box, const Radius.circular(3)),
      Paint()..color = Colors.white.withValues(alpha: 0.75),
    );
    tp.paint(canvas, Offset(box.left + 3, box.top + 1));
    tp.dispose();
  }

  @override
  bool shouldRepaint(GridPainter old) => old.widthMeters != widthMeters;
}

// ── Long-press probe: shows the interpolated signal under the finger ────────

class SignalProbe extends StatelessWidget {
  final List<SignalPoint> points;
  final Offset rel;
  final Size size;
  final double? widthMeters;

  const SignalProbe({
    super.key,
    required this.points,
    required this.rel,
    required this.size,
    this.widthMeters,
  });

  @override
  Widget build(BuildContext context) {
    const bubbleWidth = 130.0;
    final px = rel.dx * size.width;
    final py = rel.dy * size.height;
    final rssi = points.isEmpty
        ? null
        : interpolateRssi(points, rel.dx, rel.dy, size.height / size.width);
    final left = (px - bubbleWidth / 2).clamp(0.0, max(0.0, size.width - bubbleWidth)).toDouble();
    final top = py - 84 < 0 ? py + 20 : py - 84;

    return Positioned.fill(
      child: IgnorePointer(
        child: Stack(
          children: [
            Positioned(
              left: px - 9,
              top: py - 9,
              child: Container(
                width: 18,
                height: 18,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: Colors.black87, width: 2),
                  color: Colors.white.withValues(alpha: 0.4),
                ),
              ),
            ),
            Positioned(
              left: left,
              top: top,
              width: bubbleWidth,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: Colors.black87,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      rssi != null ? '${rssi.round()} dBm' : 'No data yet',
                      style: TextStyle(
                        color: rssi != null ? rssiColor(rssi) : Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    if (rssi != null)
                      Text(rssiQuality(rssi),
                          style: const TextStyle(color: Colors.white, fontSize: 11)),
                    Text(
                      gridPositionLabel(rel, size, widthMeters),
                      style: const TextStyle(color: Colors.white70, fontSize: 10),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Map layer toggle button (Grid / Heatmap) ─────────────────────────────────

class MapLayerToggle extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const MapLayerToggle({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;
    final fg = selected ? Colors.white : Colors.grey.shade700;
    return Material(
      color: selected ? primary : Colors.white.withValues(alpha: 0.92),
      borderRadius: BorderRadius.circular(8),
      elevation: 2,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: SizedBox(
          width: 56,
          height: 48,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 20, color: fg),
              Text(label, style: TextStyle(fontSize: 9, color: fg, fontWeight: FontWeight.w600)),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Continuous colour-bar legend ─────────────────────────────────────────────

class HeatmapLegend extends StatelessWidget {
  final Widget? trailing;
  const HeatmapLegend({super.key, this.trailing});

  static const _ticks = [-30, -40, -50, -60, -70, -80, -90];

  @override
  Widget build(BuildContext context) {
    final grey = Colors.grey.shade600;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: Colors.grey.shade200)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Text('Strong', style: TextStyle(fontSize: 10, color: grey)),
                    const Spacer(),
                    const Text('Signal (dBm)',
                        style: TextStyle(fontSize: 10, fontWeight: FontWeight.w600)),
                    const Spacer(),
                    Text('Weak', style: TextStyle(fontSize: 10, color: grey)),
                  ],
                ),
                const SizedBox(height: 4),
                Container(
                  height: 10,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(3),
                    gradient: LinearGradient(
                      colors: [for (final (_, c) in _colorStops) c],
                      stops: [
                        for (final (v, _) in _colorStops)
                          (kRssiStrong - v) / (kRssiStrong - kRssiWeak),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 2),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    for (final t in _ticks)
                      Text('$t', style: TextStyle(fontSize: 9, color: grey)),
                  ],
                ),
              ],
            ),
          ),
          if (trailing != null) ...[
            const SizedBox(width: 8),
            trailing!,
          ],
        ],
      ),
    );
  }
}
