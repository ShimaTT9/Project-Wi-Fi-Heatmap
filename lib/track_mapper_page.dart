import 'dart:async';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:flutter_internet_signal/flutter_internet_signal.dart';
import 'package:pedometer/pedometer.dart';
import 'package:flutter_compass/flutter_compass.dart';
import 'package:permission_handler/permission_handler.dart';
import 'heatmap.dart';

class TrackMapperPage extends StatefulWidget {
  const TrackMapperPage({super.key});

  @override
  State<TrackMapperPage> createState() => _TrackMapperPageState();
}

class _TrackMapperPageState extends State<TrackMapperPage> {
  Uint8List? _imageBytes;
  Size? _imageSize;
  final List<SignalPoint> _points = [];
  int? _currentRssi;
  bool _showGrid = true;
  bool _showHeatmap = true;
  Offset? _probe; // long-press inspection point, relative 0–1 coords

  // Indoor PDR (pedestrian dead reckoning) tracking state
  double? _floorWidthMeters;
  final double _strideMeters = 0.75;
  bool _settingStart = false;
  bool _tracking = false;
  Offset? _currentPos; // live PDR-estimated position, relative 0–1 coords
  final List<Offset> _path = [];
  double? _rawHeadingDeg;
  double? _headingOffsetDeg;
  int? _stepBaseline;
  int _sessionSteps = 0;

  final FlutterInternetSignal _signal = FlutterInternetSignal();
  Timer? _rssiTimer;
  StreamSubscription<CompassEvent>? _compassSub;
  StreamSubscription<StepCount>? _stepSub;

  @override
  void initState() {
    super.initState();
    _refreshRssi();
    _rssiTimer = Timer.periodic(const Duration(seconds: 2), (_) => _refreshRssi());
    _compassSub = FlutterCompass.events?.listen((event) {
      if (mounted && event.heading != null) setState(() => _rawHeadingDeg = event.heading);
    });
  }

  @override
  void dispose() {
    _rssiTimer?.cancel();
    _compassSub?.cancel();
    _stepSub?.cancel();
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
    _stopWalking();
    setState(() {
      _imageBytes = bytes;
      _imageSize = Size(img.width.toDouble(), img.height.toDouble());
      _points.clear();
      _floorWidthMeters = null;
      _currentPos = null;
      _path.clear();
      _headingOffsetDeg = null;
      _settingStart = false;
    });
  }

  // Prompt for the floor plan's real-world width so step displacement (meters)
  // can be converted into relative image coordinates.
  Future<void> _setScale() async {
    final controller = TextEditingController(
      text: _floorWidthMeters != null ? _floorWidthMeters!.toStringAsFixed(1) : '',
    );
    final result = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Set Floor Plan Scale'),
        content: TextField(
          controller: controller,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Real-world width (meters)',
            hintText: 'e.g. 20',
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, double.tryParse(controller.text)),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (result != null && result > 0 && mounted) {
      setState(() => _floorWidthMeters = result);
    }
  }

  void _toggleSetStart() => setState(() => _settingStart = !_settingStart);

  void _calibrateHeading() {
    if (_rawHeadingDeg == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Compass not ready yet'), duration: Duration(seconds: 1)),
      );
      return;
    }
    setState(() => _headingOffsetDeg = _rawHeadingDeg);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Heading calibrated — face this direction as "up" on the floor plan'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  Future<void> _toggleWalking() async {
    if (_tracking) {
      _stopWalking();
      return;
    }
    if (_floorWidthMeters == null || _currentPos == null || _headingOffsetDeg == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Set scale, start point, and heading first'),
          duration: Duration(seconds: 2),
        ),
      );
      return;
    }
    final status = await Permission.activityRecognition.request();
    if (!status.isGranted) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Step counter permission is required'), duration: Duration(seconds: 2)),
        );
      }
      return;
    }
    _stepBaseline = null;
    _sessionSteps = 0;
    if (mounted) setState(() => _tracking = true);
    _stepSub = Pedometer.stepCountStream.listen(_onStepCount, onError: (_) {});
  }

  void _stopWalking() {
    _stepSub?.cancel();
    _stepSub = null;
    if (mounted) setState(() => _tracking = false);
  }

  void _onStepCount(StepCount event) {
    _stepBaseline ??= event.steps;
    final total = event.steps - _stepBaseline!;
    final delta = total - _sessionSteps;
    _sessionSteps = total;
    if (delta > 0 && _tracking) _advance(delta);
  }

  // Dead-reckoning step: move the estimated position by `steps` in the
  // calibrated heading direction, then auto-record a signal point there.
  void _advance(int steps) {
    final pos = _currentPos;
    final width = _floorWidthMeters;
    final size = _imageSize;
    if (pos == null || width == null || size == null) return;

    final headingRad = ((_rawHeadingDeg ?? 0) - (_headingOffsetDeg ?? 0)) * pi / 180;
    final distance = steps * _strideMeters;
    final heightMeters = width * (size.height / size.width);
    final drx = (distance * sin(headingRad)) / width;
    final dry = -(distance * cos(headingRad)) / heightMeters;
    final newPos = Offset(
      (pos.dx + drx).clamp(0.0, 1.0),
      (pos.dy + dry).clamp(0.0, 1.0),
    );

    setState(() {
      _currentPos = newPos;
      _path.add(newPos);
      if (_currentRssi != null) {
        _points.add(SignalPoint(newPos.dx, newPos.dy, _currentRssi!.toDouble()));
      }
    });
  }

  Offset _toRelative(Offset local, Size size) => Offset(
        (local.dx / size.width).clamp(0.0, 1.0),
        (local.dy / size.height).clamp(0.0, 1.0),
      );

  // Tap sets the start point, or corrects drift while walking
  void _onTapUp(TapUpDetails details, Size widgetSize) {
    final rel = _toRelative(details.localPosition, widgetSize);

    if (_settingStart) {
      setState(() {
        _currentPos = rel;
        _path
          ..clear()
          ..add(rel);
        _settingStart = false;
      });
      return;
    }

    if (_tracking) {
      setState(() {
        _currentPos = rel;
        _path.add(rel);
      });
    }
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
        title: const Text('Wi-Fi Tracker'),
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
              onPressed: () => setState(() {
                _points.clear();
                _path.clear();
                if (_currentPos != null) _path.add(_currentPos!);
              }),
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
                    _statusText(),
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

          // ── Indoor PDR tracking controls ───────────────────────────────
          if (_imageBytes != null) _buildTrackingControls(),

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
          : FloatingActionButton.extended(
              onPressed: _toggleWalking,
              backgroundColor: _tracking ? Colors.red : null,
              icon: Icon(_tracking ? Icons.stop : Icons.directions_walk),
              label: Text(_tracking ? 'Stop Walking' : 'Start Walking'),
            ),
    );
  }

  String _statusText() {
    if (_currentRssi == null) return 'No Wi-Fi signal detected';
    if (_tracking) {
      final distance = _sessionSteps * _strideMeters;
      return 'RSSI: $_currentRssi dBm — Walking: $_sessionSteps steps (${distance.toStringAsFixed(1)} m)';
    }
    return 'RSSI: $_currentRssi dBm — set up, then Start Walking';
  }

  // ── Indoor PDR setup controls: scale, start point, heading calibration ────

  Widget _buildTrackingControls() => Container(
        color: Colors.grey.shade50,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            ActionChip(
              avatar: const Icon(Icons.straighten, size: 16),
              label: Text(_floorWidthMeters != null
                  ? 'Scale: ${_floorWidthMeters!.toStringAsFixed(1)} m'
                  : 'Set Scale'),
              onPressed: _setScale,
            ),
            ActionChip(
              avatar: Icon(_settingStart ? Icons.check_circle : Icons.pin_drop, size: 16),
              label: Text(_settingStart
                  ? 'Tap floor plan...'
                  : (_currentPos != null ? 'Start set' : 'Set Start')),
              onPressed: _toggleSetStart,
            ),
            ActionChip(
              avatar: const Icon(Icons.explore, size: 16),
              label: Text(_headingOffsetDeg != null ? 'Heading set' : 'Calibrate Heading'),
              onPressed: _calibrateHeading,
            ),
          ],
        ),
      );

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
                      Positioned.fill(
                        child: RepaintBoundary(
                          child: CustomPaint(
                            painter: GridPainter(widthMeters: _floorWidthMeters),
                          ),
                        ),
                      ),
                    // Recorded signal points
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
                    // Walked path (PDR trail)
                    if (_path.length > 1)
                      Positioned.fill(
                        child: CustomPaint(painter: _PathPainter(_path)),
                      ),
                    // Live PDR position marker
                    if (_currentPos != null)
                      Positioned(
                        left: _currentPos!.dx * size.width - 11,
                        top: _currentPos!.dy * size.height - 11,
                        child: Transform.rotate(
                          angle: ((_rawHeadingDeg ?? 0) - (_headingOffsetDeg ?? 0)) * pi / 180,
                          child: Container(
                            width: 22,
                            height: 22,
                            decoration: BoxDecoration(
                              color: Colors.blue,
                              shape: BoxShape.circle,
                              border: Border.all(color: Colors.white, width: 2),
                              boxShadow: const [
                                BoxShadow(color: Colors.black38, blurRadius: 4),
                              ],
                            ),
                            child: const Icon(Icons.navigation, color: Colors.white, size: 14),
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

// ── PDR walked-path painter ──────────────────────────────────────────────────

class _PathPainter extends CustomPainter {
  final List<Offset> path;
  const _PathPainter(this.path);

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
  bool shouldRepaint(_PathPainter old) => old.path != path;
}
