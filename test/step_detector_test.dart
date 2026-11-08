import 'dart:math';
import 'package:flutter_test/flutter_test.dart';
import 'package:my_first_app/step_detector.dart';

// Feeds a vertical acceleration of gravity + amplitude·sin(2π·f·t) sampled at
// 50 Hz (sensors_plus gameInterval), with an optional sideways one along x
// and gyroscope signal in rad/s, and returns the steps counted and the peaks
// ignored as shaking.
({int steps, int ignored}) simulate({
  required double hz,
  required double amplitude,
  double sideways = 0,
  double seconds = 10,
  (double, double, double) Function(double t)? gyro,
}) {
  final detector = StepDetector();
  final start = DateTime(2026);
  var steps = 0;
  for (var i = 0; i < seconds * 50; i++) {
    final t = i / 50;
    final time = start.add(Duration(milliseconds: i * 20));
    if (gyro != null) {
      final (x, y, z) = gyro(t);
      detector.addRotation(x, y, z, time);
    }
    final x = sideways * sin(2 * pi * hz * t);
    final z = 9.81 + amplitude * sin(2 * pi * hz * t);
    if (detector.add(x, 0, z, time)) steps++;
  }
  return (steps: steps, ignored: detector.ignored);
}

int countSteps({required double hz, required double amplitude, double seconds = 10}) =>
    simulate(hz: hz, amplitude: amplitude, seconds: seconds).steps;

void main() {
  test('normal walking (2 steps/s) counts about one step per cycle', () {
    expect(countSteps(hz: 2, amplitude: 2), inInclusiveRange(18, 20));
  });

  test('gentle walking with phone held in hand is still detected', () {
    expect(countSteps(hz: 1.8, amplitude: 1.3), inInclusiveRange(16, 18));
  });

  test('standing still with hand tremor counts nothing', () {
    expect(countSteps(hz: 2, amplitude: 0.3), 0);
  });

  test('phone lying flat counts nothing', () {
    expect(countSteps(hz: 2, amplitude: 0), 0);
  });

  test('works in any orientation (gravity on the x axis)', () {
    final detector = StepDetector();
    final start = DateTime(2026);
    var steps = 0;
    for (var i = 0; i < 500; i++) {
      final x = 9.81 + 2 * sin(2 * pi * 2 * i / 50);
      if (detector.add(x, 0, 0, start.add(Duration(milliseconds: i * 20)))) steps++;
    }
    expect(steps, inInclusiveRange(18, 20));
  });

  group('sensor fusion (phone lying flat, gravity on z)', () {
    test('shaking with fast rotation counts nothing', () {
      // Twisting back and forth at up to 4 rad/s, around any axis
      for (final axis in [0, 1, 2]) {
        final r = simulate(hz: 2.5, amplitude: 3, gyro: (t) {
          final w = 4 * sin(2 * pi * 2.5 * t);
          return (axis == 0 ? w : 0, axis == 1 ? w : 0, axis == 2 ? w : 0);
        });
        expect(r.steps, 0, reason: 'axis $axis');
        expect(r.ignored, greaterThan(20), reason: 'axis $axis');
      }
    });

    test('shaking hard without rotation counts at most the first jolt', () {
      // Up and down at 12 m/s²: the first peak comes before it looks like
      // shaking, every later one is ignored
      final r = simulate(hz: 3, amplitude: 12);
      expect(r.steps, lessThanOrEqualTo(1));
      expect(r.ignored, greaterThan(20));
    });

    test('moving the phone side to side counts nothing', () {
      final r = simulate(hz: 2, amplitude: 0, sideways: 5);
      expect(r.steps, 0);
    });

    test('walking with the phone rocking gently still counts', () {
      final r = simulate(hz: 2, amplitude: 2, gyro: (t) => (0.6 * sin(2 * pi * 2 * t), 0, 0));
      expect(r.steps, inInclusiveRange(18, 20));
      expect(r.ignored, 0);
    });

    test('walking round a slow corner (90° in 2 s) still counts', () {
      final r = simulate(hz: 2, amplitude: 2, gyro: (t) => (0, 0, 0.8));
      expect(r.steps, inInclusiveRange(18, 20));
      expect(r.ignored, 0);
    });

    test('the gyroscope keeps track of up while the phone tilts', () {
      // Walking while tilting the phone from flat to upright (90° around x)
      // between 2 s and 4 s. Seen from the phone, up moves from z to y.
      int walk({required bool gyro}) {
        final detector = StepDetector();
        final start = DateTime(2026);
        var steps = 0;
        for (var i = 0; i < 500; i++) {
          final t = i / 50;
          final time = start.add(Duration(milliseconds: i * 20));
          final rate = t >= 2 && t < 4 ? pi / 4 : 0.0;
          final angle = (t.clamp(2, 4) - 2) * pi / 4;
          if (gyro) detector.addRotation(rate, 0, 0, time);
          final a = 9.81 + 2 * sin(2 * pi * 2 * t);
          if (detector.add(0, a * sin(angle), a * cos(angle), time)) steps++;
        }
        return steps;
      }

      final withGyro = walk(gyro: true);
      expect(withGyro, inInclusiveRange(18, 20));
      expect(withGyro, greaterThan(walk(gyro: false)));
    });

    test('a stumble right after a step does not count twice', () {
      // Slow survey walking, one step a second, with a sharp jolt 0.45 s
      // after the step at 5.25 s
      int walk({required bool stumble}) {
        final detector = StepDetector();
        final start = DateTime(2026);
        var steps = 0;
        for (var i = 0; i < 500; i++) {
          final t = i / 50;
          final jolt = stumble ? 4 * exp(-pow((t - 5.7) / 0.05, 2) / 2) : 0;
          final z = 9.81 + 2 * sin(2 * pi * t) + jolt;
          if (detector.add(0, 0, z, start.add(Duration(milliseconds: i * 20)))) steps++;
        }
        return steps;
      }

      expect(walk(stumble: false), inInclusiveRange(9, 10));
      expect(walk(stumble: true), walk(stumble: false));
    });

    test('speeding up from slow to normal walking still counts every step', () {
      // One step a second for 5 s, then 1.8 steps a second for 5 s
      final detector = StepDetector();
      final start = DateTime(2026);
      var steps = 0;
      for (var i = 0; i < 500; i++) {
        final t = i / 50;
        final phase = t < 5 ? t : 5 + 1.8 * (t - 5);
        final z = 9.81 + 2 * sin(2 * pi * phase);
        if (detector.add(0, 0, z, start.add(Duration(milliseconds: i * 20)))) steps++;
      }
      expect(steps, inInclusiveRange(13, 14));
    });

    test('steps count again 1 s after the shaking stops', () {
      // Shaking for 5 s, then walking for 5 s
      final r = simulate(
        hz: 2,
        amplitude: 2,
        gyro: (t) => (t < 5 ? 4 * sin(2 * pi * 2 * t) : 0, 0, 0),
      );
      expect(r.steps, inInclusiveRange(7, 9));
      expect(r.ignored, greaterThanOrEqualTo(8));
    });
  });
}
