import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'access_points.dart';
import 'geotag.dart';
import 'heatmap.dart';
import 'wifi_link.dart';

// ── Signal summary ───────────────────────────────────────────────────────────
// Stats of the measured points, plus how much of the floor falls in each
// quality band — sampled from the same IDW surface the heatmap draws. With
// `measuredOnly`, the floor beyond the reach of every point counts as not
// measured instead, as the heatmap greys it.

class SignalSummary {
  final int count;
  final double average;
  final double strongest;
  final double weakest;
  final List<double> coverage; // share of floor area (0–1) per kQualityBands entry
  final double? notMeasured; // share of floor area beyond the reach; null without it
  final double? floorAreaM2; // known only once the scale is set
  final String? network; // the SSID most points were measured on
  final int apCount; // distinct access points (BSSIDs) the points came from

  const SignalSummary({
    required this.count,
    required this.average,
    required this.strongest,
    required this.weakest,
    required this.coverage,
    this.notMeasured,
    this.floorAreaM2,
    this.network,
    this.apCount = 0,
  });

  double? bandAreaM2(int band) => _area(coverage[band]);
  double? get notMeasuredAreaM2 => notMeasured == null ? null : _area(notMeasured!);
  double? _area(double share) => floorAreaM2 == null ? null : floorAreaM2! * share;
}

const _coverageCols = 60;

// `aspect` = floor plan height / width. Returns null when nothing is measured.
SignalSummary? summarizeSignal(List<SignalPoint> points, double aspect,
    {double? widthMeters, bool measuredOnly = false}) {
  if (points.isEmpty) return null;
  final rows = max(1, (_coverageCols * aspect).round());
  final reach = measuredOnly ? measuredReach(widthMeters) : null;
  final counts = List.filled(kQualityBands.length, 0);
  var far = 0;
  for (var j = 0; j < rows; j++) {
    for (var i = 0; i < _coverageCols; i++) {
      final rx = (i + 0.5) / _coverageCols;
      final ry = (j + 0.5) / rows;
      if (reach != null && nearestPointDistance(points, rx, ry, aspect) > reach) {
        far++;
      } else {
        counts[qualityBand(interpolateRssi(points, rx, ry, aspect))]++;
      }
    }
  }
  final samples = rows * _coverageCols;
  final rssi = points.map((p) => p.rssi);
  final ssidCounts = <String, int>{};
  for (final p in points) {
    if (p.ssid case final ssid?) ssidCounts[ssid] = (ssidCounts[ssid] ?? 0) + 1;
  }
  return SignalSummary(
    count: points.length,
    average: rssi.reduce((a, b) => a + b) / points.length,
    strongest: rssi.reduce(max),
    weakest: rssi.reduce(min),
    coverage: [for (final c in counts) c / samples],
    notMeasured: reach == null ? null : far / samples,
    floorAreaM2:
        widthMeters != null && widthMeters > 0 ? widthMeters * widthMeters * aspect : null,
    network: ssidCounts.isEmpty
        ? null
        : ssidCounts.entries.reduce((a, b) => b.value > a.value ? b : a).key,
    apCount: {for (final p in points) ?p.bssid}.length,
  );
}

// e.g. "≥ -55 dBm", "-65 to -56 dBm", "< -75 dBm"
String qualityBandRange(int band) {
  final lo = kQualityBands[band].$2;
  if (band == 0) return '≥ ${lo.round()} dBm';
  final hi = kQualityBands[band - 1].$2.round();
  if (lo.isInfinite) return '< $hi dBm';
  return '${lo.round()} to ${hi - 1} dBm';
}

// Range of the not-measured row, e.g. "> 3 m"
String notMeasuredRange(double? widthMeters) => '> ${measuredReachLabel(widthMeters)}';

// The note under the floor-area rows
String floorAreaNote({required bool measuredOnly, double? widthMeters}) => measuredOnly
    ? 'Dots are measured values. Floor within ${measuredReachLabel(widthMeters)} of a dot is '
        'estimated by IDW interpolation; the rest is grey, not measured.'
    : 'Dots are measured values. The rest of the floor is estimated by IDW '
        'interpolation between them.';

// Heatmap colour at the middle of the band
Color qualityBandColor(int band) {
  final lo = max(kQualityBands[band].$2, kRssiWeak);
  final hi = band == 0 ? kRssiStrong : kQualityBands[band - 1].$2;
  return rssiColor((lo + hi) / 2);
}

String _two(int n) => n.toString().padLeft(2, '0');

String formatTimestamp(DateTime t) =>
    '${t.year}-${_two(t.month)}-${_two(t.day)} ${_two(t.hour)}:${_two(t.minute)}:${_two(t.second)}';

// For file names, e.g. 20260928_143005
String fileTimestamp(DateTime t) =>
    '${t.year}${_two(t.month)}${_two(t.day)}_${_two(t.hour)}${_two(t.minute)}${_two(t.second)}';

/// Where a survey was made: the most accurate location fix among its points,
/// and whether any point's location came from a mock-location app.
({GeoFix? fix, bool mocked}) surveyLocation(List<SignalPoint> points) => (
      fix: bestFix(points.map((p) => p.geo)),
      mocked: points.any((p) => p.geo?.mocked ?? false),
    );

// e.g. "GPS: 7.893612, 98.352249 ±12 m"
String surveyLocationLabel(({GeoFix? fix, bool mocked}) where) {
  final fix = where.fix;
  if (fix == null) return 'GPS: unavailable';
  return 'GPS: ${fix.label}${where.mocked ? ' (may be simulated)' : ''}';
}

// ── Measurement table (CSV and PDF) ──────────────────────────────────────────
// One row per measured point: position in metres once the scale is set,
// otherwise the lettered grid cell plus % across / down the plan; then the
// signal, the access point it came from and where the phone was. Unknown
// values are left empty.

/// The header row, then one row per point.
List<List<String>> signalTable(List<SignalPoint> points, double aspect, {double? widthMeters}) {
  final w = widthMeters != null && widthMeters > 0 ? widthMeters : null;
  return [
    [
      'no',
      if (w != null) ...['x_m', 'y_m'] else ...['cell', 'x_pct', 'y_pct'],
      'rssi_dbm', 'rssi_min', 'rssi_max', 'readings', 'quality',
      'ssid', 'bssid', 'band_ghz', 'channel', 'link_mbps', 'time',
      'lat', 'lon', 'gps_accuracy_m', 'gps_mock',
    ],
    for (var i = 0; i < points.length; i++) _tableRow(i + 1, points[i], aspect, w),
  ];
}

List<String> _tableRow(int no, SignalPoint p, double aspect, double? w) {
  final f = p.frequencyMhz;
  final g = p.geo;
  return [
    '$no',
    if (w != null) ...[
      (p.x * w).toStringAsFixed(2),
      (p.y * w * aspect).toStringAsFixed(2),
    ] else ...[
      gridCellLabel(Offset(p.x, p.y), aspect),
      (p.x * 100).toStringAsFixed(1),
      (p.y * 100).toStringAsFixed(1),
    ],
    _number(p.rssi),
    '${p.rssiMin ?? ''}',
    '${p.rssiMax ?? ''}',
    '${p.readings}',
    rssiQuality(p.rssi),
    p.ssid ?? '',
    p.bssid ?? '',
    f == null ? '' : wifiBandGhz(f) ?? '',
    f == null ? '' : '${wifiChannel(f) ?? ''}',
    '${p.linkMbps ?? ''}',
    p.time == null ? '' : formatTimestamp(p.time!),
    if (g == null) ...['', '', '', ''] else ...[
      g.latitude.toStringAsFixed(6),
      g.longitude.toStringAsFixed(6),
      g.accuracyM.toStringAsFixed(1),
      '${g.mocked}',
    ],
  ];
}

String signalCsv(List<SignalPoint> points, double aspect, {double? widthMeters}) => [
      for (final row in signalTable(points, aspect, widthMeters: widthMeters))
        '${row.map(_csvText).join(',')}\n',
    ].join();

// Medians can end in .5; whole numbers are written without decimals
String _number(double v) => v == v.roundToDouble() ? '${v.toInt()}' : v.toStringAsFixed(1);

// Quotes text that contains a comma, quote or line break (RFC 4180)
String _csvText(String s) {
  if (!s.contains(RegExp(r'[",\r\n]'))) return s;
  return '"${s.replaceAll('"', '""')}"';
}

// ── PNG report ───────────────────────────────────────────────────────────────
// Floor plan + heatmap + grid + points, with the legend and summary below.
// Laid out at a phone-like width so grid and labels look as they do in the
// app, then scaled up by `pixelRatio` for a sharp image. With `apFilter`, the
// points are that AP's only; `roamMarks` (relative 0–1 coords) are the points
// where the phone switched to another AP, and `accessPoints` the table of
// every AP in the survey, drawn small under the summary. With `measuredOnly`,
// the map and the floor-area numbers leave out the floor beyond the reach of
// the points, as on screen.

const _reportWidth = 480.0;
const _pad = 16.0;
const _contentWidth = _reportWidth - 2 * _pad;

Future<Uint8List> renderMapReport({
  required Uint8List floorPlan,
  required List<SignalPoint> points,
  required String title,
  String? apFilter,
  List<Offset> roamMarks = const [],
  List<ApStats> accessPoints = const [],
  int roamCount = 0,
  double? widthMeters,
  List<Offset> path = const [],
  bool showGrid = true,
  bool showHeatmap = true,
  bool measuredOnly = false,
  String? network,
  DateTime? createdAt,
  double pixelRatio = 3,
}) async {
  final codec = await ui.instantiateImageCodec(floorPlan);
  final plan = (await codec.getNextFrame()).image;
  codec.dispose();

  final aspect = plan.height / plan.width;
  final summary =
      summarizeSignal(points, aspect, widthMeters: widthMeters, measuredOnly: measuredOnly);
  final grey = Colors.grey.shade600;
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder)..scale(pixelRatio);
  canvas.drawPaint(Paint()..color = Colors.white);
  var y = _pad;

  // Header
  y += _text(canvas, 'SignalScout · $title', Offset(_pad, y), size: 18, weight: FontWeight.bold);
  final networkName = network ?? summary?.network;
  final apCount = summary?.apCount ?? 0;
  final info = [
    formatTimestamp(createdAt ?? DateTime.now()),
    if (networkName != null) 'Network: $networkName',
    if (apFilter != null)
      apLabel(apFilter)
    else if (apCount > 0)
      '$apCount AP${apCount == 1 ? '' : 's'}',
    widthMeters != null ? 'Floor width: ${widthMeters.toStringAsFixed(1)} m' : 'Scale not set',
  ].join('  ·  ');
  y += 2 + _text(canvas, info, Offset(_pad, y + 2), size: 11, color: grey, maxWidth: _contentWidth);
  final where = surveyLocation(points);
  y += 2 +
      _text(canvas, surveyLocationLabel(where), Offset(_pad, y + 2),
          size: 11, color: where.mocked ? Colors.orange.shade900 : grey, maxWidth: _contentWidth);
  y += 10;

  // Map, same layer order as the app
  final mapSize = Size(_contentWidth, _contentWidth * aspect);
  canvas
    ..save()
    ..translate(_pad, y)
    ..clipRect(Offset.zero & mapSize)
    ..drawImageRect(
      plan,
      Offset.zero & Size(plan.width.toDouble(), plan.height.toDouble()),
      Offset.zero & mapSize,
      Paint()..filterQuality = FilterQuality.medium,
    );
  if (showHeatmap && points.isNotEmpty) {
    canvas.saveLayer(
      Offset.zero & mapSize,
      Paint()..color = Colors.black.withValues(alpha: kHeatmapOpacity),
    );
    HeatmapPainter(points, reach: measuredOnly ? measuredReach(widthMeters) : null)
        .paint(canvas, mapSize);
    canvas.restore();
  }
  if (showGrid) GridPainter(widthMeters: widthMeters).paint(canvas, mapSize);
  if (path.length > 1) WalkPathPainter(path).paint(canvas, mapSize);
  for (final p in points) {
    _marker(canvas, Offset(p.x * mapSize.width, p.y * mapSize.height), rssiColor(p.rssi));
  }
  for (final r in roamMarks) {
    _roamMark(canvas, Offset(r.dx * mapSize.width, r.dy * mapSize.height));
  }
  canvas.restore();
  canvas.drawRect(
    Offset(_pad, y) & mapSize,
    Paint()
      ..style = PaintingStyle.stroke
      ..color = Colors.grey.shade300,
  );
  y += mapSize.height + 12;

  y = _legend(canvas, y, grey);

  if (summary != null) y = _summary(canvas, summary, y + 16, grey, widthMeters);
  if (accessPoints.isNotEmpty) {
    y = _accessPoints(canvas, accessPoints, roamCount, apFilter, y + 14, grey);
  }

  final picture = recorder.endRecording();
  final image = await picture.toImage(
    (_reportWidth * pixelRatio).round(),
    ((y + _pad) * pixelRatio).round(),
  );
  picture.dispose();
  plan.dispose();
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List();
}

// Paints text with its top edge at `at`; `anchor` 0 = left, 0.5 = centre,
// 1 = right. Returns the height used.
double _text(
  Canvas canvas,
  String text,
  Offset at, {
  double size = 12,
  Color color = Colors.black87,
  FontWeight weight = FontWeight.normal,
  double anchor = 0,
  double? maxWidth,
}) {
  final tp = TextPainter(
    text: TextSpan(
      text: text,
      style: TextStyle(fontSize: size, color: color, fontWeight: weight),
    ),
    textDirection: TextDirection.ltr,
  )..layout(maxWidth: maxWidth ?? double.infinity);
  tp.paint(canvas, Offset(at.dx - tp.width * anchor, at.dy));
  final height = tp.height;
  tp.dispose();
  return height;
}

// Same look as the point markers on screen
void _marker(Canvas canvas, Offset at, Color color) {
  canvas
    ..drawCircle(
      at.translate(0, 0.5),
      7.5,
      Paint()
        ..color = Colors.black26
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.5),
    )
    ..drawCircle(at, 7, Paint()..color = Colors.white)
    ..drawCircle(at, 5, Paint()..color = color);
}

// Same look as RoamMarker on screen: a badge at the upper right of the dot
void _roamMark(Canvas canvas, Offset at) {
  final c = at.translate(10, -10);
  canvas
    ..drawCircle(c, 8, Paint()..color = Colors.white)
    ..drawCircle(
        c,
        7.25,
        Paint()
          ..color = kRoamColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5);
  const icon = Icons.swap_horiz;
  final tp = TextPainter(
    text: TextSpan(
      text: String.fromCharCode(icon.codePoint),
      style: TextStyle(
        fontSize: 11,
        fontFamily: icon.fontFamily,
        package: icon.fontPackage,
        color: kRoamColor,
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  tp.paint(canvas, c - Offset(tp.width / 2, tp.height / 2));
  tp.dispose();
}

double _legend(Canvas canvas, double y, Color grey) {
  _text(canvas, 'Strong', Offset(_pad, y), size: 10, color: grey);
  _text(canvas, 'Signal (dBm)', Offset(_pad + _contentWidth / 2, y),
      size: 10, weight: FontWeight.w600, anchor: 0.5);
  y += _text(canvas, 'Weak', Offset(_pad + _contentWidth, y), size: 10, color: grey, anchor: 1);
  y += 4;

  final bar = Rect.fromLTWH(_pad, y, _contentWidth, 10);
  canvas.drawRRect(
    RRect.fromRectAndRadius(bar, const Radius.circular(3)),
    Paint()..shader = rssiLegendGradient.createShader(bar),
  );
  y += 12;

  final ticks = MapMetric.signal.ticks;
  var tickHeight = 0.0;
  for (var i = 0; i < ticks.length; i++) {
    final t = i / (ticks.length - 1);
    tickHeight = _text(canvas, '${ticks[i].round()}', Offset(_pad + _contentWidth * t, y),
        size: 9, color: grey, anchor: t);
  }
  return y + tickHeight;
}

double _summary(Canvas canvas, SignalSummary s, double y, Color grey, double? widthMeters) {
  y += _text(canvas, 'Signal Summary', Offset(_pad, y), size: 14, weight: FontWeight.bold);
  y += 8;

  // Stat tiles: points, average, strongest, weakest
  final tiles = [
    ('Measured points', '${s.count}', ''),
    ('Average', '${s.average.round()} dBm', rssiQuality(s.average)),
    ('Strongest', '${s.strongest.round()} dBm', rssiQuality(s.strongest)),
    ('Weakest', '${s.weakest.round()} dBm', rssiQuality(s.weakest)),
  ];
  const tileWidth = _contentWidth / 4;
  for (var i = 0; i < tiles.length; i++) {
    final (label, value, sub) = tiles[i];
    final x = _pad + tileWidth * i;
    var ty = y;
    ty += _text(canvas, label, Offset(x, ty), size: 10, color: grey);
    ty += _text(canvas, value, Offset(x, ty), size: 15, weight: FontWeight.bold);
    if (sub.isNotEmpty) _text(canvas, sub, Offset(x, ty), size: 10, color: grey);
  }
  y += 50;

  y += _text(canvas, 'Floor area by signal quality', Offset(_pad, y),
      size: 12, weight: FontWeight.w600);
  y += 6;

  const nameX = _pad + 16;
  const rangeX = _pad + 94; // leaves room for "Not measured"
  const barX = _pad + 186;
  // Without a scale there is no m² column, so the bar and % use that space
  final hasArea = s.floorAreaM2 != null;
  final pctRight = _pad + _contentWidth - (hasArea ? 56 : 0);
  final barEnd = pctRight - 48;
  void row(String name, String range, Color color, double share, double? area) {
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromLTWH(_pad, y + 3, 10, 10), const Radius.circular(2)),
      Paint()..color = color,
    );
    _text(canvas, name, Offset(nameX, y + 1), size: 11, weight: FontWeight.w600);
    _text(canvas, range, Offset(rangeX, y + 2), size: 10, color: grey);

    final track = Rect.fromLTWH(barX, y + 4, barEnd - barX, 8);
    canvas
      ..drawRRect(RRect.fromRectAndRadius(track, const Radius.circular(4)),
          Paint()..color = Colors.grey.shade200)
      ..drawRRect(
          RRect.fromRectAndRadius(
              Rect.fromLTWH(track.left, track.top, track.width * share, track.height),
              const Radius.circular(4)),
          Paint()..color = color);

    _text(canvas, '${(share * 100).toStringAsFixed(0)}%', Offset(pctRight, y + 1),
        size: 11, weight: FontWeight.w600, anchor: 1);
    if (area != null) {
      _text(canvas, '${area.toStringAsFixed(1)} m²', Offset(_pad + _contentWidth, y + 2),
          size: 10, color: grey, anchor: 1);
    }
    y += 18;
  }

  for (var i = 0; i < kQualityBands.length; i++) {
    row(kQualityBands[i].$1, qualityBandRange(i), qualityBandColor(i), s.coverage[i],
        s.bandAreaM2(i));
  }
  final notMeasured = s.notMeasured;
  if (notMeasured != null) {
    row('Not measured', notMeasuredRange(widthMeters), kNotMeasuredColor, notMeasured,
        s.notMeasuredAreaM2);
  }

  y += 6;
  y += _text(
    canvas,
    floorAreaNote(measuredOnly: notMeasured != null, widthMeters: widthMeters),
    Offset(_pad, y),
    size: 9,
    color: grey,
    maxWidth: _contentWidth,
  );
  return y;
}

// More rows than this make the image long; the PDF lists every AP
const _maxApRows = 8;

// The access point table, in smaller type than the summary above it
double _accessPoints(
    Canvas canvas, List<ApStats> aps, int roams, String? apFilter, double y, Color grey) {
  y += _text(canvas, 'Access points', Offset(_pad, y), size: 12, weight: FontWeight.w600);
  y += 6;

  const bandX = _pad + 118;
  // Right edges of the number columns
  const numberRight = [_pad + 300, _pad + 346, _pad + 394, _pad + _contentWidth];
  const numberHeads = ['Pts', 'Avg', 'Best', 'Worst'];
  double head(String text, double x, {double anchor = 0}) => _text(canvas, text, Offset(x, y),
      size: 9, color: grey, weight: FontWeight.w600, anchor: anchor);
  head('AP', _pad);
  head('Band', bandX);
  var headHeight = 0.0;
  for (var i = 0; i < numberHeads.length; i++) {
    headHeight = head(numberHeads[i], numberRight[i], anchor: 1);
  }
  y += headHeight + 3;

  final rule = Paint()
    ..color = Colors.grey.shade300
    ..strokeWidth = 0.5;
  for (final ap in aps.take(_maxApRows)) {
    canvas.drawLine(Offset(_pad, y), Offset(_pad + _contentWidth, y), rule);
    y += 3;
    final weight = ap.bssid == apFilter ? FontWeight.bold : FontWeight.normal;
    var height = _text(canvas, '…${shortBssid(ap.bssid)}', Offset(_pad, y), size: 10, weight: weight);
    if (ap.ssid case final ssid?) {
      height += _text(canvas, ssid, Offset(_pad, y + height),
          size: 8, color: grey, maxWidth: bandX - _pad - 6);
    }
    _text(canvas, bandChannelLabel(ap.frequencyMhz) ?? '', Offset(bandX, y), size: 10, weight: weight);
    final values = [
      '${ap.points}',
      '${ap.average.round()}',
      '${ap.strongest.round()}',
      '${ap.weakest.round()}',
    ];
    for (var i = 0; i < values.length; i++) {
      _text(canvas, values[i], Offset(numberRight[i], y), size: 10, weight: weight, anchor: 1);
    }
    y += height + 3;
  }

  final more = aps.length - _maxApRows;
  final note = [
    'RSSI in dBm.',
    if (more > 0) '$more more AP${more == 1 ? '' : 's'} in the PDF report.',
    if (aps.length == 1)
      'All points came from one AP.'
    else
      'The phone switched to another AP $roams time${roams == 1 ? '' : 's'}; '
          'arrow badges on the map mark where.',
    if (apFilter != null) 'This report covers ${apLabel(apFilter)} only.',
  ].join(' ');
  y += 2;
  y += _text(canvas, note, Offset(_pad, y), size: 9, color: grey, maxWidth: _contentWidth);
  return y;
}
