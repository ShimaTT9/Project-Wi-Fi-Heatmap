import 'dart:math';

// Real-time step detection from raw accelerometer samples (m/s², gravity
// included). Uses the magnitude so it works in any phone orientation:
// each heel strike shows up as a peak above the slowly-tracked gravity level.
class StepDetector {
  // How far (m/s²) the smoothed magnitude must rise above gravity to count a
  // step, and how far it must fall back before the next step can count.
  final double threshold;
  final double reset;
  // Fastest plausible walking cadence is ~3 steps/s
  final Duration minInterval;

  StepDetector({
    this.threshold = 0.9,
    this.reset = 0.2,
    this.minInterval = const Duration(milliseconds: 300),
  });

  double? _smooth;
  double? _gravity;
  bool _armed = true;
  DateTime? _lastStep;

  // Returns true when this sample completes a step
  bool add(double x, double y, double z, DateTime time) {
    final m = sqrt(x * x + y * y + z * z);
    _smooth = _smooth == null ? m : _smooth! + 0.3 * (m - _smooth!);
    _gravity = _gravity == null ? m : _gravity! + 0.02 * (m - _gravity!);
    final d = _smooth! - _gravity!;

    if (!_armed) {
      if (d < reset) _armed = true;
      return false;
    }
    if (d > threshold && (_lastStep == null || time.difference(_lastStep!) >= minInterval)) {
      _armed = false;
      _lastStep = time;
      return true;
    }
    return false;
  }
}
