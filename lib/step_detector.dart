import 'dart:math';

// Real-time step detection that fuses the accelerometer (m/s², gravity
// included) with the gyroscope (rad/s).
//
// Which way is up: the accelerometer points at gravity only while the phone
// is still, and the gyroscope drifts over time. A complementary filter uses
// both: the gyroscope turns the estimate as the phone turns, and the
// accelerometer slowly pulls it back to gravity. Without a gyroscope the
// estimate just follows the averaged accelerometer.
//
// Steps: each heel strike is a peak in the acceleration along that up axis,
// so moving the phone side to side or back and forth does not count.
//
// Shaking: while the phone rotates or accelerates faster than walking moves
// it, no steps count, until [shakeHold] after the last such reading.
//
// Stumbles: a second jolt soon after a step is the same footfall, not a new
// step. Once the walker has a steady pace, a peak that comes sooner than half
// the usual time between steps does not count.
class StepDetector {
  // How far (m/s²) the smoothed vertical acceleration must rise above gravity
  // to count a step, and how far it must fall back before the next one.
  final double threshold;
  final double reset;
  // Fastest plausible walking cadence is ~2.5 steps/s
  final Duration minInterval;
  // A phone held in front of a walker turns well under 1 rad/s, even round a
  // slow corner (90° in 2 s is 0.8 rad/s)
  final double maxRotation;
  // Walking moves a hand-held phone by a few m/s²; shaking it, by far more
  final double maxAcceleration;
  final Duration shakeHold;

  StepDetector({
    this.threshold = 0.9,
    this.reset = 0.2,
    this.minInterval = const Duration(milliseconds: 400),
    this.maxRotation = 1.5,
    this.maxAcceleration = 8,
    this.shakeHold = const Duration(seconds: 1),
  });

  // Unit vector pointing up, in phone coordinates
  double _ux = 0, _uy = 0, _uz = 0;
  double? _smooth; // acceleration along up, smoothed
  double? _gravity; // its slow average: gravity as this phone measures it
  bool _armed = true;
  DateTime? _lastStep;
  DateTime? _lastGyro;
  DateTime? _lastShake;
  DateTime? _now;
  // Time between the last few steps; cleared by a pause
  final List<Duration> _intervals = [];
  static const _pause = Duration(seconds: 2);

  // Peaks left out because the phone was shaking
  int ignored = 0;

  bool get shaking =>
      _lastShake != null && _now != null && _now!.difference(_lastShake!) < shakeHold;

  // How soon after a step the next one may come. The middle of the last three
  // intervals is the usual pace, so one missed or doubled step doesn't move it.
  Duration get _minGap {
    if (_intervals.length < 3) return minInterval;
    final usual = ([..._intervals]..sort())[1];
    final half = usual ~/ 2;
    return half > minInterval ? half : minInterval;
  }

  // Feeds one accelerometer sample; returns true when it completes a step
  bool add(double x, double y, double z, DateTime time) {
    _now = time;
    final m = sqrt(x * x + y * y + z * z);
    if (m == 0) return false;
    if (_gravity == null) {
      _setUp(x, y, z);
      _smooth = _gravity = m;
      return false;
    }
    _setUp(_ux + 0.02 * (x / m - _ux), _uy + 0.02 * (y / m - _uy), _uz + 0.02 * (z / m - _uz));

    final vertical = x * _ux + y * _uy + z * _uz;
    _smooth = _smooth! + 0.3 * (vertical - _smooth!);
    _gravity = _gravity! + 0.02 * (vertical - _gravity!);

    // Whatever is left after taking gravity away is the phone's own movement
    final lx = x - _gravity! * _ux, ly = y - _gravity! * _uy, lz = z - _gravity! * _uz;
    if (lx * lx + ly * ly + lz * lz > maxAcceleration * maxAcceleration) _lastShake = time;

    final d = _smooth! - _gravity!;
    if (!_armed) {
      if (d < reset) _armed = true;
      return false;
    }
    if (d > threshold) {
      // A peak that comes too soon is used up too, so it can't count late
      // once the gap has passed
      _armed = false;
      final last = _lastStep;
      final interval = last == null ? null : time.difference(last);
      if (interval != null && interval < _minGap) return false;
      if (shaking) {
        ignored++;
        return false;
      }
      if (interval != null) {
        if (interval > _pause) {
          _intervals.clear();
        } else {
          _intervals.add(interval);
          if (_intervals.length > 3) _intervals.removeAt(0);
        }
      }
      _lastStep = time;
      return true;
    }
    return false;
  }

  // Feeds one gyroscope sample
  void addRotation(double x, double y, double z, DateTime time) {
    final last = _lastGyro;
    _lastGyro = time;
    if (x * x + y * y + z * z > maxRotation * maxRotation) _lastShake = time;
    if (last == null || _gravity == null) return;
    final dt = min(time.difference(last).inMicroseconds / 1e6, 0.1);
    if (dt <= 0) return;
    // Seen from a phone turning by ω, a fixed direction turns the other way:
    // du/dt = u × ω
    _setUp(
      _ux + (_uy * z - _uz * y) * dt,
      _uy + (_uz * x - _ux * z) * dt,
      _uz + (_ux * y - _uy * x) * dt,
    );
  }

  void _setUp(double x, double y, double z) {
    final n = sqrt(x * x + y * y + z * z);
    if (n == 0) return;
    _ux = x / n;
    _uy = y / n;
    _uz = z / n;
  }
}
