import 'dart:async';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:image_picker/image_picker.dart';
import 'package:flutter_compass/flutter_compass.dart';
import 'package:sensors_plus/sensors_plus.dart';
import 'access_points.dart';
import 'drift_correction.dart';
import 'geotag.dart';
import 'guide.dart';
import 'heatmap.dart';
import 'scale_tool.dart';
import 'step_detector.dart';
import 'stride.dart';
import 'summary_sheet.dart';
import 'survey_dialogs.dart';
import 'survey_store.dart';
import 'wifi_link.dart';

class TrackMapperPage extends StatefulWidget {
  // False while another tab is shown or the app is in the background
  final bool active;
  const TrackMapperPage({super.key, this.active = true});

  @override
  State<TrackMapperPage> createState() => _TrackMapperPageState();
}

class _TrackMapperPageState extends State<TrackMapperPage> {
  Uint8List? _imageBytes;
  Size? _imageSize;
  final List<SignalPoint> _points = [];
  final List<int> _pointPathIndex = []; // where in _path each point was recorded
  LinkSample? _link; // latest reading of the connected link
  bool _showGrid = true;
  bool _showHeatmap = true;
  bool _measuredOnly = true; // grey beyond the reach of the points
  MapMetric _metric = MapMetric.signal; // what the heatmap, dots and legend show
  Offset? _probe; // long-press inspection point, relative 0–1 coords

  // Indoor PDR (pedestrian dead reckoning) tracking state
  double? _floorWidthMeters;
  TwoPointScale? _scalePick; // set while the scale's two points are placed
  String? _apFilter; // BSSID whose points the map shows; null shows every AP
  double _strideMeters = kDefaultStride;
  StrideStore? _strideStore; // null until opened, or if the phone has no storage
  StrideWalk? _strideWalk; // set while a stride calibration walk counts steps
  bool _settingStart = false;
  bool _tracking = false;
  Offset? _currentPos; // live PDR-estimated position, relative 0–1 coords
  final List<Offset> _path = [];
  // Path indexes of positions known to be right: the start and each drift
  // correction. A correction is spread back to the latest of them.
  final List<int> _fixes = [];
  // Index in _points of the first point on the current path. Points before it
  // were recorded on a path that Set Start replaced, so corrections leave them.
  int _firstPathPoint = 0;
  double? _rawHeadingDeg;
  double? _headingOffsetDeg;
  int _sessionSteps = 0;
  int _ignoredSteps = 0; // peaks left out because the phone was shaking
  bool _shaking = false; // steps are paused while the phone moves too fast

  // The saved survey on the map, and what it held when saved or opened
  String? _surveyId;
  String? _surveyName;
  List<SignalPoint> _savedPoints = const [];
  double? _savedWidth;

  final LinkSampler _sampler = LinkSampler();
  final FreshReadings _fresh = FreshReadings(); // which steps record a point
  Timer? _pollTimer;
  bool _polling = false;
  StreamSubscription<CompassEvent>? _compassSub;
  StreamSubscription<AccelerometerEvent>? _accelSub;
  StreamSubscription<GyroscopeEvent>? _gyroSub;
  // While another tab is shown, the chip isn't visible and needn't redraw
  late final GeoTracker _geo = GeoTracker(() {
    if (mounted && widget.active) setState(() {});
  });

  @override
  void initState() {
    super.initState();
    _updateSensors();
    _loadStride();
  }

  @override
  void didUpdateWidget(TrackMapperPage old) {
    super.didUpdateWidget(old);
    if (widget.active != old.active) _updateSensors();
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _compassSub?.cancel();
    _accelSub?.cancel();
    _gyroSub?.cancel();
    _strideWalk?.stop();
    _geo.stop();
    super.dispose();
  }

  // Compass, RSSI and location run while the tab is visible, and keep running
  // during a walk even if the user switches to another tab
  void _updateSensors() {
    final needed = widget.active || _tracking;
    if (needed && _pollTimer == null) {
      _poll();
      // Faster than Android's own RSSI refresh, so a new value reaches a
      // point within about one step
      _pollTimer = Timer.periodic(const Duration(milliseconds: 500), (_) => _poll());
      _compassSub = FlutterCompass.events?.listen(_onCompass);
      _geo.start();
    } else if (!needed && _pollTimer != null) {
      _pollTimer?.cancel();
      _pollTimer = null;
      _compassSub?.cancel();
      _compassSub = null;
      _geo.stop();
    }
  }

  Future<void> _poll() async {
    if (_polling) return;
    _polling = true;
    final reading = await _sampler.read();
    _polling = false;
    if (!mounted) return;
    _fresh.add(reading);
    final previous = _link;
    if (widget.active && (previous?.rssi != reading?.rssi || previous?.bssid != reading?.bssid)) {
      setState(() => _link = reading);
    } else {
      _link = reading;
    }
    // Snackbars would show on the visible tab, so only while this one is shown
    if (widget.active && (_tracking || _points.isNotEmpty)) {
      final roam = roamMessage(previous, reading);
      if (roam != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(roam), duration: const Duration(seconds: 2)),
        );
      }
    }
  }

  // About 33 events per second: redraw only when the arrow visibly turns
  void _onCompass(CompassEvent event) {
    final heading = event.heading;
    if (heading == null) return;
    final previous = _rawHeadingDeg;
    if (mounted && widget.active && (previous == null || _angleBetween(previous, heading) >= 1)) {
      setState(() => _rawHeadingDeg = heading);
    } else {
      _rawHeadingDeg = heading;
    }
  }

  static double _angleBetween(double a, double b) {
    final d = (a - b).abs() % 360;
    return d > 180 ? 360 - d : d;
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
      _pointPathIndex.clear();
      _floorWidthMeters = null;
      _currentPos = null;
      _path.clear();
      _fixes.clear();
      _firstPathPoint = 0;
      _headingOffsetDeg = null;
      _settingStart = false;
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
        kind: SurveyKind.tracker,
        name: name,
        savedAt: savedAt,
        floorPlan: _imageBytes!,
        points: List.of(_points),
        widthMeters: _floorWidthMeters,
        showGrid: _showGrid,
        showHeatmap: _showHeatmap,
        measuredOnly: _measuredOnly,
        path: List.of(_path),
        pointPathIndex: List.of(_pointPathIndex),
        position: _currentPos,
        headingOffsetDeg: _headingOffsetDeg,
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

  // The walk can carry on from the saved position, with the saved heading
  // calibration
  Future<void> _openSurvey() async {
    final opened = await openSurvey(context, SurveyKind.tracker, unsaved: _unsaved);
    if (opened == null || !mounted) return;
    final s = opened.survey;
    _stopWalking();
    setState(() {
      _imageBytes = s.floorPlan;
      _imageSize = opened.planSize;
      _points
        ..clear()
        ..addAll(s.points);
      _pointPathIndex
        ..clear()
        ..addAll(s.pointPathIndex);
      _path
        ..clear()
        ..addAll(s.path);
      // A saved survey does not keep its corrections, so the walk counts as
      // right up to where it ended, and its points stay where they are
      _fixes
        ..clear()
        ..addAll([if (s.path.isNotEmpty) s.path.length - 1]);
      _firstPathPoint = s.points.length;
      _currentPos = s.position;
      _headingOffsetDeg = s.headingOffsetDeg;
      _floorWidthMeters = s.widthMeters;
      _showGrid = s.showGrid;
      _showHeatmap = s.showHeatmap;
      _measuredOnly = s.measuredOnly;
      _settingStart = false;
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

  // Drops older messages still waiting, so the one shown matches the last action
  void _snack(String message) {
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(content: Text(message), duration: const Duration(seconds: 2)),
      );
  }

  // The real-world width also converts step displacement (meters) into
  // relative image coordinates.
  Future<void> _setScale() async {
    if (_tracking) {
      _snack('Stop walking before changing the scale');
      return;
    }
    final method = await askScaleMethod(context, _floorWidthMeters);
    if (method == null || !mounted) return;
    if (method == ScaleMethod.twoPoints) {
      setState(() {
        _scalePick = TwoPointScale();
        _settingStart = false;
      });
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

  // While setting the scale, taps place its ends instead of setting the start
  // or correcting drift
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

  void _toggleSetStart() => setState(() {
        _settingStart = !_settingStart;
        _scalePick = null;
      });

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

  // The stride set earlier on this phone, if any
  Future<void> _loadStride() async {
    try {
      final store = await StrideStore.open();
      _strideStore = store;
      final saved = await store.read();
      // Not during a walk: the distance shown so far used the default
      if (saved != null && mounted && !_tracking) setState(() => _strideMeters = saved);
    } catch (_) {
      // No storage: the stride is not kept between launches
    }
  }

  Future<void> _setStride() async {
    if (_tracking) {
      _snack('Stop walking before changing the stride');
      return;
    }
    final method = await askStrideMethod(context, _strideMeters);
    if (method == null || !mounted) return;
    switch (method) {
      case StrideMethod.walk:
        _startStrideWalk();
      case StrideMethod.type:
        final meters = await askStrideMeters(context, _strideMeters);
        if (meters == null || !mounted) return;
        if (!isWalkingStride(meters)) {
          _snack('A stride is between ${strideLabel(kMinStride)} and ${strideLabel(kMaxStride)}');
          return;
        }
        _useStride(meters, 'Stride set to ${strideLabel(meters)}');
      case StrideMethod.reset:
        _useStride(kDefaultStride, 'Stride back to the default ${strideLabel(kDefaultStride)}');
    }
  }

  void _useStride(double meters, String message) {
    setState(() => _strideMeters = meters);
    _snack(message);
    unawaited(_keepStride(meters));
  }

  Future<void> _keepStride(double meters) async {
    final store = _strideStore;
    if (store == null) return;
    try {
      if (meters == kDefaultStride) {
        await store.clear();
      } else {
        await store.write(meters);
      }
    } catch (_) {
      // Not saved: this stride lasts until the app closes
    }
  }

  // Counts steps until the user stops at the end of a stretch of known length
  void _startStrideWalk() {
    final walk = StrideWalk();
    setState(() {
      _strideWalk = walk;
      _settingStart = false;
      _scalePick = null;
    });
    walk.start(
      onChange: () {
        if (mounted && _strideWalk == walk) setState(() {});
      },
      onError: () {
        if (!mounted || _strideWalk != walk) return;
        setState(() => _strideWalk = null);
        _snack('Accelerometer not available on this device');
      },
    );
  }

  void _cancelStrideWalk() {
    _strideWalk?.stop();
    setState(() => _strideWalk = null);
  }

  Future<void> _finishStrideWalk() async {
    final walk = _strideWalk;
    if (walk == null) return;
    walk.stop();
    setState(() => _strideWalk = null);
    final walked = await askStrideWalk(context, walk.steps);
    if (walked == null || !mounted) return;
    final (:meters, :steps) = walked;
    if (steps < kMinStrideSteps) {
      _snack('Walk at least $kMinStrideSteps steps to set the stride');
      return;
    }
    final stride = strideFromWalk(meters, steps);
    if (stride == null) {
      _snack('${strideLabel(meters / steps)} per step is not a walking stride. '
          'Walk the stretch again.');
      return;
    }
    _useStride(stride,
        'Stride set to ${strideLabel(stride)}: $steps steps over ${meters.toStringAsFixed(1)} m');
  }

  void _toggleWalking() {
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
    final detector = StepDetector();
    _fresh.restart();
    setState(() {
      _sessionSteps = 0;
      _ignoredSteps = 0;
      _shaking = false;
      _tracking = true;
      _scalePick = null;
    });
    // Without a gyroscope, steps are counted from the accelerometer alone
    _gyroSub = gyroscopeEventStream(samplingPeriod: SensorInterval.gameInterval).listen(
      (e) => detector.addRotation(e.x, e.y, e.z, e.timestamp),
      onError: (_) {},
      cancelOnError: true,
    );
    _accelSub = accelerometerEventStream(samplingPeriod: SensorInterval.gameInterval).listen(
      (e) {
        if (detector.add(e.x, e.y, e.z, e.timestamp)) _advance(1);
        if (mounted && (detector.ignored != _ignoredSteps || detector.shaking != _shaking)) {
          setState(() {
            _ignoredSteps = detector.ignored;
            _shaking = detector.shaking;
          });
        }
      },
      onError: (_) {
        _stopWalking();
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Accelerometer not available on this device')),
        );
      },
      cancelOnError: true,
    );
  }

  void _stopWalking() {
    _accelSub?.cancel();
    _accelSub = null;
    _gyroSub?.cancel();
    _gyroSub = null;
    if (!mounted) {
      _tracking = false;
      return;
    }
    setState(() => _tracking = false);
    _updateSensors();
  }

  // Dead-reckoning step: move the estimated position by `steps` in the
  // calibrated heading direction, then record a signal point there if a new
  // reading has come in since the last point (see FreshReadings).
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

    final link = _fresh.take(DateTime.now());
    setState(() {
      _sessionSteps += steps;
      _currentPos = newPos;
      _path.add(newPos);
      if (link != null) {
        _points.add(SignalPoint.fromReadings(newPos.dx, newPos.dy, [link],
            time: DateTime.now(), geo: _geo.current));
        _pointPathIndex.add(_path.length - 1);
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

    final pick = _scalePick;
    if (pick != null) {
      _tapScale(pick, rel, widgetSize);
      return;
    }

    if (_settingStart) {
      setState(() {
        _currentPos = rel;
        _path
          ..clear()
          ..add(rel);
        // Dots from before stay on the map, but the path they were on is
        // gone. They now hang on the new start, so every index stays inside
        // the path: Undo still works and the survey can be saved and opened.
        _pointPathIndex.fillRange(0, _pointPathIndex.length, 0);
        _fixes
          ..clear()
          ..add(0);
        _firstPathPoint = _points.length;
        _settingStart = false;
      });
      return;
    }

    if (_tracking) _correctDrift(rel);
  }

  // A tap while walking marks where the user really is. The error built up
  // over the whole stretch since the last known position, so the correction
  // is spread back along it and the points on it move too
  // (see spreadDriftCorrection).
  void _correctDrift(Offset target) {
    final size = _imageSize;
    if (_path.isEmpty || size == null) return;
    final last = _path.length - 1;
    // Tapping again before walking on refines the same stretch
    final from = _fixes.lastWhere((i) => i < last, orElse: () => last);
    final aspect = size.height / size.width;
    final fix = spreadDriftCorrection(
      path: _path,
      points: _points,
      pointPathIndex: _pointPathIndex,
      from: from,
      target: target,
      aspect: aspect,
      firstPoint: _firstPathPoint,
    );
    var movedPoints = 0;
    for (var i = 0; i < _points.length; i++) {
      if (fix.points[i] != _points[i]) movedPoints++;
    }
    final shift = target - _path[last];
    final width = _floorWidthMeters;
    setState(() {
      _path
        ..clear()
        ..addAll(fix.path);
      _points
        ..clear()
        ..addAll(fix.points);
      _currentPos = fix.path.last;
      if (_fixes.isEmpty || _fixes.last != last) _fixes.add(last);
    });
    if (width == null) return;
    final metres = sqrt(pow(shift.dx * width, 2) + pow(shift.dy * width * aspect, 2));
    final steps = last - from;
    _snack(steps == 0
        ? 'Position moved ${metres.toStringAsFixed(1)} m'
        : 'Drift corrected by ${metres.toStringAsFixed(1)} m: '
            '${steps == 1 ? 'the last step' : 'the last $steps steps'} '
            'and $movedPoints dot${movedPoints == 1 ? '' : 's'} moved with it');
  }

  // Removes the last point together with the path walked since the point
  // before it (or since the start); the position steps back there, so a walk
  // continues from it
  void _removeLastPoint() {
    if (_points.isEmpty) return;
    setState(() {
      _points.removeLast();
      _pointPathIndex.removeLast();
      final keep = _pointPathIndex.isEmpty ? 1 : _pointPathIndex.last + 1;
      _path.removeRange(min(keep, _path.length), _path.length);
      if (_path.isNotEmpty) _currentPos = _path.last;
      // Corrections on the removed part go with it
      _fixes.removeWhere((i) => i >= _path.length);
      if (_fixes.isEmpty && _path.isNotEmpty) _fixes.add(_path.length - 1);
      _firstPathPoint = min(_firstPathPoint, _points.length);
    });
  }

  void _openSummary() => showSignalSummary(
        context,
        title: 'Wi-Fi Tracker',
        floorPlan: _imageBytes!,
        imageSize: _imageSize!,
        points: _points,
        apFilter: _shownAp,
        widthMeters: _floorWidthMeters,
        path: _path,
        showGrid: _showGrid,
        showHeatmap: _showHeatmap,
        measuredOnly: _measuredOnly,
      );

  // Grey when the point has no value on the chosen layer
  Color _dotColor(SignalPoint p) {
    final v = _metric.valueOf(p);
    return v == null ? kNotMeasuredColor : _metric.color(v);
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
              onPressed: () => setState(() {
                _points.clear();
                _pointPathIndex.clear();
                _path.clear();
                _fixes.clear();
                _firstPathPoint = 0;
                if (_currentPos != null) {
                  _path.add(_currentPos!);
                  _fixes.add(0);
                }
              }),
            ),
          ],
          SurveyMenuButton(
            onSave: _imageBytes == null ? null : _saveSurvey,
            onOpen: _openSurvey,
            onGuide: () => openGuide(context, GuideTopic.tracker),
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
                  color: _link != null ? rssiColor(_link!.rssi.toDouble()) : Colors.grey,
                  size: 18,
                ),
                const SizedBox(width: 8),
                // Signal on one line and the walk on its own line, each kept to
                // a single line, so the plan below never moves while walking
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _statusLine(_signalText()),
                      if (_imageBytes != null) _statusLine(_walkText()),
                    ],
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

          if (_scalePick != null)
            ScaleModeBar(
              text: _scalePick!.instruction,
              onCancel: () => setState(() => _scalePick = null),
              onDone: _scalePick!.complete && !_scalePick!.dragging ? _finishScale : null,
            ),

          if (_strideWalk != null)
            ScaleModeBar(
              icon: Icons.directions_walk,
              text: strideWalkInstruction(_strideWalk!.steps, shaking: _strideWalk!.detector.shaking),
              onCancel: _cancelStrideWalk,
              onDone: _strideWalk!.steps >= kMinStrideSteps ? _finishStrideWalk : null,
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

          // ── Legend + walk button (in one row so nothing overlaps) ─────
          if (_imageBytes != null)
            HeatmapLegend(
              metric: _metric,
              onMetricChanged: (m) => setState(() => _metric = m),
              trailing: FilledButton.icon(
                // The stride walk uses the step sensors until it ends
                onPressed: _strideWalk == null ? _toggleWalking : null,
                style: FilledButton.styleFrom(
                  backgroundColor: _tracking ? Colors.red : null,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                ),
                icon: Icon(_tracking ? Icons.stop : Icons.directions_walk),
                label: Text(_tracking ? 'Stop Walking' : 'Start Walking'),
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

  // One line of the status bar. Text too long for the width is shrunk rather
  // than wrapped, and the hidden "Ag" holds the line at full height while it
  // is, so the bar never changes height.
  Widget _statusLine(String text) {
    final style = TextStyle(fontSize: 13, color: Colors.grey.shade700);
    return SizedBox(
      width: double.infinity,
      child: Stack(
        children: [
          Opacity(opacity: 0, child: Text('Ag', style: style)),
          Positioned.fill(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(text, maxLines: 1, softWrap: false, style: style),
            ),
          ),
        ],
      ),
    );
  }

  String _signalText() {
    final link = _link;
    if (link == null) return 'No Wi-Fi signal detected';
    return 'RSSI: ${link.rssi} dBm${link.bssid == null ? '' : ' · AP …${shortBssid(link.bssid!)}'}';
  }

  String _walkText() {
    if (!_tracking) return 'Set up, then Start Walking';
    final distance = _sessionSteps * _strideMeters;
    final walked = '$_sessionSteps step${_sessionSteps == 1 ? '' : 's'} '
        '(${distance.toStringAsFixed(1)} m)';
    if (_shaking) return 'Moving too fast, steps paused · $walked';
    final ignored = _ignoredSteps == 0 ? '' : ' · $_ignoredSteps ignored (shaking)';
    return 'Walking: $walked$ignored';
  }

  // ── Indoor PDR setup controls: scale, start point, heading, stride ───────

  // While a stride walk counts steps, only its own bar takes input
  Widget _buildTrackingControls() => Container(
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
              onPressed: _strideWalk == null ? _setScale : null,
            ),
            ActionChip(
              avatar: Icon(_settingStart ? Icons.check_circle : Icons.pin_drop, size: 16),
              label: Text(_settingStart
                  ? 'Tap floor plan...'
                  : (_currentPos != null ? 'Start set' : 'Set Start')),
              onPressed: _strideWalk == null ? _toggleSetStart : null,
            ),
            ActionChip(
              avatar: const Icon(Icons.explore, size: 16),
              label: Text(_headingOffsetDeg != null ? 'Heading set' : 'Calibrate Heading'),
              onPressed: _strideWalk == null ? _calibrateHeading : null,
            ),
            ActionChip(
              avatar: const Icon(Icons.directions_walk, size: 16),
              label: Text(_strideWalk == null
                  ? 'Stride: ${strideLabel(_strideMeters)}'
                  : 'Stride: counting...'),
              onPressed: _strideWalk == null ? _setStride : null,
            ),
            GpsChip(geo: _geo),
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
            const SizedBox(height: 12),
            TextButton.icon(
              onPressed: _openSurvey,
              icon: const Icon(Icons.folder_open),
              label: const Text('Open saved survey'),
            ),
            TextButton.icon(
              onPressed: () => openGuide(context, GuideTopic.tracker),
              icon: const Icon(Icons.help_outline),
              label: const Text('How to use the Tracker'),
            ),
            const SizedBox(height: 80),
          ],
        ),
      );

  // ── Floor plan with heatmap overlay ──────────────────────────────────────

  Widget _buildMapView() {
    final aspect = _imageSize!.width / _imageSize!.height;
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
                    // Recorded signal points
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
                    // Walked path (PDR trail)
                    if (_path.length > 1)
                      Positioned.fill(
                        child: CustomPaint(painter: WalkPathPainter(_path)),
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
