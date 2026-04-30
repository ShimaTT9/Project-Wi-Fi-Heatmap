import 'dart:async';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:flutter_internet_signal/flutter_internet_signal.dart';

class _SignalPoint {
  final double x; // 0–1 relative to image width
  final double y; // 0–1 relative to image height
  final double rssi;
  const _SignalPoint(this.x, this.y, this.rssi);
}

class MapperPage extends StatefulWidget {
  const MapperPage({super.key});

  @override
  State<MapperPage> createState() => _MapperPageState();
}

class _MapperPageState extends State<MapperPage> {
  Uint8List? _imageBytes;
  Size? _imageSize;
  final List<_SignalPoint> _points = [];
  int? _currentRssi;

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

  // FR-11: Record RSSI at tapped location
  void _onTapDown(TapDownDetails details, Size widgetSize) {
    if (_currentRssi == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No Wi-Fi signal detected'), duration: Duration(seconds: 1)),
      );
      return;
    }
    final rx = (details.localPosition.dx / widgetSize.width).clamp(0.0, 1.0);
    final ry = (details.localPosition.dy / widgetSize.height).clamp(0.0, 1.0);
    setState(() => _points.add(_SignalPoint(rx, ry, _currentRssi!.toDouble())));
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
                Icon(Icons.wifi, color: _rssiColor(_currentRssi), size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _currentRssi != null
                        ? 'RSSI: $_currentRssi dBm — tap the floor plan to record'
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
            child: _imageBytes == null ? _buildPlaceholder() : _buildMapView(),
          ),

          // ── Legend ────────────────────────────────────────────────────
          if (_imageBytes != null) _buildLegend(),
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

  // ── Floor plan with heatmap overlay ──────────────────────────────────────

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
                onTapDown: (d) => _onTapDown(d, size),
                child: Stack(
                  children: [
                    // FR-10: floor plan image
                    Positioned.fill(
                      child: Image.memory(_imageBytes!, fit: BoxFit.fill),
                    ),
                    // FR-12 + FR-13: IDW heatmap overlay
                    if (_points.isNotEmpty)
                      Positioned.fill(
                        child: CustomPaint(
                          painter: _HeatmapPainter(_points),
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
                            color: _rssiColor2(p.rssi),
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.white, width: 2),
                            boxShadow: const [
                              BoxShadow(color: Colors.black26, blurRadius: 3),
                            ],
                          ),
                        ),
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

  // ── Legend bar ───────────────────────────────────────────────────────────

  Widget _buildLegend() => Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: Colors.white,
          border: Border(top: BorderSide(color: Colors.grey.shade200)),
        ),
        child: Row(
          children: [
            _legendChip(Colors.green, 'Excellent', '≥ −55'),
            const Spacer(),
            _legendChip(Colors.yellow.shade700, 'Good', '−55–−65'),
            const Spacer(),
            _legendChip(Colors.orange, 'Fair', '−65–−75'),
            const Spacer(),
            _legendChip(Colors.red, 'Dead zone', '< −75'),
            const Spacer(),
            TextButton.icon(
              onPressed: _importFloorPlan,
              icon: const Icon(Icons.upload_file, size: 16),
              label: const Text('Change', style: TextStyle(fontSize: 12)),
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
          ],
        ),
      );

  Widget _legendChip(Color color, String label, String range) => Row(
        children: [
          Container(
            width: 12,
            height: 12,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(3),
            ),
          ),
          const SizedBox(width: 5),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label,
                  style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w600)),
              Text(range,
                  style: TextStyle(fontSize: 9, color: Colors.grey.shade500)),
            ],
          ),
        ],
      );

  // ── Color helpers ─────────────────────────────────────────────────────────

  Color _rssiColor(int? rssi) {
    if (rssi == null) return Colors.grey;
    if (rssi >= -55) return Colors.green;
    if (rssi >= -65) return Colors.yellow.shade700;
    if (rssi >= -75) return Colors.orange;
    return Colors.red;
  }

  Color _rssiColor2(double rssi) {
    if (rssi >= -55) return Colors.green;
    if (rssi >= -65) return Colors.yellow.shade700;
    if (rssi >= -75) return Colors.orange;
    return Colors.red;
  }
}

// ── FR-12 + FR-13: IDW heatmap painter ───────────────────────────────────────

class _HeatmapPainter extends CustomPainter {
  final List<_SignalPoint> points;
  const _HeatmapPainter(this.points);

  @override
  void paint(Canvas canvas, Size size) {
    const step = 8.0;
    final paint = Paint()..style = PaintingStyle.fill;
    for (double x = 0; x < size.width; x += step) {
      for (double y = 0; y < size.height; y += step) {
        // IDW uses relative coords (0–1) so it's resolution-independent
        final rssi = _idw(x / size.width, y / size.height);
        paint.color = _rssiToColor(rssi).withValues(alpha: 0.45);
        canvas.drawRect(Rect.fromLTWH(x, y, step, step), paint);
      }
    }
  }

  // Inverse Distance Weighting interpolation (power = 2)
  double _idw(double rx, double ry) {
    double weightSum = 0, valueSum = 0;
    for (final p in points) {
      final d = sqrt(pow(rx - p.x, 2) + pow(ry - p.y, 2));
      if (d < 0.001) return p.rssi; // exactly on a measurement point
      final w = 1.0 / (d * d);
      valueSum += w * p.rssi;
      weightSum += w;
    }
    return valueSum / weightSum;
  }

  // FR-13: dead zone (< −75 dBm) → red
  Color _rssiToColor(double rssi) {
    if (rssi < -75) return Colors.red;
    if (rssi < -65) return Colors.orange;
    if (rssi < -55) return Colors.yellow;
    return Colors.green;
  }

  @override
  bool shouldRepaint(_HeatmapPainter old) => old.points != points;
}
