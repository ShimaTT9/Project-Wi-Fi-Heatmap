import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/material.dart';

// Floor plan scale. The app stores the plan's real width in metres; it can be
// typed in directly or worked out from two points a known distance apart,
// such as the ends of a wall or a door.

// Real width of the plan when points [a] and [b] (relative 0–1 coordinates)
// are [meters] apart. [heightOverWidth] is the image's height ÷ width, because
// a relative step down the plan is longer than one across it when the plan is
// taller than it is wide.
double planWidthFromPoints(Offset a, Offset b, double meters, double heightOverWidth) {
  final dx = b.dx - a.dx;
  final dy = (b.dy - a.dy) * heightOverWidth;
  final span = sqrt(dx * dx + dy * dy); // in plan widths
  if (span == 0) throw ArgumentError('The two points are the same');
  return meters / span;
}

// Real width of a plan drawn to scale, where one image pixel is [cmPerPixel]
// centimetres
double planWidthFromPixelScale(double imageWidthPx, double cmPerPixel) =>
    imageWidthPx * cmPerPixel / 100;

// The two ends of a scale measurement. A tap places the next end roughly; a
// long press grabs an end, or places the next one, and drags it into place.
class TwoPointScale {
  // Closer than this on screen, a slip of the finger changes the scale a lot
  static const minGapPx = 40.0;
  // A long press this close to an end grabs it without moving it
  static const grabRadiusPx = 48.0;

  Offset? a;
  Offset? b;
  int? _dragging; // 0 = a, 1 = b
  Offset _grabOffset = Offset.zero; // from the finger to the end it holds
  Size _size = Size.zero; // the plan on screen, for distances in pixels

  bool get complete => b != null;
  bool get dragging => _dragging != null;
  Offset? get draggedEnd => switch (_dragging) { 0 => a, 1 => b, _ => null };

  // Whether the ends are far enough apart on screen to measure well
  bool get farEnough => complete && _gapPx(a!, b!) >= minGapPx;

  // Places the next end where the user tapped. Once both are placed, taps do
  // nothing: the ends move by dragging. Returns false, placing nothing, when
  // the second end would be too close to the first.
  bool place(Offset rel, Size size) {
    _size = size;
    if (complete) return true;
    final first = a;
    if (first == null) {
      a = rel;
      return true;
    }
    if (_gapPx(first, rel) < minGapPx) return false;
    b = rel;
    return true;
  }

  // A long press: grabs the end under the finger, places the next end, or
  // pulls the nearer end to the finger
  void startDrag(Offset rel, Size size) {
    _size = size;
    _grabOffset = Offset.zero;
    final first = a;
    if (first == null) {
      a = rel;
      _dragging = 0;
      return;
    }
    final second = b;
    if (second == null) {
      if (_gapPx(first, rel) <= grabRadiusPx) {
        _dragging = 0;
        _grabOffset = first - rel;
      } else {
        b = rel;
        _dragging = 1;
      }
      return;
    }
    final i = _gapPx(first, rel) <= _gapPx(second, rel) ? 0 : 1;
    final end = i == 0 ? first : second;
    _dragging = i;
    if (_gapPx(end, rel) <= grabRadiusPx) {
      _grabOffset = end - rel;
    } else {
      _move(i, rel);
    }
  }

  void drag(Offset rel) {
    final i = _dragging;
    if (i != null) _move(i, rel + _grabOffset);
  }

  void endDrag() => _dragging = null;

  String get instruction {
    if (dragging) return 'Drag to the exact spot, then lift your finger';
    if (a == null) return 'Tap one end of a distance you know, such as a wall';
    if (b == null) return 'Now tap the other end';
    return 'Hold and drag either end into place, then tap Done';
  }

  void _move(int i, Offset rel) {
    final p = Offset(rel.dx.clamp(0.0, 1.0), rel.dy.clamp(0.0, 1.0));
    if (i == 0) {
      a = p;
    } else {
      b = p;
    }
  }

  double _gapPx(Offset p, Offset q) =>
      Offset((p.dx - q.dx) * _size.width, (p.dy - q.dy) * _size.height).distance;
}

enum ScaleMethod { twoPoints, width, pixelScale }

// Lets the user choose how to set the scale; null if cancelled
Future<ScaleMethod?> askScaleMethod(BuildContext context, double? currentWidth) {
  return showDialog<ScaleMethod>(
    context: context,
    builder: (ctx) => SimpleDialog(
      title: const Text('Set Floor Plan Scale'),
      children: [
        if (currentWidth != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text(
              'Now: the plan is ${currentWidth.toStringAsFixed(1)} m wide',
              style: TextStyle(color: Colors.grey.shade600),
            ),
          ),
        ListTile(
          leading: const Icon(Icons.straighten),
          title: const Text('Measure a known distance'),
          subtitle: const Text('Mark both ends of something you know the length of, then enter it'),
          onTap: () => Navigator.pop(ctx, ScaleMethod.twoPoints),
        ),
        ListTile(
          leading: const Icon(Icons.swap_horiz),
          title: const Text("Enter the plan's width"),
          subtitle: const Text('Type the real width of the whole plan'),
          onTap: () => Navigator.pop(ctx, ScaleMethod.width),
        ),
        ListTile(
          leading: const Icon(Icons.photo_size_select_small),
          title: const Text('Plan drawn to scale'),
          subtitle: const Text('For a plan drawn with a fixed size per pixel, such as 1 px = 1 cm'),
          onTap: () => Navigator.pop(ctx, ScaleMethod.pixelScale),
        ),
      ],
    ),
  );
}

// Asks for the real distance between the two ends and returns the plan's
// width; null if the ends are too close together or the user cancels
Future<double?> askTwoPointWidth(
    BuildContext context, TwoPointScale pick, double heightOverWidth) async {
  if (!pick.farEnough) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
      content: Text('Move the ends further apart'),
      duration: Duration(seconds: 2),
    ));
    return null;
  }
  final meters = await askScaleDistanceMeters(context);
  if (meters == null) return null;
  return planWidthFromPoints(pick.a!, pick.b!, meters, heightOverWidth);
}

// Asks for the floor plan's real-world width, which turns the grid into metres.
// Returns null if cancelled or invalid.
Future<double?> askFloorWidthMeters(BuildContext context, double? current) => askNumber(
      context,
      title: 'Set Floor Plan Scale',
      label: 'Real-world width (meters)',
      hint: 'e.g. 20',
      current: current?.toStringAsFixed(1),
    );

// Asks for the real distance between the two marked ends
Future<double?> askScaleDistanceMeters(BuildContext context) => askNumber(
      context,
      title: 'Distance Between the Ends',
      label: 'Real distance (meters)',
      hint: 'e.g. 5',
    );

// Asks how many centimetres one image pixel stands for and returns the plan's
// width in metres; null if cancelled or invalid
Future<double?> askPixelScaleWidth(BuildContext context, double imageWidthPx) async {
  final cm = await askNumber(
    context,
    title: 'Plan Drawn to Scale',
    label: '1 pixel equals (cm)',
    hint: 'e.g. 1',
    current: '1',
    helper: 'The image is ${imageWidthPx.round()} px wide',
  );
  return cm == null ? null : planWidthFromPixelScale(imageWidthPx, cm);
}

// Asks for a number above zero; null if cancelled or invalid. The stride
// dialogs use it too.
Future<double?> askNumber(
  BuildContext context, {
  required String title,
  required String label,
  required String hint,
  String? current,
  String? helper,
}) async {
  final controller = TextEditingController(text: current ?? '');
  final result = await showDialog<double>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: controller,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        autofocus: true,
        decoration: InputDecoration(labelText: label, hintText: hint, helperText: helper),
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
  return result != null && result > 0 ? result : null;
}

// Instructions shown above the plan while the ends are being placed, or while
// the Tracker counts the steps of a stride walk
class ScaleModeBar extends StatelessWidget {
  final String text;
  final IconData icon;
  final VoidCallback onCancel;
  final VoidCallback? onDone; // shown once both ends are placed, or enough steps are counted
  const ScaleModeBar({
    super.key,
    required this.text,
    required this.onCancel,
    this.onDone,
    this.icon = Icons.straighten,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      color: Colors.deepOrange.shade50,
      padding: const EdgeInsets.fromLTRB(16, 4, 4, 4),
      child: Row(
        children: [
          Icon(icon, size: 18, color: Colors.deepOrange.shade700),
          const SizedBox(width: 8),
          Expanded(
            child: Text(text, style: TextStyle(fontSize: 13, color: Colors.deepOrange.shade900)),
          ),
          TextButton(onPressed: onCancel, child: const Text('Cancel')),
          if (onDone != null) FilledButton(onPressed: onDone, child: const Text('Done')),
        ],
      ),
    );
  }
}

const _ring = 10.0; // radius of an end's marker

// The measured line: a hollow ring at each end, so the spot under it stays
// visible, and a line between the rings
class ScaleLinePainter extends CustomPainter {
  final Offset? a; // relative 0–1 coords
  final Offset? b;
  const ScaleLinePainter(this.a, this.b);

  @override
  void paint(Canvas canvas, Size size) {
    final colour = Colors.deepOrange.shade700;
    final ends = [
      for (final p in [a, b])
        if (p != null) Offset(p.dx * size.width, p.dy * size.height),
    ];
    if (ends.length == 2) {
      final d = ends[1] - ends[0];
      if (d.distance > 2 * _ring) {
        final edge = d / d.distance * _ring;
        final from = ends[0] + edge;
        final to = ends[1] - edge;
        canvas.drawLine(from, to, Paint()..color = Colors.white..strokeWidth = 5);
        canvas.drawLine(from, to, Paint()..color = colour..strokeWidth = 3);
      }
    }
    for (final c in ends) {
      canvas.drawCircle(c, _ring, _stroke(Colors.white, 5));
      canvas.drawCircle(c, _ring, _stroke(colour, 2.5));
      canvas.drawCircle(c, 1.5, Paint()..color = colour);
    }
  }

  @override
  bool shouldRepaint(ScaleLinePainter old) => old.a != a || old.b != b;
}

Paint _stroke(Color colour, double width) => Paint()
  ..color = colour
  ..style = PaintingStyle.stroke
  ..strokeWidth = width;

// While an end is dragged: the plan under it, magnified, above the finger so
// the finger does not hide the spot. Goes in the plan's Stack.
class ScaleLoupe extends StatelessWidget {
  final Uint8List image; // the floor plan
  final Offset focus; // relative 0–1 coords of the dragged end
  final Size size; // the plan on screen

  const ScaleLoupe({super.key, required this.image, required this.focus, required this.size});

  static const _diameter = 120.0;
  static const _zoom = 3.0;
  static const _lift = 40.0; // gap between the finger and the loupe

  @override
  Widget build(BuildContext context) {
    final px = Offset(focus.dx * size.width, focus.dy * size.height);
    final left = (px.dx - _diameter / 2).clamp(0.0, max(0.0, size.width - _diameter)).toDouble();
    var top = px.dy - _lift - _diameter;
    if (top < 0) top = px.dy + _lift; // no room above: show it below
    top = top.clamp(0.0, max(0.0, size.height - _diameter)).toDouble();

    return Positioned.fill(
      child: IgnorePointer(
        child: Stack(
          children: [
            Positioned(
              left: left,
              top: top,
              width: _diameter,
              height: _diameter,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white,
                  border: Border.all(color: Colors.white, width: 3),
                  boxShadow: const [BoxShadow(color: Colors.black38, blurRadius: 6)],
                ),
                child: ClipOval(
                  child: Stack(
                    children: [
                      Positioned(
                        left: _diameter / 2 - px.dx * _zoom,
                        top: _diameter / 2 - px.dy * _zoom,
                        width: size.width * _zoom,
                        height: size.height * _zoom,
                        child: Image.memory(image, fit: BoxFit.fill, gaplessPlayback: true),
                      ),
                      const Positioned.fill(child: CustomPaint(painter: _CrosshairPainter())),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// Cross hairs that leave the centre clear, so the exact spot is visible
class _CrosshairPainter extends CustomPainter {
  const _CrosshairPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    const gap = 6.0;
    const arm = 22.0;
    for (final width in [4.0, 2.0]) {
      final paint = _stroke(width == 4 ? Colors.white : Colors.deepOrange.shade700, width);
      for (final dir in const [Offset(1, 0), Offset(-1, 0), Offset(0, 1), Offset(0, -1)]) {
        canvas.drawLine(c + dir * gap, c + dir * (gap + arm), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_CrosshairPainter old) => false;
}
