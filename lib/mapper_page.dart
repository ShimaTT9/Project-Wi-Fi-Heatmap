import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:image_picker/image_picker.dart';
import 'access_points.dart';
import 'geotag.dart';
import 'guide.dart';
import 'heatmap.dart';
import 'scale_tool.dart';
import 'summary_sheet.dart';
import 'survey_dialogs.dart';
import 'survey_store.dart';
import 'wifi_link.dart';

class MapperPage extends StatefulWidget {
  // False while another tab is shown or the app is in the background
  final bool active;
  const MapperPage({super.key, this.active = true});

  @override
  State<MapperPage> createState() => _MapperPageState();
}

class _MapperPageState extends State<MapperPage> {
  Uint8List? _imageBytes;
  Size? _imageSize;
  final List<SignalPoint> _points = [];
  LinkSample? _link; // latest reading of the connected link
  SpotMeasurement? _measuring; // the tapped spot being measured
  bool _showGrid = true;
  bool _showHeatmap = true;
  bool _measuredOnly = true; // grey beyond the reach of the points
  MapMetric _metric = MapMetric.signal; // what the heatmap, dots and legend show
  Offset? _probe; // long-press inspection point, relative 0–1 coords
  double? _floorWidthMeters;
  TwoPointScale? _scalePick; // set while the scale's two points are placed
  String? _apFilter; // BSSID whose points the map shows; null shows every AP

  // The saved survey on the map, and what it held when saved or opened
  String? _surveyId;
  String? _surveyName;
  List<SignalPoint> _savedPoints = const [];
  double? _savedWidth;

  final LinkSampler _sampler = LinkSampler();
  Timer? _pollTimer;
  bool _polling = false;
  late final GeoTracker _geo = GeoTracker(() {
    if (mounted) setState(() {});
  });

  // Faster than Android's own RSSI refresh, so a new value is seen promptly
  static const _pollInterval = Duration(milliseconds: 500);

  @override
  void initState() {
    super.initState();
    if (widget.active) _startPolling();
  }

  @override
  void didUpdateWidget(MapperPage old) {
    super.didUpdateWidget(old);
    if (widget.active == old.active) return;
    if (widget.active) {
      _startPolling();
    } else {
      _stopPolling();
      // Readings from after the user left the tab would not belong to the spot
      _measuring = null;
    }
  }

  @override
  void dispose() {
    _stopPolling();
    super.dispose();
  }

  void _startPolling() {
    _pollTimer?.cancel();
    _poll();
    _pollTimer = Timer.periodic(_pollInterval, (_) => _poll());
    _geo.start();
  }

  void _stopPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
    _geo.stop();
  }

  Future<void> _poll() async {
    if (_polling) return;
    _polling = true;
    final reading = await _sampler.read();
    _polling = false;
    if (!mounted) return;

    final previous = _link;
    final measuring = _measuring;
    if (measuring == null) {
      if (previous?.rssi == reading?.rssi && previous?.bssid == reading?.bssid) {
        _link = reading;
      } else {
        setState(() => _link = reading);
      }
    } else if (reading == null) {
      setState(() {
        _link = null;
        _measuring = null;
      });
      _snack('Wi-Fi disconnected — point not recorded');
    } else {
      setState(() {
        _link = reading;
        if (measuring.add(reading)) {
          _points.add(measuring.toPoint(geo: _geo.current));
          _measuring = null;
        }
      });
    }

    if (_points.isNotEmpty || _measuring != null) {
      final roam = roamMessage(previous, reading);
      if (roam != null) _snack(roam);
    }
  }

  void _snack(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 2)),
    );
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
      _measuring = null;
      _floorWidthMeters = null;
      _scalePick = null;
      _apFilter = null;
      _surveyId = null;
      _surveyName = null;
      _savedPoints = const [];
      _savedWidth = null;
    });
  }

  bool get _unsaved =>
      _points.isNotEmpty &&
      (!listEquals(_points, _savedPoints) || _floorWidthMeters != _savedWidth);

  Future<void> _saveSurvey() async {
    final saved = await saveSurvey(
      context,
      id: _surveyId,
      name: _surveyName,
      build: (name, savedAt) => Survey(
        kind: SurveyKind.mapper,
        name: name,
        savedAt: savedAt,
        floorPlan: _imageBytes!,
        points: List.of(_points),
        widthMeters: _floorWidthMeters,
        showGrid: _showGrid,
        showHeatmap: _showHeatmap,
        measuredOnly: _measuredOnly,
      ),
    );
    if (saved == null || !mounted) return;
    setState(() {
      _surveyId = saved.id;
      _surveyName = saved.survey.name;
      _savedPoints = saved.survey.points;
      _savedWidth = saved.survey.widthMeters;
    });
    _snack('Saved "${saved.survey.name}"');
  }

  Future<void> _openSurvey() async {
    final opened = await openSurvey(context, SurveyKind.mapper, unsaved: _unsaved);
    if (opened == null || !mounted) return;
    final s = opened.survey;
    setState(() {
      _imageBytes = s.floorPlan;
      _imageSize = opened.planSize;
      _points
        ..clear()
        ..addAll(s.points);
      _measuring = null;
      _floorWidthMeters = s.widthMeters;
      _showGrid = s.showGrid;
      _showHeatmap = s.showHeatmap;
      _measuredOnly = s.measuredOnly;
      _scalePick = null;
      _apFilter = null;
      _probe = null;
      _surveyId = opened.id;
      _surveyName = s.name;
      _savedPoints = s.points;
      _savedWidth = s.widthMeters;
    });
    _snack('Opened "${s.name}"');
  }

  // The AP filter, unless no point is left from that AP
  String? get _shownAp => _points.any((p) => p.bssid == _apFilter) ? _apFilter : null;

  Future<void> _setScale() async {
    final method = await askScaleMethod(context, _floorWidthMeters);
    if (method == null || !mounted) return;
    if (method == ScaleMethod.twoPoints) {
      setState(() => _scalePick = TwoPointScale());
      return;
    }
    final double? result;
    if (method == ScaleMethod.width) {
      result = await askFloorWidthMeters(context, _floorWidthMeters);
    } else {
      result = await askPixelScaleWidth(context, _imageSize!.width);
    }
    if (result != null && mounted) setState(() => _floorWidthMeters = result);
  }

  // While setting the scale, taps place its ends instead of measuring
  void _tapScale(TwoPointScale pick, Offset rel, Size size) {
    if (!pick.place(rel, size)) {
      _snack('Pick two points further apart');
      return;
    }
    setState(() {});
  }

  void _startScaleDrag(TwoPointScale pick, Offset rel, Size size) {
    HapticFeedback.selectionClick();
    setState(() => pick.startDrag(rel, size));
  }

  Future<void> _finishScale() async {
    final pick = _scalePick;
    if (pick == null) return;
    final width = await askTwoPointWidth(context, pick, _imageSize!.height / _imageSize!.width);
    // Cancelled: the ends stay where they are
    if (width == null || !mounted || _scalePick != pick) return;
    setState(() {
      _floorWidthMeters = width;
      _scalePick = null;
    });
    _snack('Scale set: the plan is ${width.toStringAsFixed(1)} m wide');
  }

  Offset _toRelative(Offset local, Size size) => Offset(
        (local.dx / size.width).clamp(0.0, 1.0),
        (local.dy / size.height).clamp(0.0, 1.0),
      );

  // FR-11: A tap starts a measurement at that spot; the point is added once
  // fresh readings are in (see SpotMeasurement)
  void _onTapUp(TapUpDetails details, Size widgetSize) {
    final pick = _scalePick;
    if (pick != null) {
      _tapScale(pick, _toRelative(details.localPosition, widgetSize), widgetSize);
      return;
    }
    if (_measuring != null) {
      _snack('Still measuring the last point — hold still');
      return;
    }
    if (_link == null) {
      _snack('No Wi-Fi signal detected');
      return;
    }
    final rel = _toRelative(details.localPosition, widgetSize);
    setState(() => _measuring = SpotMeasurement(rel, DateTime.now(), _link));
  }

  // Cancels a measurement in progress, otherwise removes the last point
  void _undo() {
    if (_measuring != null) {
      setState(() => _measuring = null);
      return;
    }
    if (_points.isEmpty) return;
    setState(() => _points.removeLast());
  }

  void _openSummary() => showSignalSummary(
        context,
        title: 'Wi-Fi Mapper',
        floorPlan: _imageBytes!,
        imageSize: _imageSize!,
        points: _points,
        apFilter: _shownAp,
        widthMeters: _floorWidthMeters,
        showGrid: _showGrid,
        showHeatmap: _showHeatmap,
        measuredOnly: _measuredOnly,
      );

  String _statusText() {
    final measuring = _measuring;
    if (measuring != null) {
      return measuring.waitingForFresh
          ? 'Measuring… waiting for a fresh reading — hold still'
          : 'Measuring… ${measuring.readingCount} readings — hold still';
    }
    final link = _link;
    if (link == null) return 'No Wi-Fi signal detected';
    final ap = link.bssid == null ? '' : ' · AP …${shortBssid(link.bssid!)}';
    return 'RSSI: ${link.rssi} dBm$ap — tap to record, long-press to inspect';
  }

  // Grey when the point has no value on the chosen layer
  Color _dotColor(SignalPoint p) {
    final v = _metric.valueOf(p);
    return v == null ? kNotMeasuredColor : _metric.color(v);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final purple = theme.colorScheme.primary;
    final link = _link;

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
          if (_points.isNotEmpty)
            IconButton(
              icon: const Icon(Icons.assessment_outlined),
              tooltip: 'Signal summary & export',
              onPressed: _openSummary,
            ),
          if (_points.isNotEmpty || _measuring != null) ...[
            IconButton(
              icon: const Icon(Icons.undo),
              tooltip: _measuring != null ? 'Cancel measurement' : 'Remove last point',
              onPressed: _undo,
            ),
            IconButton(
              icon: const Icon(Icons.delete_outline),
              tooltip: 'Clear all',
              onPressed: () => setState(() {
                _points.clear();
                _measuring = null;
              }),
            ),
          ],
          SurveyMenuButton(
            onSave: _imageBytes == null ? null : _saveSurvey,
            onOpen: _openSurvey,
            onGuide: () => openGuide(context, GuideTopic.mapper),
          ),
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
                  color: link != null ? rssiColor(link.rssi.toDouble()) : Colors.grey,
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

          if (_imageBytes != null)
            Container(
              width: double.infinity,
              color: Colors.grey.shade50,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Wrap(
                spacing: 8,
                runSpacing: 4,
                children: [
                  ActionChip(
                    avatar: const Icon(Icons.straighten, size: 16),
                    label: Text(_floorWidthMeters != null
                        ? 'Scale: ${_floorWidthMeters!.toStringAsFixed(1)} m wide'
                        : 'Set Scale'),
                    onPressed: _setScale,
                  ),
                  GpsChip(geo: _geo),
                ],
              ),
            ),

          if (_scalePick != null)
            ScaleModeBar(
              text: _scalePick!.instruction,
              onCancel: () => setState(() => _scalePick = null),
              onDone: _scalePick!.complete && !_scalePick!.dragging ? _finishScale : null,
            ),

          if (_imageBytes != null)
            MapLayerBar(
              showGrid: _showGrid,
              showHeatmap: _showHeatmap,
              measuredOnly: _measuredOnly,
              onGridChanged: (v) => setState(() => _showGrid = v),
              onHeatmapChanged: (v) => setState(() => _showHeatmap = v),
              onMeasuredOnlyChanged: (v) => setState(() => _measuredOnly = v),
              widthMeters: _floorWidthMeters,
              leading: ApFilterChip(
                points: _points,
                selected: _shownAp,
                onSelected: (bssid) => setState(() => _apFilter = bssid),
              ),
            ),

          // ── Floor plan + heatmap ──────────────────────────────────────
          Expanded(
            child: _imageBytes == null ? _buildPlaceholder() : _buildMapView(),
          ),

          // ── Legend ────────────────────────────────────────────────────
          if (_imageBytes != null)
            HeatmapLegend(
              metric: _metric,
              onMetricChanged: (m) => setState(() => _metric = m),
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
            const SizedBox(height: 12),
            TextButton.icon(
              onPressed: _openSurvey,
              icon: const Icon(Icons.folder_open),
              label: const Text('Open saved survey'),
            ),
            TextButton.icon(
              onPressed: () => openGuide(context, GuideTopic.mapper),
              icon: const Icon(Icons.help_outline),
              label: const Text('How to use the Mapper'),
            ),
            const SizedBox(height: 80),
          ],
        ),
      );

  // ── Floor plan with heatmap + grid overlay ───────────────────────────────

  Widget _buildMapView() {
    final aspect = _imageSize!.width / _imageSize!.height;
    final measuring = _measuring;
    final shownAp = _shownAp;
    final shown = pointsOfAp(_points, shownAp);
    final roams = [
      for (final i in roamIndexes(_points))
        if (shownAp == null || _points[i].bssid == shownAp) _points[i],
    ];
    final reach = _measuredOnly ? measuredReach(_floorWidthMeters) : null;
    return SingleChildScrollView(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: AspectRatio(
          aspectRatio: aspect,
          child: LayoutBuilder(
            builder: (ctx, constraints) {
              final size = Size(constraints.maxWidth, constraints.maxHeight);
              final scale = _scalePick;
              final dragged = scale?.draggedEnd;
              // While setting the scale, a long press drags an end instead of
              // showing the probe
              return GestureDetector(
                onTapUp: (d) => _onTapUp(d, size),
                onLongPressStart: (d) {
                  final rel = _toRelative(d.localPosition, size);
                  if (scale != null) {
                    _startScaleDrag(scale, rel, size);
                  } else {
                    setState(() => _probe = rel);
                  }
                },
                onLongPressMoveUpdate: (d) {
                  final rel = _toRelative(d.localPosition, size);
                  setState(() {
                    if (scale != null) {
                      scale.drag(rel);
                    } else {
                      _probe = rel;
                    }
                  });
                },
                onLongPressEnd: (_) => setState(() {
                  if (scale != null) {
                    scale.endDrag();
                  } else {
                    _probe = null;
                  }
                }),
                child: Stack(
                  children: [
                    // FR-10: floor plan image
                    Positioned.fill(
                      child: Image.memory(_imageBytes!, fit: BoxFit.fill),
                    ),
                    // FR-12 + FR-13: smooth IDW heatmap overlay
                    if (_showHeatmap && shown.isNotEmpty)
                      Positioned.fill(
                        child: RepaintBoundary(
                          child: Opacity(
                            opacity: kHeatmapOpacity,
                            child: CustomPaint(
                                painter: HeatmapPainter(shown, reach: reach, metric: _metric)),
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
                    for (final p in shown)
                      Positioned(
                        left: p.x * size.width - 7,
                        top: p.y * size.height - 7,
                        child: Container(
                          width: 14,
                          height: 14,
                          decoration: BoxDecoration(
                            color: _dotColor(p),
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.white, width: 2),
                            boxShadow: const [
                              BoxShadow(color: Colors.black26, blurRadius: 3),
                            ],
                          ),
                        ),
                      ),
                    // Where the phone switched to another AP
                    for (final p in roams)
                      RoamMarker(at: Offset(p.x * size.width, p.y * size.height)),
                    // Spot being measured
                    if (measuring != null)
                      Positioned(
                        left: measuring.position.dx * size.width - 13,
                        top: measuring.position.dy * size.height - 13,
                        child: Container(
                          width: 26,
                          height: 26,
                          padding: const EdgeInsets.all(3),
                          decoration: const BoxDecoration(
                            color: Colors.white,
                            shape: BoxShape.circle,
                            boxShadow: [BoxShadow(color: Colors.black26, blurRadius: 3)],
                          ),
                          child: const CircularProgressIndicator(strokeWidth: 3),
                        ),
                      ),
                    if (scale != null)
                      Positioned.fill(
                        child: CustomPaint(painter: ScaleLinePainter(scale.a, scale.b)),
                      ),
                    if (dragged != null)
                      ScaleLoupe(image: _imageBytes!, focus: dragged, size: size),
                    if (_probe != null)
                      SignalProbe(
                        points: shown,
                        rel: _probe!,
                        size: size,
                        widthMeters: _floorWidthMeters,
                        reach: reach,
                        metric: _metric,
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
