import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:gal/gal.dart';
import 'package:network_info_plus/network_info_plus.dart';
import 'package:share_plus/share_plus.dart';
import 'heatmap.dart';
import 'map_report.dart';

// Bottom sheet with the signal summary and PNG / CSV export. Works on a
// snapshot, so a walk still running in the Tracker doesn't change it.
Future<void> showSignalSummary(
  BuildContext context, {
  required String title,
  required Uint8List floorPlan,
  required Size imageSize,
  required List<SignalPoint> points,
  double? widthMeters,
  List<Offset> path = const [],
  bool showGrid = true,
  bool showHeatmap = true,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _SummarySheet(
      title: title,
      floorPlan: floorPlan,
      aspect: imageSize.height / imageSize.width,
      points: List.unmodifiable(points),
      widthMeters: widthMeters,
      path: List.unmodifiable(path),
      showGrid: showGrid,
      showHeatmap: showHeatmap,
    ),
  );
}

class _SummarySheet extends StatefulWidget {
  final String title;
  final Uint8List floorPlan;
  final double aspect;
  final List<SignalPoint> points;
  final double? widthMeters;
  final List<Offset> path;
  final bool showGrid;
  final bool showHeatmap;

  const _SummarySheet({
    required this.title,
    required this.floorPlan,
    required this.aspect,
    required this.points,
    required this.widthMeters,
    required this.path,
    required this.showGrid,
    required this.showHeatmap,
  });

  @override
  State<_SummarySheet> createState() => _SummarySheetState();
}

class _SummarySheetState extends State<_SummarySheet> {
  late final SignalSummary _summary =
      summarizeSignal(widget.points, widget.aspect, widthMeters: widget.widthMeters)!;
  final DateTime _createdAt = DateTime.now();
  late final Future<String?> _networkFuture = _wifiName();
  String? _network;
  Uint8List? _png;
  bool _busy = false;
  String? _status;
  bool _statusIsError = false;

  @override
  void initState() {
    super.initState();
    _networkFuture.then((name) {
      if (mounted && name != null) setState(() => _network = name);
    });
  }

  static Future<String?> _wifiName() async {
    try {
      final ssid = (await NetworkInfo().getWifiName())?.replaceAll('"', '');
      if (ssid == null || ssid.isEmpty || ssid == '<unknown ssid>') return null;
      return ssid;
    } catch (_) {
      return null;
    }
  }

  String get _fileName =>
      'signalscout_${widget.title.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '_')}'
      '_${fileTimestamp(_createdAt)}';

  Future<Uint8List> _reportPng() async => _png ??= await renderMapReport(
        floorPlan: widget.floorPlan,
        points: widget.points,
        title: widget.title,
        widthMeters: widget.widthMeters,
        path: widget.path,
        showGrid: widget.showGrid,
        showHeatmap: widget.showHeatmap,
        network: await _networkFuture,
        createdAt: _createdAt,
      );

  void _setStatus(String message, {bool error = false}) {
    if (!mounted) return;
    setState(() {
      _status = message;
      _statusIsError = error;
    });
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _status = null;
    });
    try {
      await action();
    } on GalException catch (e) {
      _setStatus(e.type.message, error: true);
    } catch (e) {
      _setStatus('Export failed: $e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveToGallery() => _run(() async {
        if (!await Gal.requestAccess(toAlbum: true)) {
          _setStatus('Gallery permission denied', error: true);
          return;
        }
        await Gal.putImageBytes(await _reportPng(), album: 'SignalScout', name: _fileName);
        _setStatus('Saved to Gallery (SignalScout album)');
      });

  Future<void> _shareImage() => _run(() async {
        await SharePlus.instance.share(ShareParams(
          files: [XFile.fromData(await _reportPng(), mimeType: 'image/png')],
          fileNameOverrides: ['$_fileName.png'],
          title: 'Wi-Fi heatmap',
        ));
      });

  Future<void> _shareCsv() => _run(() async {
        final csv = signalCsv(widget.points, widget.aspect, widthMeters: widget.widthMeters);
        await SharePlus.instance.share(ShareParams(
          files: [XFile.fromData(utf8.encode(csv), mimeType: 'text/csv')],
          fileNameOverrides: ['$_fileName.csv'],
          title: 'Wi-Fi measurements',
        ));
      });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final grey = Colors.grey.shade600;
    final s = _summary;

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Signal Summary',
                style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold)),
            const SizedBox(height: 2),
            Text(
              [
                widget.title,
                ?_network,
                '${s.count} point${s.count != 1 ? 's' : ''}',
              ].join(' · '),
              style: TextStyle(fontSize: 13, color: grey),
            ),
            const SizedBox(height: 16),

            // ── Measured values ─────────────────────────────────────────
            Row(
              children: [
                _statTile('Average', s.average),
                const SizedBox(width: 8),
                _statTile('Strongest', s.strongest),
                const SizedBox(width: 8),
                _statTile('Weakest', s.weakest),
              ],
            ),
            const SizedBox(height: 20),

            // ── Coverage per quality band ───────────────────────────────
            Text('Floor area by signal quality',
                style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            for (var i = 0; i < kQualityBands.length; i++) _bandRow(i, grey),
            const SizedBox(height: 6),
            Text(
              'Dots are measured values. The rest of the floor is estimated by '
              'IDW interpolation between them.'
              '${s.floorAreaM2 == null ? ' Set Scale to see areas in m².' : ''}',
              style: TextStyle(fontSize: 11, color: grey),
            ),
            const SizedBox(height: 20),

            // ── Export ──────────────────────────────────────────────────
            FilledButton.icon(
              onPressed: _busy ? null : _saveToGallery,
              icon: const Icon(Icons.download),
              label: const Text('Save Image to Gallery'),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _busy ? null : _shareImage,
                    icon: const Icon(Icons.share, size: 18),
                    label: const Text('Share Image'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _busy ? null : _shareCsv,
                    icon: const Icon(Icons.table_chart_outlined, size: 18),
                    label: const Text('Share CSV'),
                  ),
                ),
              ],
            ),
            if (_busy)
              const Padding(
                padding: EdgeInsets.only(top: 12),
                child: LinearProgressIndicator(),
              ),
            if (_status != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Row(
                  children: [
                    Icon(
                      _statusIsError ? Icons.error_outline : Icons.check_circle,
                      size: 18,
                      color: _statusIsError ? Colors.red : Colors.green,
                    ),
                    const SizedBox(width: 8),
                    Expanded(child: Text(_status!, style: const TextStyle(fontSize: 13))),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _statTile(String label, double rssi) {
    final color = rssiColor(rssi);
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withValues(alpha: 0.6)),
        ),
        child: Column(
          children: [
            Text(label, style: TextStyle(fontSize: 12, color: Colors.grey.shade700)),
            const SizedBox(height: 2),
            Text('${rssi.round()} dBm',
                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
            Text(rssiQuality(rssi), style: TextStyle(fontSize: 11, color: Colors.grey.shade700)),
          ],
        ),
      ),
    );
  }

  Widget _bandRow(int band, Color grey) {
    final share = _summary.coverage[band];
    final area = _summary.bandAreaM2(band);
    final color = qualityBandColor(band);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Container(
            width: 12,
            height: 12,
            decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(3)),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 104,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(kQualityBands[band].$1,
                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                Text(qualityBandRange(band), style: TextStyle(fontSize: 11, color: grey)),
              ],
            ),
          ),
          Expanded(
            child: Container(
              height: 8,
              alignment: Alignment.centerLeft,
              decoration: BoxDecoration(
                color: Colors.grey.shade200,
                borderRadius: BorderRadius.circular(4),
              ),
              child: FractionallySizedBox(
                widthFactor: share,
                child: Container(
                  decoration: BoxDecoration(
                    color: color,
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              ),
            ),
          ),
          SizedBox(
            width: 70,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text('${(share * 100).toStringAsFixed(0)}%',
                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                if (area != null)
                  Text('${area.toStringAsFixed(1)} m²',
                      style: TextStyle(fontSize: 11, color: grey)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
