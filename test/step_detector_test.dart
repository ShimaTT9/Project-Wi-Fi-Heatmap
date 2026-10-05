import 'dart:math';
import 'package:flutter_test/flutter_test.dart';
import 'package:my_first_app/step_detector.dart';

// Feeds a vertical acceleration of gravity + amplitude·sin(2π·f·t) sampled at
// 50 Hz (sensors_plus gameInterval) and returns the number of steps counted.
int countSteps({required double hz, required double amplitude, double seconds = 10}) {
  final detector = StepDetector();
  final start = DateTime(2026);
  var steps = 0;
  for (var i = 0; i < seconds * 50; i++) {
    final t = i / 50;
    final z = 9.81 + amplitude * sin(2 * pi * hz * t);
    if (detector.add(0, 0, z, start.add(Duration(milliseconds: i * 20)))) steps++;
  }
  return steps;
}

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
}
