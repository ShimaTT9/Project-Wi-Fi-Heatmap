import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:my_first_app/heatmap.dart';
import 'package:my_first_app/map_report.dart';

void main() {
  group('summarizeSignal', () {
    test('returns null with no points', () {
      expect(summarizeSignal(const [], 1), isNull);
    });

    test('min / max / average of measured points', () {
      final s = summarizeSignal(const [
        SignalPoint(0.1, 0.1, -40),
        SignalPoint(0.5, 0.5, -60),
        SignalPoint(0.9, 0.9, -80),
      ], 1)!;
      expect(s.count, 3);
      expect(s.average, -60);
      expect(s.strongest, -40);
      expect(s.weakest, -80);
      expect(s.coverage.reduce((a, b) => a + b), closeTo(1, 1e-9));
    });

    test('uniform strong signal is 100% Excellent', () {
      final s = summarizeSignal(const [SignalPoint(0.5, 0.5, -40)], 1)!;
      expect(s.coverage, [1.0, 0.0, 0.0, 0.0]);
    });

    test('uniform weak signal is 100% dead zone', () {
      final s = summarizeSignal(const [
        SignalPoint(0.2, 0.2, -85),
        SignalPoint(0.8, 0.8, -88),
      ], 0.5)!;
      expect(s.coverage.last, 1.0);
    });

    test('floor area needs the scale', () {
      const points = [SignalPoint(0.5, 0.5, -40)];
      expect(summarizeSignal(points, 0.5)!.floorAreaM2, isNull);
      final s = summarizeSignal(points, 0.5, widthMeters: 20)!;
      expect(s.floorAreaM2, 200);
      expect(s.bandAreaM2(0), 200);
    });
  });

  test('quality bands keep the Mapper thresholds', () {
    expect(rssiQuality(-55), 'Excellent');
    expect(rssiQuality(-55.5), 'Good');
    expect(rssiQuality(-65), 'Good');
    expect(rssiQuality(-75), 'Fair');
    expect(rssiQuality(-75.5), 'Dead zone');
    expect([for (var i = 0; i < 4; i++) qualityBandRange(i)],
        ['≥ -55 dBm', '-65 to -56 dBm', '-75 to -66 dBm', '< -75 dBm']);
  });

  test('grid cell label matches the on-screen probe', () {
    expect(gridCellLabel(const Offset(0.15, 0.25), 1), 'B3');
    expect(gridPositionLabel(const Offset(0.15, 0.25), const Size(400, 400), null), 'Cell B3');
    expect(gridCellLabel(const Offset(1, 1), 0.5), 'J6');
  });

  group('signalCsv', () {
    final t = DateTime(2026, 9, 28, 14, 5, 9);

    test('metres when scale is set', () {
      final csv = signalCsv([SignalPoint(0.25, 0.5, -61.4, t)], 0.5, widthMeters: 20);
      expect(csv.split('\n'), [
        'no,x_m,y_m,rssi_dbm,quality,time',
        '1,5.00,5.00,-61,Good,2026-09-28 14:05:09',
        '',
      ]);
    });

    test('grid cells without scale', () {
      final csv = signalCsv(const [SignalPoint(0.15, 0.25, -80)], 1);
      expect(csv.split('\n'), [
        'no,cell,x_pct,y_pct,rssi_dbm,quality,time',
        '1,B3,15.0,25.0,-80,Dead zone,',
        '',
      ]);
    });
  });

  testWidgets('renderMapReport produces a PNG at the report width', (tester) async {
    await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawRect(
        const Rect.fromLTWH(0, 0, 200, 100),
        Paint()..color = Colors.blueGrey,
      );
      final plan = await recorder.endRecording().toImage(200, 100);
      final planPng = (await plan.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();

      final png = await renderMapReport(
        floorPlan: planPng,
        points: const [SignalPoint(0.2, 0.3, -45), SignalPoint(0.8, 0.7, -82)],
        title: 'Wi-Fi Mapper',
        widthMeters: 20,
        path: const [Offset(0.2, 0.3), Offset(0.8, 0.7)],
        pixelRatio: 2,
      );

      expect(png.sublist(0, 4), [0x89, 0x50, 0x4E, 0x47]); // PNG signature
      final decoded = (await (await ui.instantiateImageCodec(png)).getNextFrame()).image;
      expect(decoded.width, 960);
      // Map alone is 224 logical px tall (×2); header, legend and summary add more
      expect(decoded.height, greaterThan(2 * 224 + 2 * 150));
    });
  });
}
