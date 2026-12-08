import 'package:flutter_test/flutter_test.dart';
import 'package:my_first_app/drift_correction.dart';
import 'package:my_first_app/signal_point.dart';

void expectAt(Offset actual, double x, double y) {
  expect(actual.dx, closeTo(x, 1e-9));
  expect(actual.dy, closeTo(y, 1e-9));
}

void main() {
  // Five vertices 0.1 apart along y = 0.5
  const line = [
    Offset(0.0, 0.5),
    Offset(0.1, 0.5),
    Offset(0.2, 0.5),
    Offset(0.3, 0.5),
    Offset(0.4, 0.5),
  ];

  group('spreadDriftCorrection', () {
    test('the end moves to the tap, the start stays, and between moves in proportion', () {
      final fix = spreadDriftCorrection(
        path: line,
        points: const [],
        pointPathIndex: const [],
        from: 0,
        target: const Offset(0.4, 0.7),
      );
      expectAt(fix.path[0], 0.0, 0.5);
      expectAt(fix.path[1], 0.1, 0.55);
      expectAt(fix.path[2], 0.2, 0.6);
      expectAt(fix.path[3], 0.3, 0.65);
      expectAt(fix.path[4], 0.4, 0.7);
    });

    test('the path before the last known position does not move', () {
      final fix = spreadDriftCorrection(
        path: line,
        points: const [],
        pointPathIndex: const [],
        from: 2,
        target: const Offset(0.4, 0.3),
      );
      expectAt(fix.path[1], 0.1, 0.5);
      expectAt(fix.path[2], 0.2, 0.5);
      expectAt(fix.path[3], 0.3, 0.4);
      expectAt(fix.path[4], 0.4, 0.3);
    });

    test('the share follows the distance walked, not the number of vertices', () {
      const path = [Offset(0, 0), Offset(0.1, 0), Offset(0.4, 0)];
      final fix = spreadDriftCorrection(
        path: path,
        points: const [],
        pointPathIndex: const [],
        from: 0,
        target: const Offset(0.4, 0.1),
      );
      expectAt(fix.path[1], 0.1, 0.025); // 0.1 of 0.4 walked
    });

    test('distances use the plan proportions', () {
      // Up 0.1 of the height, then right 0.1 of the width
      const path = [Offset(0, 0), Offset(0, 0.1), Offset(0.1, 0.1)];
      // On a plan twice as tall as wide the first leg is twice as long
      final fix = spreadDriftCorrection(
        path: path,
        points: const [],
        pointPathIndex: const [],
        from: 0,
        target: const Offset(0.1, 0.4),
        aspect: 2,
      );
      expectAt(fix.path[1], 0, 0.1 + 0.3 * 2 / 3);
    });

    test('points on the stretch move with their vertex and keep their reading', () {
      final t = DateTime(2026, 12, 9, 10);
      final before = SignalPoint(0.1, 0.5, -60, time: t, bssid: 'aa', linkMbps: 433);
      final on = SignalPoint(0.3, 0.5, -70, time: t, bssid: 'bb', linkMbps: 144, readings: 3);
      final fix = spreadDriftCorrection(
        path: line,
        points: [before, on],
        pointPathIndex: const [1, 3],
        from: 2,
        target: const Offset(0.4, 0.3),
      );
      expect(fix.points[0], before);
      final moved = fix.points[1];
      expect(moved.x, closeTo(0.3, 1e-9));
      expect(moved.y, closeTo(0.4, 1e-9));
      expect(moved.rssi, -70);
      expect(moved.time, t);
      expect(moved.bssid, 'bb');
      expect(moved.linkMbps, 144);
      expect(moved.readings, 3);
    });

    test('points recorded before the path was restarted stay where they are', () {
      const old = SignalPoint(0.3, 0.5, -60);
      const now = SignalPoint(0.3, 0.5, -65);
      final fix = spreadDriftCorrection(
        path: line,
        points: const [old, now],
        pointPathIndex: const [3, 3],
        from: 0,
        target: const Offset(0.4, 0.7),
        firstPoint: 1,
      );
      expect(fix.points[0], old);
      expect(fix.points[1].y, closeTo(0.65, 1e-9));
    });

    test('with nothing walked since the last known position only the end moves', () {
      const atEnd = SignalPoint(0.4, 0.5, -60);
      final fix = spreadDriftCorrection(
        path: line,
        points: const [atEnd],
        pointPathIndex: const [4],
        from: 4,
        target: const Offset(0.5, 0.5),
      );
      for (var k = 0; k < 4; k++) {
        expect(fix.path[k], line[k]);
      }
      expectAt(fix.path[4], 0.5, 0.5);
      expect(fix.points[0].x, closeTo(0.5, 1e-9));
    });

    test('positions stay on the plan', () {
      const path = [Offset(0.5, 0.5), Offset(0.5, 0.95), Offset(0.5, 0.6)];
      final fix = spreadDriftCorrection(
        path: path,
        points: const [],
        pointPathIndex: const [],
        from: 0,
        target: const Offset(0.5, 0.9),
      );
      expect(fix.path[1].dy, 1.0);
    });

    test('steps held at the edge of the plan share the correction by steps', () {
      const path = [Offset(1, 0.5), Offset(1, 0.5), Offset(1, 0.5)];
      final fix = spreadDriftCorrection(
        path: path,
        points: const [],
        pointPathIndex: const [],
        from: 0,
        target: const Offset(0.9, 0.5),
      );
      expectAt(fix.path[1], 0.95, 0.5);
      expectAt(fix.path[2], 0.9, 0.5);
    });

    test('an empty path stays empty', () {
      const p = SignalPoint(0.2, 0.2, -50);
      final fix = spreadDriftCorrection(
        path: const [],
        points: const [p],
        pointPathIndex: const [0],
        from: 0,
        target: const Offset(0.5, 0.5),
      );
      expect(fix.path, isEmpty);
      expect(fix.points, [p]);
    });

    test('the input lists are not changed', () {
      final path = List.of(line);
      final points = [const SignalPoint(0.3, 0.5, -60)];
      spreadDriftCorrection(
        path: path,
        points: points,
        pointPathIndex: const [3],
        from: 0,
        target: const Offset(0.4, 0.7),
      );
      expect(path, line);
      expect(points.single.y, 0.5);
    });
  });
}
