import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'mcs.dart';
import 'signal_point.dart';

export 'signal_point.dart';

const double kRssiStrong = -30;
const double kRssiWeak = -90;

// Heatmap is drawn semi-transparent so the floor plan stays readable
const double kHeatmapOpacity = 0.55;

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
Color rssiColor(double rssi) => _scaleColor(_colorStops, rssi);

// Colour of `value` on a scale of (value, colour) stops, best value first.
// With `log`, the colours change evenly per ratio instead of per unit.
Color _scaleColor(List<(double, Color)> stops, double value, {bool logScale = false}) {
  double t(double v) => logScale ? log(v) : v;
  final v = t(value.clamp(stops.last.$1, stops.first.$1));
  for (var i = 0; i < stops.length - 1; i++) {
    final (hi, cHi) = stops[i];
    final (lo, cLo) = stops[i + 1];
    if (v >= t(lo)) return Color.lerp(cLo, cHi, (v - t(lo)) / (t(hi) - t(lo)))!;
  }
  return stops.last.$2;
}

// Quality bands, strongest first: (name, lowest dBm in the band)
const List<(String, double)> kQualityBands = [
  ('Excellent', -55),
  ('Good', -65),
  ('Fair', -75),
  ('Dead zone', double.negativeInfinity),
];

int qualityBand(double rssi) => kQualityBands.indexWhere((b) => rssi >= b.$2);

String rssiQuality(double rssi) => kQualityBands[qualityBand(rssi)].$1;

final LinearGradient rssiLegendGradient = MapMetric.signal.gradient;

// ── Map layers: signal, link speed, MCS ──────────────────────────────────────
// The heatmap, the dots, the probe and the legend show one value at a time.
// Link speed is the rate Android reported at each point. MCS is worked out
// from that rate with the 802.11 formula (mcs.dart), so it is an estimate.
// A point without the value is left out of that layer.

enum MapMetric { signal, speed, mcs }

// Log scale: Wi-Fi rates span 6 Mbps to over 1 Gbps
const List<(double, Color)> _speedStops = [
  (1000.0, Color(0xFF00873D)),
  (400.0, Color(0xFF4CAF50)),
  (160.0, Color(0xFFFFEB3B)),
  (63.0, Color(0xFFFF9800)),
  (25.0, Color(0xFFF44336)),
  (10.0, Color(0xFF8E0000)),
];

// 1024-QAM (10–11), 256-QAM (8–9), 64-QAM (5–7), 16-QAM (3–4), BPSK/QPSK (0–2)
const List<(double, Color)> _mcsStops = [
  (11.0, Color(0xFF00873D)),
  (9.0, Color(0xFF4CAF50)),
  (7.0, Color(0xFFFFEB3B)),
  (5.0, Color(0xFFFF9800)),
  (3.0, Color(0xFFF44336)),
  (0.0, Color(0xFF8E0000)),
];

final _mcsOf = Expando<McsEstimate>();
final _noMcs = Expando<bool>();

/// MCS worked out from the point's link speed, standard and channel width;
/// null when the speed is unknown, the link is legacy 802.11a/b/g (or ad), or
/// no MCS gives that speed. Surveys saved before the MCS layer have no
/// standard or width, so their estimate tries the newest standard first.
McsEstimate? pointMcs(SignalPoint p) {
  final cached = _mcsOf[p];
  if (cached != null || _noMcs[p] == true) return cached;
  final mbps = p.linkMbps;
  final code = p.standardCode;
  final estimate = mbps == null || (code != null && phyFromStandardCode(code) == null)
      ? null
      : estimateMcs(
          mbps,
          negotiated: phyFromStandardCode(code),
          apWidthMhz: p.widthMhz,
          frequencyMhz: p.frequencyMhz,
        );
  if (estimate == null) {
    _noMcs[p] = true;
  } else {
    _mcsOf[p] = estimate;
  }
  return estimate;
}

extension MapMetricScale on MapMetric {
  /// Legend title and menu item
  String get title => switch (this) {
        MapMetric.signal => 'Signal (dBm)',
        MapMetric.speed => 'Link speed (Mbps)',
        MapMetric.mcs => 'MCS (estimated)',
      };

  /// Words at the two ends of the legend
  (String, String) get ends => switch (this) {
        MapMetric.signal => ('Strong', 'Weak'),
        MapMetric.speed => ('Fast', 'Slow'),
        MapMetric.mcs => ('High', 'Low'),
      };

  List<(double, Color)> get _stops => switch (this) {
        MapMetric.signal => _colorStops,
        MapMetric.speed => _speedStops,
        MapMetric.mcs => _mcsStops,
      };

  bool get _log => this == MapMetric.speed;

  List<double> get ticks => switch (this) {
        MapMetric.signal => const [-30, -40, -50, -60, -70, -80, -90],
        MapMetric.speed => const [1000, 500, 200, 100, 50, 20, 10],
        MapMetric.mcs => const [11, 9, 7, 5, 3, 0],
      };

  /// The point's value on this layer, or null when it has none.
  double? valueOf(SignalPoint p) => switch (this) {
        MapMetric.signal => p.rssi,
        MapMetric.speed => p.linkMbps?.toDouble(),
        MapMetric.mcs => pointMcs(p)?.best.mcs.toDouble(),
      };

  Color color(double value) => _scaleColor(_stops, value, logScale: _log);

  /// Where `value` sits on the legend bar: 0 at the best end, 1 at the worst.
  double fraction(double value) {
    double t(double v) => _log ? log(v) : v;
    final best = t(_stops.first.$1);
    final worst = t(_stops.last.$1);
    return ((best - t(value)) / (best - worst)).clamp(0.0, 1.0);
  }

  LinearGradient get gradient => LinearGradient(
        colors: [for (final (_, c) in _stops) c],
        stops: [for (final (v, _) in _stops) fraction(v)],
      );

  /// The value as the probe shows it, e.g. "-62 dBm", "433 Mbps", "MCS 7".
  String format(double value) => switch (this) {
        MapMetric.signal => '${value.round()} dBm',
        MapMetric.speed => '${value.round()} Mbps',
        MapMetric.mcs => 'MCS ${value.round()}',
      };

  /// The probe's second line: quality band, or the modulation of the MCS.
  String describe(double value) => switch (this) {
        MapMetric.signal => rssiQuality(value),
        MapMetric.speed => 'Link speed',
        MapMetric.mcs => mcsModulation(value.round()),
      };
}

/// The points that have a value on `metric`, and their values.
({List<SignalPoint> points, List<double> values}) metricValues(
    List<SignalPoint> points, MapMetric metric) {
  final kept = <SignalPoint>[];
  final values = <double>[];
  for (final p in points) {
    final v = metric.valueOf(p);
    if (v == null) continue;
    kept.add(p);
    values.add(v);
  }
  return (points: kept, values: values);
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

/// [interpolateRssi] for any layer: `values[i]` belongs to `points[i]`.
double interpolateValue(
    List<SignalPoint> points, List<double> values, double rx, double ry, double aspect) {
  double weightSum = 0, valueSum = 0;
  for (var i = 0; i < points.length; i++) {
    final p = points[i];
    final dx = rx - p.x;
    final dy = (ry - p.y) * aspect;
    final d2 = dx * dx + dy * dy;
    if (d2 < 1e-8) return values[i];
    final w = 1 / d2;
    valueSum += w * values[i];
    weightSum += w;
  }
  return valueSum / weightSum;
}

// ── Measured area only ───────────────────────────────────────────────────────
// IDW gives every spot a colour, however far it is from a measured point.
// With the reach on, the heatmap and the floor-area numbers cover only the
// floor within this distance of a point, and the rest is grey. 3 m is a
// first value to test.

const double kReachMeters = 3;
const double kReachShareOfWidth = 0.15; // until the scale is set
const Color kNotMeasuredColor = Color(0xFF9E9E9E);

/// The reach in floor plan widths, the unit [interpolateRssi] measures in.
double measuredReach(double? widthMeters) =>
    widthMeters != null && widthMeters > 0 ? kReachMeters / widthMeters : kReachShareOfWidth;

/// e.g. "3 m", or "15% of width" until the scale is set.
String measuredReachLabel(double? widthMeters) => widthMeters != null && widthMeters > 0
    ? '${_fmtMeters(kReachMeters)} m'
    : '${(kReachShareOfWidth * 100).round()}% of width';

/// Distance to the nearest point, in floor plan widths; `aspect` as in
/// [interpolateRssi].
double nearestPointDistance(List<SignalPoint> points, double rx, double ry, double aspect) {
  var best = double.infinity;
  for (final p in points) {
    final dx = rx - p.x;
    final dy = (ry - p.y) * aspect;
    best = min(best, dx * dx + dy * dy);
  }
  return sqrt(best);
}

// ── FR-12: smooth heatmap ────────────────────────────────────────────────────
// IDW is sampled on a coarse mesh and the GPU blends colours across each
// triangle, giving continuous gradients. Wrap in a RepaintBoundary so it only
// recomputes when the points change. With `reach` (floor plan widths), the
// floor further than that from every point turns grey instead.

class HeatmapPainter extends CustomPainter {
  final List<SignalPoint> points;
  final double? reach;
  final MapMetric metric;
  HeatmapPainter(List<SignalPoint> points, {this.reach, this.metric = MapMetric.signal})
      : points = List.unmodifiable(points);

  static const _cols = 60;
  // Past the reach, the colour turns grey over this share of it, which keeps
  // the edge smooth between the mesh nodes
  static const _fade = 0.2;

  @override
  void paint(Canvas canvas, Size size) {
    final (:points, :values) = metricValues(this.points, metric);
    if (points.isEmpty || size.isEmpty) return;
    final aspect = size.height / size.width;
    final rows = max(1, min(200, (_cols * aspect).round()));
    final nodes = (_cols + 1) * (rows + 1);
    final reach = this.reach;

    final positions = Float32List(nodes * 2);
    final colors = Int32List(nodes);
    var n = 0;
    for (var j = 0; j <= rows; j++) {
      final ry = j / rows;
      for (var i = 0; i <= _cols; i++) {
        final rx = i / _cols;
        positions[n * 2] = rx * size.width;
        positions[n * 2 + 1] = ry * size.height;
        var color = metric.color(interpolateValue(points, values, rx, ry, aspect));
        if (reach != null) {
          final past = nearestPointDistance(points, rx, ry, aspect) - reach;
          if (past > 0) {
            color = Color.lerp(color, kNotMeasuredColor, min(1.0, past / (reach * _fade)))!;
          }
        }
        colors[n] = color.toARGB32();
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
  bool shouldRepaint(HeatmapPainter old) =>
      !listEquals(old.points, points) || old.reach != reach || old.metric != metric;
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

// Lettered cell (e.g. "B3") of a relative point; `aspect` = height / width
String gridCellLabel(Offset rel, double aspect) {
  final col = min(_letterColumns - 1, (rel.dx * _letterColumns).floor());
  final row = (rel.dy * aspect * _letterColumns).floor() + 1;
  return '${String.fromCharCode(65 + col)}$row';
}

// Human-readable location of a relative point, matching the grid labels
String gridPositionLabel(Offset rel, Size size, double? widthMeters) {
  if (widthMeters == null || widthMeters <= 0) {
    return 'Cell ${gridCellLabel(rel, size.height / size.width)}';
  }
  final heightMeters = widthMeters * size.height / size.width;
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

// ── Walked path (Tracker PDR trail) ─────────────────────────────────────────

class WalkPathPainter extends CustomPainter {
  final List<Offset> path; // relative 0–1 coords
  const WalkPathPainter(this.path);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.blue.withValues(alpha: 0.7)
      ..strokeWidth = 3
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    final scaled = path.map((p) => Offset(p.dx * size.width, p.dy * size.height)).toList();
    for (var i = 0; i < scaled.length - 1; i++) {
      canvas.drawLine(scaled[i], scaled[i + 1], paint);
    }
  }

  @override
  bool shouldRepaint(WalkPathPainter old) => old.path != path;
}

// ── Long-press probe: shows the interpolated signal under the finger ────────

class SignalProbe extends StatelessWidget {
  final List<SignalPoint> points;
  final Offset rel;
  final Size size;
  final double? widthMeters;
  final double? reach; // as in HeatmapPainter: further away is not measured
  final MapMetric metric;

  const SignalProbe({
    super.key,
    required this.points,
    required this.rel,
    required this.size,
    this.widthMeters,
    this.reach,
    this.metric = MapMetric.signal,
  });

  @override
  Widget build(BuildContext context) {
    const bubbleWidth = 130.0;
    final px = rel.dx * size.width;
    final py = rel.dy * size.height;
    final aspect = size.height / size.width;
    final (:points, :values) = metricValues(this.points, metric);
    final value =
        points.isEmpty ? null : interpolateValue(points, values, rel.dx, rel.dy, aspect);
    final nearest = points.isEmpty ? null : nearestPointDistance(points, rel.dx, rel.dy, aspect);
    final reach = this.reach;
    final far = nearest != null && reach != null && nearest > reach;
    final width = widthMeters;
    final String? detail = value == null
        ? null
        : !far
            ? metric.describe(value)
            : width != null && width > 0
                ? 'Nearest point ${(nearest * width).toStringAsFixed(1)} m'
                : 'Far from the points';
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
                      value == null
                          ? metric == MapMetric.signal || this.points.isEmpty
                              ? 'No data yet'
                              : 'No ${metric == MapMetric.mcs ? 'MCS' : 'link speed'}'
                          : far
                              ? 'Not measured'
                              : metric.format(value),
                      style: TextStyle(
                        color: value != null && !far ? metric.color(value) : Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    if (detail != null)
                      Text(detail, style: const TextStyle(color: Colors.white, fontSize: 11)),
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

// ── Grid / Heatmap / reach switches ──────────────────────────────────────────
// Sits in a strip above the floor plan so it never covers the plan or the
// grid labels. On a narrow screen the switches move under the leading chip.

class MapLayerBar extends StatelessWidget {
  final bool showGrid;
  final bool showHeatmap;
  final bool measuredOnly; // grey beyond the reach of the points
  final ValueChanged<bool> onGridChanged;
  final ValueChanged<bool> onHeatmapChanged;
  final ValueChanged<bool> onMeasuredOnlyChanged;
  final double? widthMeters; // for the reach shown on its switch
  final Widget? leading; // on the left, such as the AP filter

  const MapLayerBar({
    super.key,
    required this.showGrid,
    required this.showHeatmap,
    required this.measuredOnly,
    required this.onGridChanged,
    required this.onHeatmapChanged,
    required this.onMeasuredOnlyChanged,
    this.widthMeters,
    this.leading,
  });

  @override
  Widget build(BuildContext context) {
    FilterChip chip(IconData icon, String label, bool selected, ValueChanged<bool> onSelected,
            {String? tooltip}) =>
        FilterChip(
          avatar: Icon(icon, size: 16),
          label: Text(label),
          tooltip: tooltip,
          selected: selected,
          showCheckmark: false,
          visualDensity: VisualDensity.compact,
          onSelected: onSelected,
        );

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        runSpacing: 4,
        children: [
          leading ?? const SizedBox.shrink(),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              chip(Icons.grid_on, 'Grid', showGrid, onGridChanged),
              chip(Icons.blur_on, 'Heatmap', showHeatmap, onHeatmapChanged),
              chip(Icons.track_changes, measuredReachLabel(widthMeters), measuredOnly,
                  onMeasuredOnlyChanged,
                  tooltip: 'Grey beyond ${measuredReachLabel(widthMeters)} of a measured point'),
            ],
          ),
        ],
      ),
    );
  }
}

// ── Continuous colour-bar legend ─────────────────────────────────────────────
// With `onMetricChanged`, its title is a menu that picks the map layer.

class HeatmapLegend extends StatelessWidget {
  final Widget? trailing;
  final MapMetric metric;
  final ValueChanged<MapMetric>? onMetricChanged;
  const HeatmapLegend({
    super.key,
    this.trailing,
    this.metric = MapMetric.signal,
    this.onMetricChanged,
  });

  @override
  Widget build(BuildContext context) {
    final grey = Colors.grey.shade600;
    final (high, low) = metric.ends;
    final onChanged = onMetricChanged;
    const titleStyle = TextStyle(fontSize: 10, fontWeight: FontWeight.w600);
    final Widget title = onChanged == null
        ? Text(metric.title, style: titleStyle)
        : PopupMenuButton<MapMetric>(
            tooltip: 'Map layer',
            initialValue: metric,
            onSelected: onChanged,
            itemBuilder: (_) => [
              for (final m in MapMetric.values) PopupMenuItem(value: m, child: Text(m.title)),
            ],
            child: Container(
              padding: const EdgeInsets.fromLTRB(8, 2, 2, 2),
              decoration: BoxDecoration(
                color: Colors.grey.shade100,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.grey.shade300),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(metric.title, style: titleStyle),
                  const Icon(Icons.arrow_drop_down, size: 16),
                ],
              ),
            ),
          );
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
                    Text(high, style: TextStyle(fontSize: 10, color: grey)),
                    const Spacer(),
                    title,
                    const Spacer(),
                    Text(low, style: TextStyle(fontSize: 10, color: grey)),
                  ],
                ),
                const SizedBox(height: 4),
                Container(
                  height: 10,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(3),
                    gradient: metric.gradient,
                  ),
                ),
                const SizedBox(height: 2),
                // Each tick sits at its place on the bar; the end ones line
                // up with the bar's ends
                SizedBox(
                  height: 12,
                  child: Stack(
                    children: [
                      for (final t in metric.ticks)
                        Align(
                          alignment: Alignment(metric.fraction(t) * 2 - 1, 0),
                          child: Text(_fmtTick(t), style: TextStyle(fontSize: 9, color: grey)),
                        ),
                    ],
                  ),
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

  static String _fmtTick(double v) => v.round().toString();
}
