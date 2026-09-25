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

class _SignalPoint {
  final double x; // 0–1 relative to image width
  final double y; // 0–1 relative to image height
  final double rssi;
  const _SignalPoint(this.x, this.y, this.rssi);
}

class TrackMapperPage extends StatefulWidget {
  const TrackMapperPage({super.key});

  @override
  State<TrackMapperPage> createState() => _TrackMapperPageState();
}

class _TrackMapperPageState extends State<TrackMapperPage> {
  Uint8List? _imageBytes;
  Size? _imageSize;
  final List<_SignalPoint> _points = [];
  int? _currentRssi;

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
        _points.add(_SignalPoint(newPos.dx, newPos.dy, _currentRssi!.toDouble()));
      }
    });
  }

  // Tap sets the start point, or corrects drift while walking
  void _onTapDown(TapDownDetails details, Size widgetSize) {
    final rx = (details.localPosition.dx / widgetSize.width).clamp(0.0, 1.0);
    final ry = (details.localPosition.dy / widgetSize.height).clamp(0.0, 1.0);

    if (_settingStart) {
      setState(() {
        _currentPos = Offset(rx, ry);
        _path
          ..clear()
          ..add(Offset(rx, ry));
        _settingStart = false;
      });
      return;
    }

    if (_tracking) {
      setState(() {
        _currentPos = Offset(rx, ry);
        _path.add(Offset(rx, ry));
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
                Icon(Icons.wifi, color: _rssiColor(_currentRssi), size: 18),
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
                    // Recorded signal points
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
