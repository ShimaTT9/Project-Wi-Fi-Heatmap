import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:flutter_internet_signal/flutter_internet_signal.dart';
import 'heatmap.dart';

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
    });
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
    setState(() => _points.add(SignalPoint(rel.dx, rel.dy, _currentRssi!.toDouble())));
  }

  void _removeLastPoint() {
    if (_points.isEmpty) return;
    setState(() => _points.removeLast());
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final purple = theme.colorScheme.primary;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Wi-Fi Mapper'),
        centerTitle: true,
        actions: [
          if (_points.isNotEmpty) ...[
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

          // ── Floor plan + heatmap ──────────────────────────────────────
          Expanded(
            child: _imageBytes == null
                ? _buildPlaceholder()
                : Stack(
                    children: [
                      Positioned.fill(child: _buildMapView()),
                      Positioned(
                        top: 16,
                        right: 16,
                        child: Column(
                          children: [
                            MapLayerToggle(
                              icon: Icons.grid_on,
                              label: 'Grid',
                              selected: _showGrid,
                              onTap: () => setState(() => _showGrid = !_showGrid),
                            ),
                            const SizedBox(height: 8),
                            MapLayerToggle(
                              icon: Icons.blur_on,
                              label: 'Heatmap',
                              selected: _showHeatmap,
                              onTap: () => setState(() => _showHeatmap = !_showHeatmap),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
          ),

          // ── Legend ────────────────────────────────────────────────────
          if (_imageBytes != null)
            HeatmapLegend(
              trailing: TextButton.icon(
                onPressed: _importFloorPlan,
                icon: const Icon(Icons.upload_file, size: 16),
                label: const Text('Change', style: TextStyle(fontSize: 12)),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ),
            ),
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
                            opacity: 0.55,
                            child: CustomPaint(painter: HeatmapPainter(_points)),
                          ),
                        ),
                      ),
                    if (_showGrid)
                      const Positioned.fill(
                        child: RepaintBoundary(child: CustomPaint(painter: GridPainter())),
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
                      SignalProbe(points: _points, rel: _probe!, size: size),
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
