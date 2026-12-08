import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:my_first_app/stride.dart';
import 'package:sensors_plus/sensors_plus.dart';

// A walk at 2 steps/s, as in step_detector_test: gravity plus a vertical
// bounce, sampled at 50 Hz
Iterable<AccelerometerEvent> walking({required double seconds, double from = 0}) sync* {
  final start = DateTime(2026);
  for (var i = (from * 50).round(); i < ((from + seconds) * 50).round(); i++) {
    yield AccelerometerEvent(
        0, 0, 9.81 + 2 * sin(2 * pi * 2 * i / 50), start.add(Duration(milliseconds: i * 20)));
  }
}

void main() {
  group('strideFromWalk', () {
    test('divides the distance by the steps counted', () {
      expect(strideFromWalk(10, 14), closeTo(0.714, 0.001));
    });

    test('a walk of too few steps says too little', () {
      expect(strideFromWalk(3.75, kMinStrideSteps - 1), isNull);
      expect(strideFromWalk(4.5, kMinStrideSteps), closeTo(0.75, 1e-9));
    });

    test('a stride no one walks with is refused', () {
      expect(strideFromWalk(10, 6), isNull); // 1.67 m: steps were missed
      expect(strideFromWalk(2, 10), isNull); // 0.2 m: steps were added, or the distance is wrong
      expect(strideFromWalk(0, 10), isNull);
    });

    test('the limits themselves are walking strides', () {
      expect(isWalkingStride(kMinStride), isTrue);
      expect(isWalkingStride(kMaxStride), isTrue);
      expect(isWalkingStride(kDefaultStride), isTrue);
      expect(isWalkingStride(0.29), isFalse);
      expect(isWalkingStride(1.21), isFalse);
    });
  });

  test('strideLabel shows centimetres', () {
    expect(strideLabel(0.75), '0.75 m');
    expect(strideLabel(0.714285), '0.71 m');
  });

  test('the walk bar counts the steps and offers Done once there are enough', () {
    expect(strideWalkInstruction(0, shaking: false), endsWith('· 0 steps'));
    expect(strideWalkInstruction(1, shaking: false), endsWith('· 1 step'));
    expect(strideWalkInstruction(kMinStrideSteps - 1, shaking: false), isNot(contains('Done')));
    expect(strideWalkInstruction(kMinStrideSteps, shaking: false), contains('tap Done'));
    expect(strideWalkInstruction(8, shaking: true), startsWith('Moving too fast, steps paused'));
  });

  group('StrideStore', () {
    late Directory temp;
    setUp(() => temp = Directory.systemTemp.createTempSync('stride_test'));
    tearDown(() => temp.deleteSync(recursive: true));

    test('nothing saved reads as null, so the default is used', () async {
      // The folder does not exist yet, as on a first launch
      expect(await StrideStore(File('${temp.path}/support/stride')).read(), isNull);
    });

    test('a saved stride is read back after a restart', () async {
      final file = File('${temp.path}/support/stride');
      await StrideStore(file).write(0.68);
      expect(await StrideStore(file).read(), 0.68);
    });

    test('clear goes back to the default', () async {
      final store = StrideStore(File('${temp.path}/stride'));
      await store.write(0.68);
      await store.clear();
      expect(await store.read(), isNull);
      await store.clear(); // again: no error
    });

    test('a file that does not hold a walking stride is ignored', () async {
      final file = File('${temp.path}/stride');
      for (final text in ['', 'abc', '5', '-0.7']) {
        await file.writeAsString(text);
        expect(await StrideStore(file).read(), isNull, reason: text);
      }
    });
  });

  group('StrideWalk', () {
    late StreamController<AccelerometerEvent> accel;
    late StreamController<GyroscopeEvent> gyro;
    setUp(() {
      // Broadcast: events sent after the walk stops listening are dropped
      accel = StreamController.broadcast(sync: true);
      gyro = StreamController.broadcast(sync: true);
    });

    StrideWalk startWalk({void Function()? onChange, void Function()? onError}) => StrideWalk()
      ..start(
        onChange: onChange ?? () {},
        onError: onError ?? () => fail('the sensor did not fail'),
        accelerometer: accel.stream,
        gyroscope: gyro.stream,
      );

    test('counts the steps of a walk and reports each one', () {
      var changes = 0;
      final walk = startWalk(onChange: () => changes++);
      walking(seconds: 5).forEach(accel.add);
      expect(walk.steps, inInclusiveRange(8, 10));
      expect(changes, walk.steps);
      walk.stop();
    });

    test('steps after Done or Cancel do not count', () {
      final walk = startWalk();
      walking(seconds: 5).forEach(accel.add);
      final counted = walk.steps;
      walk.stop();
      walking(seconds: 5, from: 5).forEach(accel.add);
      expect(walk.steps, counted);
    });

    test('a phone without an accelerometer ends the walk', () {
      var failed = false;
      final walk = startWalk(onError: () => failed = true);
      accel.addError(StateError('no accelerometer'));
      expect(failed, isTrue);
      expect(accel.hasListener, isFalse);
      expect(gyro.hasListener, isFalse);
      walk.stop(); // again: no error
    });
  });

  group('askStrideWalk', () {
    // Opens the dialog with [counted] steps and keeps what it returns
    Future<List<({double meters, int steps})?>> open(WidgetTester tester, int counted) async {
      final results = <({double meters, int steps})?>[];
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => results.add(await askStrideWalk(context, counted)),
            child: const Text('open'),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      return results;
    }

    testWidgets('the steps start at the count and can be changed', (tester) async {
      final results = await open(tester, 7);
      expect(find.text('7'), findsOneWidget);
      await tester.enterText(find.widgetWithText(TextField, 'Real distance (meters)'), '4');
      await tester.enterText(find.widgetWithText(TextField, 'Steps'), '6');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(results.single, (meters: 4.0, steps: 6));
    });

    testWidgets('the count is kept when the user leaves it', (tester) async {
      final results = await open(tester, 8);
      await tester.enterText(find.widgetWithText(TextField, 'Real distance (meters)'), '5.5');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(results.single, (meters: 5.5, steps: 8));
    });

    testWidgets('cancel, no distance or zero steps give nothing', (tester) async {
      for (final (distance, steps, button) in [('4', '6', 'Cancel'), ('', '6', 'Save'), ('4', '0', 'Save')]) {
        final results = await open(tester, 6);
        await tester.enterText(find.widgetWithText(TextField, 'Real distance (meters)'), distance);
        await tester.enterText(find.widgetWithText(TextField, 'Steps'), steps);
        await tester.tap(find.text(button));
        await tester.pumpAndSettle();
        expect(results.single, isNull, reason: '$distance m, $steps steps, $button');
      }
    });
  });
}
