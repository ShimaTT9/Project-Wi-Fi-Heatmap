import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:flutter_internet_signal/flutter_internet_signal.dart';
import 'heatmap.dart';
import 'summary_sheet.dart';

class MapperPage extends StatefulWidget {
  const MapperPage({super.key});

  @override
  State<MapperPage> createState() => _MapperPageState();
}

class _MapperPageState extends State<MapperPage> {
  Uint8List? _imageBytes;
  Size? _imageSize;
  final List<SignalPoint> _points = [];
  int? _currentRssi;
  bool _showGrid = true;
  bool _showHeatmap = true;
  Offset? _probe; // long-press inspection point, relative 0–1 coords
  double? _floorWidthMeters;

  final FlutterInternetSignal _signal = FlutterInternetSignal();
  Timer? _rssiTimer;

  @override
  void initState() {
    super.initState();
    _refreshRssi();
    _rssiTimer = Timer.periodic(const Duration(seconds: 2), (_) => _refreshRssi());
  }

  @override
  void dispose() {
    _rssiTimer?.cancel();
    super.dispose();
  }

  Future<void> _refreshRssi() async {
    try {
      final info = await _signal.getWifiSignalInfo();
      if (mounted) setState(() => _currentRssi = info?.dbm);
    } catch (_) {}
  }

  // FR-10: Import floor plan from device storage
  Future<void> _importFloorPlan() async {
    final file = await ImagePicker().pickImage(source: ImageSource.gallery);
    if (file == null) return;
    final bytes = await file.readAsBytes();
    final codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    final img = frame.image;
    if (!mounted) return;
    setState(() {
      _imageBytes = bytes;
      _imageSize = Size(img.width.toDouble(), img.height.toDouble());
      _points.clear();
      _floorWidthMeters = null;
    });
  }

  Future<void> _setScale() async {
    final result = await askFloorWidthMeters(context, _floorWidthMeters);
    if (result != null && mounted) setState(() => _floorWidthMeters = result);
  }

  Offset _toRelative(Offset local, Size size) => Offset(
        (local.dx / size.width).clamp(0.0, 1.0),
        (local.dy / size.height).clamp(0.0, 1.0),
      );

  // FR-11: Record RSSI at tapped location
  void _onTapUp(TapUpDetails details, Size widgetSize) {
    if (_currentRssi == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No Wi-Fi signal detected'), duration: Duration(seconds: 1)),
      );
      return;
    }
    final rel = _toRelative(details.localPosition, widgetSize);
    setState(() => _points.add(
        SignalPoint(rel.dx, rel.dy, _currentRssi!.toDouble(), DateTime.now())));
  }

  void _removeLastPoint() {
    if (_points.isEmpty) return;
    setState(() => _points.removeLast());
  }

  void _openSummary() => showSignalSummary(
        context,
        title: 'Wi-Fi Mapper',
        floorPlan: _imageBytes!,
        imageSize: _imageSize!,
        points: _points,
        widthMeters: _floorWidthMeters,
        showGrid: _showGrid,
        showHeatmap: _showHeatmap,
      );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final purple = theme.colorScheme.primary;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Wi-Fi Mapper'),
        centerTitle: true,
        actions: [
          if (_imageBytes != null)
            IconButton(
              icon: const Icon(Icons.upload_file),
              tooltip: 'Change floor plan',
              onPressed: _importFloorPlan,
            ),
          if (_points.isNotEmpty) ...[
            IconButton(
              icon: const Icon(Icons.assessment_outlined),
              tooltip: 'Signal summary & export',
              onPressed: _openSummary,
            ),
            IconButton(
              icon: const Icon(Icons.undo),
              tooltip: 'Remove last point',
              onPressed: _removeLastPoint,
            ),
            IconButton(
              icon: const Icon(Icons.delete_outline),
              tooltip: 'Clear all',
              onPressed: () => setState(() => _points.clear()),
            ),
          ],
        ],
      ),
      body: Column(
        children: [
          // ── RSSI status bar ───────────────────────────────────────────
          Container(
            color: purple.withValues(alpha: 0.08),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(
              children: [
                Icon(
                  Icons.wifi,
                  color: _currentRssi != null ? rssiColor(_currentRssi!.toDouble()) : Colors.grey,
                  size: 18,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _currentRssi != null
                        ? 'RSSI: $_currentRssi dBm — tap to record, long-press to inspect'
                        : 'No Wi-Fi signal detected',
                    style: TextStyle(fontSize: 13, color: Colors.grey.shade700),
                  ),
                ),
                Text(
                  '${_points.length} pt${_points.length != 1 ? 's' : ''}',
                  style: TextStyle(fontSize: 12, color: Colors.grey.shade500),
                ),
              ],
            ),
          ),

          if (_imageBytes != null)
            Container(
              width: double.infinity,
              color: Colors.grey.shade50,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Wrap(
                children: [
                  ActionChip(
                    avatar: const Icon(Icons.straighten, size: 16),
                    label: Text(_floorWidthMeters != null
                        ? 'Scale: ${_floorWidthMeters!.toStringAsFixed(1)} m'
                        : 'Set Scale'),
                    onPressed: _setScale,
                  ),
                ],
              ),
            ),

          if (_imageBytes != null)
            MapLayerBar(
              showGrid: _showGrid,
              showHeatmap: _showHeatmap,
              onGridChanged: (v) => setState(() => _showGrid = v),
              onHeatmapChanged: (v) => setState(() => _showHeatmap = v),
            ),

          // ── Floor plan + heatmap ──────────────────────────────────────
          Expanded(
            child: _imageBytes == null ? _buildPlaceholder() : _buildMapView(),
          ),

          // ── Legend ────────────────────────────────────────────────────
          if (_imageBytes != null) const HeatmapLegend(),
        ],
      ),
      floatingActionButton: _imageBytes == null
          ? FloatingActionButton.extended(
              onPressed: _importFloorPlan,
              icon: const Icon(Icons.upload_file),
              label: const Text('Import Floor Plan'),
            )
          : null,
    );
  }

  // ── Placeholder when no image is loaded ──────────────────────────────────

  Widget _buildPlaceholder() => Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.map_outlined, size: 72, color: Colors.grey.shade300),
            const SizedBox(height: 16),
            Text('No floor plan imported',
                style: TextStyle(fontSize: 16, color: Colors.grey.shade500)),
            const SizedBox(height: 8),
            Text('Tap the button below to import an image',
                style: TextStyle(fontSize: 13, color: Colors.grey.shade400)),
            const SizedBox(height: 80),
          ],
        ),
      );

  // ── Floor plan with heatmap + grid overlay ───────────────────────────────

  Widget _buildMapView() {
    final aspect = _imageSize!.width / _imageSize!.height;
    return SingleChildScrollView(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: AspectRatio(
          aspectRatio: aspect,
          child: LayoutBuilder(
            builder: (ctx, constraints) {
              final size = Size(constraints.maxWidth, constraints.maxHeight);
              return GestureDetector(
                onTapUp: (d) => _onTapUp(d, size),
                onLongPressStart: (d) =>
                    setState(() => _probe = _toRelative(d.localPosition, size)),
                onLongPressMoveUpdate: (d) =>
                    setState(() => _probe = _toRelative(d.localPosition, size)),
                onLongPressEnd: (_) => setState(() => _probe = null),
                child: Stack(
                  children: [
                    // FR-10: floor plan image
                    Positioned.fill(
                      child: Image.memory(_imageBytes!, fit: BoxFit.fill),
                    ),
                    // FR-12 + FR-13: smooth IDW heatmap overlay
                    if (_showHeatmap && _points.isNotEmpty)
                      Positioned.fill(
                        child: RepaintBoundary(
                          child: Opacity(
                            opacity: kHeatmapOpacity,
                            child: CustomPaint(painter: HeatmapPainter(_points)),
                          ),
                        ),
                      ),
                    if (_showGrid)
                      Positioned.fill(
                        child: RepaintBoundary(
                          child: CustomPaint(
                            painter: GridPainter(widthMeters: _floorWidthMeters),
                          ),
                        ),
                      ),
                    // Tap markers
                    for (final p in _points)
                      Positioned(
                        left: p.x * size.width - 7,
                        top: p.y * size.height - 7,
                        child: Container(
                          width: 14,
                          height: 14,
                          decoration: BoxDecoration(
                            color: rssiColor(p.rssi),
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.white, width: 2),
                            boxShadow: const [
                              BoxShadow(color: Colors.black26, blurRadius: 3),
                            ],
                          ),
                        ),
                      ),
                    if (_probe != null)
                      SignalProbe(
                        points: _points,
                        rel: _probe!,
                        size: size,
                        widthMeters: _floorWidthMeters,
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
