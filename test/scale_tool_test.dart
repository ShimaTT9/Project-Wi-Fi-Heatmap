import 'dart:ui';
import 'package:flutter_test/flutter_test.dart';
import 'package:my_first_app/scale_tool.dart';

void main() {
  group('planWidthFromPoints', () {
    test('two points half the plan apart, 5 m apart, make it 10 m wide', () {
      expect(planWidthFromPoints(const Offset(0.25, 0.5), const Offset(0.75, 0.5), 5, 1),
          closeTo(10, 1e-9));
    });

    test('a step down a tall plan counts by its height', () {
      // The plan is twice as tall as wide, so half its height is one width
      expect(planWidthFromPoints(const Offset(0.5, 0.2), const Offset(0.5, 0.7), 5, 2),
          closeTo(5, 1e-9));
    });

    test('a diagonal uses the straight-line distance', () {
      // 0.3 across and 0.2 down a plan 2 widths tall: 0.3 and 0.4 widths, 0.5 apart
      expect(planWidthFromPoints(const Offset(0.1, 0.1), const Offset(0.4, 0.3), 4, 2),
          closeTo(8, 1e-9));
    });

    test('the order of the points does not matter', () {
      const a = Offset(0.2, 0.6), b = Offset(0.9, 0.1);
      expect(planWidthFromPoints(a, b, 7, 1.4), closeTo(planWidthFromPoints(b, a, 7, 1.4), 1e-9));
    });

    test('the same point twice is rejected', () {
      expect(() => planWidthFromPoints(const Offset(0.5, 0.5), const Offset(0.5, 0.5), 3, 1),
          throwsArgumentError);
    });
  });

  group('planWidthFromPixelScale', () {
    test('an 830 px plan at 1 px = 1 cm is 8.3 m wide', () {
      expect(planWidthFromPixelScale(830, 1), closeTo(8.3, 1e-9));
    });

    test('other pixel sizes scale the width', () {
      expect(planWidthFromPixelScale(1200, 0.5), closeTo(6, 1e-9));
      expect(planWidthFromPixelScale(400, 2.5), closeTo(10, 1e-9));
    });
  });

  group('TwoPointScale', () {
    // 0.01 of the width is 4 px and 0.01 of the height is 6 px
    const size = Size(400, 600);

    test('the first tap places A, the second places B', () {
      final pick = TwoPointScale();
      expect(pick.place(const Offset(0.1, 0.1), size), isTrue);
      expect(pick.complete, isFalse);
      expect(pick.place(const Offset(0.6, 0.1), size), isTrue);
      expect(pick.complete, isTrue);
      expect(pick.a, const Offset(0.1, 0.1));
      expect(pick.b, const Offset(0.6, 0.1));
      expect(pick.farEnough, isTrue);
    });

    test('a second point too close to the first is not placed', () {
      final pick = TwoPointScale()..place(const Offset(0.5, 0.5), size);
      // 0.05 of 400 px is 20 px, under the 40 px minimum
      expect(pick.place(const Offset(0.55, 0.5), size), isFalse);
      expect(pick.complete, isFalse);
      expect(pick.b, isNull);
    });

    test('once both ends are placed, taps do nothing', () {
      final pick = TwoPointScale()
        ..place(const Offset(0.1, 0.1), size)
        ..place(const Offset(0.9, 0.9), size)
        ..place(const Offset(0.3, 0.4), size);
      expect(pick.a, const Offset(0.1, 0.1));
      expect(pick.b, const Offset(0.9, 0.9));
    });

    test('with no ends yet, a long press places A and drags it', () {
      final pick = TwoPointScale()..startDrag(const Offset(0.2, 0.2), size);
      expect(pick.draggedEnd, const Offset(0.2, 0.2));
      pick.drag(const Offset(0.25, 0.3));
      expect(pick.a, const Offset(0.25, 0.3));
      expect(pick.instruction, 'Drag to the exact spot, then lift your finger');
      pick.endDrag();
      expect(pick.dragging, isFalse);
      expect(pick.instruction, 'Now tap the other end');
    });

    test('a long press on an end grabs it without moving it', () {
      final pick = TwoPointScale()..place(const Offset(0.5, 0.5), size);
      // 8 px right of A: within reach, so A keeps its distance from the finger
      pick.startDrag(const Offset(0.52, 0.5), size);
      expect(pick.a, const Offset(0.5, 0.5));
      expect(pick.complete, isFalse);
      pick.drag(const Offset(0.62, 0.5));
      expect(pick.a!.dx, closeTo(0.6, 1e-9));
    });

    test('a long press away from A places B there', () {
      final pick = TwoPointScale()
        ..place(const Offset(0.1, 0.1), size)
        ..startDrag(const Offset(0.8, 0.3), size);
      expect(pick.b, const Offset(0.8, 0.3));
      expect(pick.draggedEnd, pick.b);
    });

    test('with both ends placed, a long press moves the nearer end to the finger', () {
      final pick = TwoPointScale()
        ..place(const Offset(0.1, 0.1), size)
        ..place(const Offset(0.9, 0.9), size)
        ..startDrag(const Offset(0.7, 0.6), size);
      expect(pick.b, const Offset(0.7, 0.6));
      expect(pick.a, const Offset(0.1, 0.1));
    });

    test('dragging stays on the plan', () {
      final pick = TwoPointScale()
        ..place(const Offset(0.02, 0.5), size)
        ..startDrag(const Offset(0.03, 0.5), size)
        ..drag(const Offset(0.0, 0.5));
      expect(pick.a, const Offset(0.0, 0.5));
    });

    test('ends dragged too close together are not far enough to measure', () {
      final pick = TwoPointScale()
        ..place(const Offset(0.1, 0.5), size)
        ..place(const Offset(0.5, 0.5), size)
        ..startDrag(const Offset(0.5, 0.5), size)
        ..drag(const Offset(0.15, 0.5))
        ..endDrag();
      expect(pick.complete, isTrue);
      expect(pick.farEnough, isFalse);
    });
  });
}
