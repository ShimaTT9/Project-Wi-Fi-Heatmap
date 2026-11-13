import 'dart:math';
import 'package:flutter/material.dart';
import 'signal_point.dart';
import 'wifi_link.dart';

// Access points of a survey. On a network with several APs of one name, such
// as PSU WiFi, the phone switches between them as it moves (roaming), so the
// points of one survey can come from several APs. This gives a summary per
// AP, where the phone switched, and the points of one AP.

@immutable
class ApStats {
  final String bssid;
  final String? ssid;
  final int? frequencyMhz; // the frequency most of its points were on
  final int points;
  final double average;
  final double strongest;
  final double weakest;

  const ApStats({
    required this.bssid,
    this.ssid,
    this.frequencyMhz,
    required this.points,
    required this.average,
    required this.strongest,
    required this.weakest,
  });
}

/// One entry per AP the points came from, the AP with the most points first.
/// Points without an AP are left out.
List<ApStats> accessPointStats(List<SignalPoint> points) {
  final groups = <String, List<SignalPoint>>{};
  for (final p in points) {
    if (p.bssid case final bssid?) (groups[bssid] ??= []).add(p);
  }
  final stats = [
    for (final MapEntry(key: bssid, value: ps) in groups.entries)
      ApStats(
        bssid: bssid,
        ssid: _mostCommon(ps.map((p) => p.ssid)),
        frequencyMhz: _mostCommon(ps.map((p) => p.frequencyMhz)),
        points: ps.length,
        average: ps.map((p) => p.rssi).reduce((a, b) => a + b) / ps.length,
        strongest: ps.map((p) => p.rssi).reduce(max),
        weakest: ps.map((p) => p.rssi).reduce(min),
      ),
  ];
  stats.sort((a, b) =>
      a.points != b.points ? b.points.compareTo(a.points) : b.average.compareTo(a.average));
  return stats;
}

T? _mostCommon<T>(Iterable<T?> values) {
  final counts = <T, int>{};
  for (final v in values) {
    if (v != null) counts[v] = (counts[v] ?? 0) + 1;
  }
  if (counts.isEmpty) return null;
  return counts.entries.reduce((a, b) => b.value > a.value ? b : a).key;
}

/// Indexes of the points where the phone was on another AP than at the
/// previous point that has one: the first point after each switch.
List<int> roamIndexes(List<SignalPoint> points) {
  final roams = <int>[];
  String? last;
  for (var i = 0; i < points.length; i++) {
    final bssid = points[i].bssid;
    if (bssid == null) continue;
    if (last != null && bssid != last) roams.add(i);
    last = bssid;
  }
  return roams;
}

/// The points of one AP, or all of them when [bssid] is null.
List<SignalPoint> pointsOfAp(List<SignalPoint> points, String? bssid) =>
    bssid == null ? points : [for (final p in points) if (p.bssid == bssid) p];

/// e.g. "AP …c8:6a:20"
String apLabel(String bssid) => 'AP …${shortBssid(bssid)}';

/// File-name part for AP number [index] (from 0) of [count], e.g.
/// "ap1_c8-6a-20". Zero-padded ("ap01") with ten or more APs, so the files
/// sort in the order of the AP table.
String apFileTag(int index, int count, String bssid) =>
    'ap${'${index + 1}'.padLeft('$count'.length, '0')}_${shortBssid(bssid).replaceAll(':', '-')}';

/// The AP table for the PDF: the header row, then one row per AP.
List<List<String>> accessPointTable(List<ApStats> aps) => [
      ['bssid', 'ssid', 'band_ghz', 'channel', 'points', 'rssi_avg', 'rssi_best', 'rssi_worst'],
      for (final ap in aps)
        [
          ap.bssid,
          ap.ssid ?? '',
          ap.frequencyMhz == null ? '' : wifiBandGhz(ap.frequencyMhz!) ?? '',
          ap.frequencyMhz == null ? '' : '${wifiChannel(ap.frequencyMhz!) ?? ''}',
          '${ap.points}',
          ap.average.toStringAsFixed(1),
          _dbm(ap.strongest),
          _dbm(ap.weakest),
        ],
    ];

// Medians can end in .5; whole numbers are written without decimals
String _dbm(double v) => v == v.roundToDouble() ? '${v.toInt()}' : v.toStringAsFixed(1);

/// Chip above the map that picks whose points the map shows: every AP, or one.
/// Hidden until the points come from two or more APs.
class ApFilterChip extends StatelessWidget {
  final List<SignalPoint> points; // every point of the survey
  final String? selected; // BSSID, or null for every AP
  final ValueChanged<String?> onSelected;

  const ApFilterChip({
    super.key,
    required this.points,
    required this.selected,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    final aps = accessPointStats(points);
    if (aps.length < 2) return const SizedBox.shrink();
    final grey = Colors.grey.shade600;

    MenuItemButton item(String? bssid, String title, String detail) => MenuItemButton(
          leadingIcon: Icon(bssid == selected ? Icons.radio_button_checked : Icons.radio_button_off,
              size: 18),
          onPressed: () => onSelected(bssid),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(title),
              Text(detail, style: TextStyle(fontSize: 11, color: grey)),
            ],
          ),
        );

    return MenuAnchor(
      menuChildren: [
        item(null, 'All APs', '${points.length} points'),
        for (final ap in aps)
          item(
            ap.bssid,
            apLabel(ap.bssid),
            [
              ?bandChannelLabel(ap.frequencyMhz),
              '${ap.points} pt${ap.points == 1 ? '' : 's'}',
              'avg ${ap.average.round()} dBm',
            ].join(' · '),
          ),
      ],
      builder: (context, controller, _) => FilterChip(
        avatar: const Icon(Icons.router_outlined, size: 16),
        label: Text(selected == null ? 'All APs (${aps.length})' : apLabel(selected!)),
        selected: selected != null,
        showCheckmark: false,
        visualDensity: VisualDensity.compact,
        onSelected: (_) => controller.isOpen ? controller.close() : controller.open(),
      ),
    );
  }
}

const kRoamColor = Colors.indigo;

/// Marks a point where the phone switched to another AP. Sits at the upper
/// right of the point's dot, so the dot stays visible. Goes in the map's Stack.
class RoamMarker extends StatelessWidget {
  final Offset at; // the point, in pixels on the map

  const RoamMarker({super.key, required this.at});

  static const _size = 16.0;

  @override
  Widget build(BuildContext context) {
    return Positioned(
      left: at.dx + 2,
      top: at.dy - _size - 2,
      child: IgnorePointer(
        child: Container(
          width: _size,
          height: _size,
          decoration: BoxDecoration(
            color: Colors.white,
            shape: BoxShape.circle,
            border: Border.all(color: kRoamColor, width: 1.5),
            boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 2)],
          ),
          child: const Icon(Icons.swap_horiz, size: 11, color: kRoamColor),
        ),
      ),
    );
  }
}
