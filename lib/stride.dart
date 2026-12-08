import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sensors_plus/sensors_plus.dart';
import 'scale_tool.dart' show askNumber;
import 'step_detector.dart';

// Stride: how far the Tracker moves the position for each step. It is 0.75 m
// until the user sets their own, either by walking a stretch of known length
// (stride = distance ÷ steps counted) or by typing it in. It belongs to the
// person walking, so it is kept on the phone rather than in a survey.

const kDefaultStride = 0.75;

// Outside this range it is not a walking stride: most likely steps were
// missed or added, or the distance was typed wrong
const kMinStride = 0.3;
const kMaxStride = 1.2;

// Over fewer steps, one step more or less changes the stride too much
const kMinStrideSteps = 6;

bool isWalkingStride(double meters) => meters >= kMinStride && meters <= kMaxStride;

String strideLabel(double meters) => '${meters.toStringAsFixed(2)} m';

/// The stride from a calibration walk of [meters] in [steps] counted steps;
/// null when the walk is too short to tell or the result is not a walking
/// stride.
double? strideFromWalk(double meters, int steps) {
  if (steps < kMinStrideSteps || meters <= 0) return null;
  final stride = meters / steps;
  return isWalkingStride(stride) ? stride : null;
}

/// What the bar above the plan says during a calibration walk
String strideWalkInstruction(int steps, {required bool shaking}) {
  final counted = '$steps step${steps == 1 ? '' : 's'}';
  if (shaking) return 'Moving too fast, steps paused · $counted';
  if (steps < kMinStrideSteps) return 'Walk a straight stretch you can measure · $counted';
  // Short, so it stays on one line beside the Done button
  return 'Stop, then tap Done · $counted';
}

/// Keeps the stride on this phone in a small text file, so it lasts between
/// launches. No file means the default.
class StrideStore {
  final File file;
  const StrideStore(this.file);

  static Future<StrideStore> open() async =>
      StrideStore(File('${(await getApplicationSupportDirectory()).path}/stride'));

  /// The saved stride; null if none is saved or the file does not hold one
  Future<double?> read() async {
    if (!await file.exists()) return null;
    final meters = double.tryParse((await file.readAsString()).trim());
    return meters != null && isWalkingStride(meters) ? meters : null;
  }

  Future<void> write(double meters) async {
    await file.create(recursive: true);
    await file.writeAsString('$meters');
  }

  /// Back to the default
  Future<void> clear() async {
    if (await file.exists()) await file.delete();
  }
}

/// Counts the steps of a calibration walk with the same detector the Tracker
/// walks with, so the stride also makes up for steps the detector tends to
/// miss or add.
class StrideWalk {
  final StepDetector detector = StepDetector();
  int steps = 0;
  StreamSubscription<AccelerometerEvent>? _accel;
  StreamSubscription<GyroscopeEvent>? _gyro;

  /// Starts counting. [onChange] runs after each step, and when steps pause
  /// or resume because the phone moves too fast; [onError] if the phone has
  /// no accelerometer. The streams are the phone's sensors unless given.
  void start({
    required void Function() onChange,
    required void Function() onError,
    Stream<AccelerometerEvent>? accelerometer,
    Stream<GyroscopeEvent>? gyroscope,
  }) {
    // Without a gyroscope, steps are counted from the accelerometer alone
    _gyro = (gyroscope ?? gyroscopeEventStream(samplingPeriod: SensorInterval.gameInterval))
        .listen(
      (e) => detector.addRotation(e.x, e.y, e.z, e.timestamp),
      onError: (_) {},
      cancelOnError: true,
    );
    var shaking = false;
    _accel =
        (accelerometer ?? accelerometerEventStream(samplingPeriod: SensorInterval.gameInterval))
            .listen(
      (e) {
        final step = detector.add(e.x, e.y, e.z, e.timestamp);
        if (step) steps++;
        if (step || detector.shaking != shaking) {
          shaking = detector.shaking;
          onChange();
        }
      },
      onError: (_) {
        stop();
        onError();
      },
      cancelOnError: true,
    );
  }

  void stop() {
    _accel?.cancel();
    _gyro?.cancel();
    _accel = null;
    _gyro = null;
  }
}

enum StrideMethod { walk, type, reset }

// Lets the user choose how to set the stride; null if cancelled
Future<StrideMethod?> askStrideMethod(BuildContext context, double current) {
  final isDefault = current == kDefaultStride;
  return showDialog<StrideMethod>(
    context: context,
    builder: (ctx) => SimpleDialog(
      title: const Text('Set Stride Length'),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
          child: Text(
            'Now: ${strideLabel(current)} per step${isDefault ? ' (default)' : ''}',
            style: TextStyle(color: Colors.grey.shade600),
          ),
        ),
        ListTile(
          leading: const Icon(Icons.directions_walk),
          title: const Text('Walk a known distance'),
          subtitle: const Text('Walk a straight stretch you know the length of, such as 10 m of '
              'corridor. The app counts your steps.'),
          onTap: () => Navigator.pop(ctx, StrideMethod.walk),
        ),
        ListTile(
          leading: const Icon(Icons.edit),
          title: const Text('Enter your stride'),
          subtitle: const Text('Type the length of one step'),
          onTap: () => Navigator.pop(ctx, StrideMethod.type),
        ),
        if (!isDefault)
          ListTile(
            leading: const Icon(Icons.restart_alt),
            title: Text('Use the default ${strideLabel(kDefaultStride)}'),
            onTap: () => Navigator.pop(ctx, StrideMethod.reset),
          ),
      ],
    ),
  );
}

// Asks for the length of one step; null if cancelled or not a number
Future<double?> askStrideMeters(BuildContext context, double current) => askNumber(
      context,
      title: 'Stride Length',
      label: 'One step (meters)',
      hint: 'e.g. 0.7',
      current: current.toStringAsFixed(2),
      helper: 'Between ${strideLabel(kMinStride)} and ${strideLabel(kMaxStride)}',
    );

/// Asks how far the calibration walk went, and how many steps it took: the
/// steps start at the count, and the user can change them if their own count
/// differs (a step is sometimes added as they stop). Null if cancelled, or if
/// either value is not a number above zero.
Future<({double meters, int steps})?> askStrideWalk(BuildContext context, int counted) async {
  final meters = TextEditingController();
  final steps = TextEditingController(text: '$counted');
  final result = await showDialog<({double meters, int steps})>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Distance Walked'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: meters,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            autofocus: true,
            decoration: const InputDecoration(labelText: 'Real distance (meters)', hintText: 'e.g. 10'),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: steps,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              labelText: 'Steps',
              helperText: 'The app counted $counted. Change it if you counted differently.',
              helperMaxLines: 2,
            ),
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        FilledButton(
          onPressed: () {
            final m = double.tryParse(meters.text.trim());
            final n = int.tryParse(steps.text.trim());
            Navigator.pop(ctx, m == null || n == null ? null : (meters: m, steps: n));
          },
          child: const Text('Save'),
        ),
      ],
    ),
  );
  if (result == null || result.meters <= 0 || result.steps <= 0) return null;
  return result;
}
