import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:gal/gal.dart';
import 'package:share_plus/share_plus.dart';
import 'access_points.dart';
import 'export_files.dart';
import 'geotag.dart';
import 'heatmap.dart';
import 'map_report.dart';
import 'pdf_report.dart';
import 'wifi_link.dart';

// Bottom sheet with the signal summary and the exports. Works on a snapshot,
// so a walk still running in the Tracker doesn't change it. With [apFilter]
// set, the summary and the exports cover that AP's points only; the AP table
// always lists every AP. With [measuredOnly], the floor beyond the reach of
// the points counts as not measured, as the map greys it.
Future<void> showSignalSummary(
  BuildContext context, {
  required String title,
  required Uint8List floorPlan,
  required Size imageSize,
  required List<SignalPoint> points,
  String? apFilter,
  double? widthMeters,
  List<Offset> path = const [],
  bool showGrid = true,
  bool showHeatmap = true,
  bool measuredOnly = false,
}) {
  final all = List<SignalPoint>.unmodifiable(points);
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _SummarySheet(
      title: title,
      floorPlan: floorPlan,
      aspect: imageSize.height / imageSize.width,
      points: List.unmodifiable(pointsOfAp(all, apFilter)),
      allPoints: all,
      apFilter: apFilter,
      widthMeters: widthMeters,
      path: List.unmodifiable(path),
      showGrid: showGrid,
      showHeatmap: showHeatmap,
      measuredOnly: measuredOnly,
    ),
  );
}

class _SummarySheet extends StatefulWidget {
  final String title;
  final Uint8List floorPlan;
  final double aspect;
  final List<SignalPoint> points; // the points the summary covers
  final List<SignalPoint> allPoints; // every point, for the AP table
  final String? apFilter; // BSSID the points were filtered to
  final double? widthMeters;
  final List<Offset> path;
  final bool showGrid;
  final bool showHeatmap;
  final bool measuredOnly;

  const _SummarySheet({
    required this.title,
    required this.floorPlan,
    required this.aspect,
    required this.points,
    required this.allPoints,
    required this.apFilter,
    required this.widthMeters,
    required this.path,
    required this.showGrid,
    required this.showHeatmap,
    required this.measuredOnly,
  });

  @override
  State<_SummarySheet> createState() => _SummarySheetState();
}

class _SummarySheetState extends State<_SummarySheet> {
  late final SignalSummary _summary = summarizeSignal(widget.points, widget.aspect,
      widthMeters: widget.widthMeters, measuredOnly: widget.measuredOnly)!;
  late final _where = surveyLocation(widget.points);
  late final _aps = accessPointStats(widget.allPoints);
  late final _roams = roamIndexes(widget.allPoints);
  final DateTime _createdAt = DateTime.now();
  // The network the points were measured on; for points without that detail,
  // the network the phone is on now
  late final Future<String?> _networkFuture = _summary.network != null
      ? Future.value(_summary.network)
      : LinkSampler().read().then((link) => link?.ssid);
  String? _network;
  // Report files for one AP (null: every AP), each made once
  final _pngs = <String?, Uint8List>{};
  final _jpgs = <String?, Uint8List>{};
  final _pdfs = <String?, Uint8List>{};
  bool _busy = false;
  String? _progress;
  String? _status;
  bool _statusIsError = false;

  @override
  void initState() {
    super.initState();
    _networkFuture.then((name) {
      if (mounted && name != null) setState(() => _network = name);
    });
  }

  String get _fileName =>
      'signalscout_${widget.title.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '_')}'
      '_${fileTimestamp(_createdAt)}';

  // The points of one AP, or every point when [ap] is null
  List<SignalPoint> _pointsOf(String? ap) => pointsOfAp(widget.allPoints, ap);

  // EXIF for the images: the app, the time and where those points were measured
  Uint8List _exif(String? ap) {
    final where = surveyLocation(_pointsOf(ap));
    return exifTiff(
      created: _createdAt,
      description: 'SignalScout ${widget.title} report'
          '${ap == null ? '' : ', AP $ap'}'
          '${where.mocked ? '; location may be simulated' : ''}',
      location: where.fix,
    );
  }

  // Where the phone switched to another AP, among one AP's points
  List<Offset> _roamMarks(String? ap) => [
        for (final i in _roams)
          if (ap == null || widget.allPoints[i].bssid == ap)
            Offset(widget.allPoints[i].x, widget.allPoints[i].y),
      ];

  Future<Uint8List> _reportPng(String? ap) async => _pngs[ap] ??= pngWithExif(
        await renderMapReport(
          floorPlan: widget.floorPlan,
          points: _pointsOf(ap),
          apFilter: ap,
          roamMarks: _roamMarks(ap),
          accessPoints: _aps,
          roamCount: _roams.length,
          title: widget.title,
          widthMeters: widget.widthMeters,
          path: widget.path,
          showGrid: widget.showGrid,
          showHeatmap: widget.showHeatmap,
          measuredOnly: widget.measuredOnly,
          network: await _networkFuture,
          createdAt: _createdAt,
        ),
        _exif(ap),
      );

  Future<Uint8List> _reportJpg(String? ap) async =>
      _jpgs[ap] ??= jpegWithExif(await pngToJpeg(await _reportPng(ap)), _exif(ap));

  Future<Uint8List> _reportPdf(String? ap) async => _pdfs[ap] ??= await renderPdfReport(
        reportJpeg: await _reportJpg(ap),
        points: _pointsOf(ap),
        allPoints: widget.allPoints,
        apFilter: ap,
        aspect: widget.aspect,
        title: widget.title,
        createdAt: _createdAt,
        widthMeters: widget.widthMeters,
        network: await _networkFuture,
      );

  Uint8List _csv(String? ap) =>
      utf8.encode(signalCsv(_pointsOf(ap), widget.aspect, widthMeters: widget.widthMeters));

  void _showProgress(String text) {
    if (mounted) setState(() => _progress = text);
  }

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
    } on PlatformException catch (e) {
      _setStatus(e.message ?? 'Export failed', error: true);
    } catch (e) {
      _setStatus('Export failed: $e', error: true);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _progress = null;
        });
      }
    }
  }

  Future<void> _saveImage(Future<Uint8List> Function() image, String format) => _run(() async {
        if (!await Gal.requestAccess(toAlbum: true)) {
          _setStatus('Gallery permission denied', error: true);
          return;
        }
        await Gal.putImageBytes(await image(), album: 'SignalScout', name: _fileName);
        _setStatus('$format saved to Gallery (SignalScout album)');
      });

  Future<void> _saveFile(String extension, String mimeType, Future<Uint8List> Function() bytes) =>
      _run(() async {
        final path = await saveToDownloads('$_fileName.$extension', mimeType, await bytes());
        _setStatus('Saved to $path');
      });

  // Everything, whatever AP is picked: the report for every AP together, then
  // with two or more APs the report for each AP on its own. The image is PNG
  // only, as the JPG would be the same picture.
  Future<void> _saveZip() => _saveFile('zip', 'application/zip', () async {
        final perAp = _aps.length > 1;
        final all = perAp ? '${_fileName}_all_aps' : _fileName;
        if (perAp) _showProgress('Report for all ${_aps.length} APs');
        final files = {
          '$all.png': await _reportPng(null),
          '$all.csv': _csv(null),
          '$all.pdf': await _reportPdf(null),
        };
        if (perAp) {
          for (final (i, ap) in _aps.indexed) {
            _showProgress('Report for AP ${i + 1} of ${_aps.length}');
            final name = '${_fileName}_${apFileTag(i, _aps.length, ap.bssid)}';
            files['$name.png'] = await _reportPng(ap.bssid);
            files['$name.pdf'] = await _reportPdf(ap.bssid);
          }
        }
        final fix = surveyLocation(widget.allPoints).fix;
        return exportZip(
          files,
          // Plain ASCII: ZIP tools read the comment in an old code page
          comment: 'SignalScout ${widget.title}, ${formatTimestamp(_createdAt)}, '
              '${fix == null ? 'no GPS fix' : 'GPS ${fix.latitude.toStringAsFixed(6)}, '
                  '${fix.longitude.toStringAsFixed(6)} (accuracy ${fix.accuracyM.round()} m)'}',
        );
      });

  Future<void> _shareImage() => _run(() async {
        await SharePlus.instance.share(ShareParams(
          files: [XFile.fromData(await _reportPng(widget.apFilter), mimeType: 'image/png')],
          fileNameOverrides: ['$_fileName.png'],
          title: 'Wi-Fi heatmap',
        ));
      });

  Future<void> _shareCsv() => _run(() async {
        await SharePlus.instance.share(ShareParams(
          files: [XFile.fromData(_csv(widget.apFilter), mimeType: 'text/csv')],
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
                if (widget.apFilter != null)
                  apLabel(widget.apFilter!)
                else if (s.apCount > 0)
                  '${s.apCount} AP${s.apCount != 1 ? 's' : ''}',
                '${s.count} point${s.count != 1 ? 's' : ''}',
              ].join(' · '),
              style: TextStyle(fontSize: 13, color: grey),
            ),
            const SizedBox(height: 4),
            _locationRow(grey),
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
            for (var i = 0; i < kQualityBands.length; i++)
              _areaRow(kQualityBands[i].$1, qualityBandRange(i), qualityBandColor(i),
                  s.coverage[i], s.bandAreaM2(i), grey),
            if (s.notMeasured case final share?)
              _areaRow('Not measured', notMeasuredRange(widget.widthMeters), kNotMeasuredColor,
                  share, s.notMeasuredAreaM2, grey),
            const SizedBox(height: 6),
            Text(
              '${floorAreaNote(measuredOnly: widget.measuredOnly, widthMeters: widget.widthMeters)}'
              '${s.floorAreaM2 == null ? ' Set Scale to see areas in m².' : ''}',
              style: TextStyle(fontSize: 11, color: grey),
            ),
            const SizedBox(height: 20),

            // ── Access points ───────────────────────────────────────────
            if (_aps.isNotEmpty) ...[
              Text('Access points',
                  style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w600)),
              const SizedBox(height: 8),
              _apTable(grey),
              const SizedBox(height: 6),
              Text(_roamText(), style: TextStyle(fontSize: 11, color: grey)),
              const SizedBox(height: 20),
            ],

            // ── Export ──────────────────────────────────────────────────
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _busy
                        ? null
                        : () => _saveImage(() => _reportPng(widget.apFilter), 'Image'),
                    icon: const Icon(Icons.download),
                    label: const Text('Save Image to Gallery'),
                  ),
                ),
                const SizedBox(width: 8),
                _moreMenu(),
              ],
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
            if (_busy) ...[
              const Padding(
                padding: EdgeInsets.only(top: 12),
                child: LinearProgressIndicator(),
              ),
              if (_progress != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(_progress!, style: TextStyle(fontSize: 12, color: grey)),
                ),
            ],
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

  // One row per AP the survey's points came from; the AP the summary is
  // filtered to is in bold
  Widget _apTable(Color grey) {
    TableRow row(List<String> cells, {TextStyle? style, String? subtitle}) => TableRow(
          children: [
            for (var i = 0; i < cells.length; i++)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Column(
                  crossAxisAlignment: i < 2 ? CrossAxisAlignment.start : CrossAxisAlignment.end,
                  children: [
                    Text(cells[i], style: style),
                    if (i == 0 && subtitle != null)
                      Text(subtitle,
                          style: TextStyle(fontSize: 10, color: grey),
                          overflow: TextOverflow.ellipsis),
                  ],
                ),
              ),
          ],
        );

    return Table(
      columnWidths: const {
        0: FlexColumnWidth(2.6),
        1: FlexColumnWidth(2.3),
        2: FlexColumnWidth(0.9),
        3: FlexColumnWidth(1),
        4: FlexColumnWidth(1),
        5: FlexColumnWidth(1.1),
      },
      defaultVerticalAlignment: TableCellVerticalAlignment.top,
      border: TableBorder(horizontalInside: BorderSide(color: Colors.grey.shade200)),
      children: [
        row(['AP', 'Band', 'Pts', 'Avg', 'Best', 'Worst'],
            style: TextStyle(fontSize: 11, color: grey, fontWeight: FontWeight.w600)),
        for (final ap in _aps)
          row(
            [
              '…${shortBssid(ap.bssid)}',
              bandChannelLabel(ap.frequencyMhz) ?? '',
              '${ap.points}',
              '${ap.average.round()}',
              '${ap.strongest.round()}',
              '${ap.weakest.round()}',
            ],
            style: TextStyle(
              fontSize: 12,
              fontWeight: ap.bssid == widget.apFilter ? FontWeight.bold : FontWeight.normal,
            ),
            subtitle: ap.ssid,
          ),
      ],
    );
  }

  String _roamText() {
    final filter = widget.apFilter;
    final only = filter == null ? '' : ' The summary above covers ${apLabel(filter)} only.';
    if (_aps.length == 1) return 'RSSI in dBm. All points came from one AP.$only';
    final n = _roams.length;
    return 'RSSI in dBm. The phone switched to another AP $n time${n == 1 ? '' : 's'}; '
        'arrow badges on the map mark where.$only';
  }

  // Where the survey was made; every exported file carries it
  Widget _locationRow(Color grey) {
    final fix = _where.fix;
    final (IconData icon, Color color, String text) = fix == null
        ? (Icons.location_off, Colors.orange.shade800,
            'No GPS fix: exported files carry no location')
        : _where.mocked
            ? (Icons.wrong_location, Colors.orange.shade800,
                'GPS ${fix.label} · may be simulated by a mock-location app')
            : (Icons.location_on, grey, 'GPS ${fix.label} · saved in every exported file');
    return Row(
      children: [
        Icon(icon, size: 14, color: color),
        const SizedBox(width: 4),
        Expanded(child: Text(text, style: TextStyle(fontSize: 12, color: color))),
      ],
    );
  }

  Widget _moreMenu() {
    final enabled = !_busy;
    final ap = widget.apFilter;
    return MenuAnchor(
      menuChildren: [
        MenuItemButton(
          leadingIcon: const Icon(Icons.image_outlined),
          onPressed: enabled ? () => _saveImage(() => _reportJpg(ap), 'JPG') : null,
          child: const Text('Save JPG to Gallery'),
        ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.table_chart_outlined),
          onPressed: enabled ? () => _saveFile('csv', 'text/csv', () async => _csv(ap)) : null,
          child: const Text('Save CSV to Downloads'),
        ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.picture_as_pdf_outlined),
          onPressed:
              enabled ? () => _saveFile('pdf', 'application/pdf', () => _reportPdf(ap)) : null,
          child: const Text('Save PDF report'),
        ),
        MenuItemButton(
          leadingIcon: const Icon(Icons.folder_zip_outlined),
          onPressed: enabled ? _saveZip : null,
          child: const Text('Save all as ZIP'),
        ),
      ],
      builder: (context, controller, _) => OutlinedButton(
        onPressed: enabled ? () => controller.isOpen ? controller.close() : controller.open() : null,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('More'),
            Icon(controller.isOpen ? Icons.arrow_drop_down : Icons.arrow_drop_up),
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

  // One row of the floor area: a quality band, or the floor not measured
  Widget _areaRow(
      String name, String range, Color color, double share, double? area, Color grey) {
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
                Text(name, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                Text(range, style: TextStyle(fontSize: 11, color: grey)),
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
