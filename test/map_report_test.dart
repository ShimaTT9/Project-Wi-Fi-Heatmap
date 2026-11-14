import 'dart:math';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:my_first_app/access_points.dart';
import 'package:my_first_app/geotag.dart';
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

    test('network is the most common SSID; APs are distinct BSSIDs', () {
      final s = summarizeSignal(const [
        SignalPoint(0.1, 0.1, -50, ssid: 'PSU WiFi', bssid: 'aa:aa:aa:00:00:01'),
        SignalPoint(0.2, 0.2, -55, ssid: 'PSU WiFi', bssid: 'aa:aa:aa:00:00:02'),
        SignalPoint(0.3, 0.3, -60, ssid: 'PSU WiFi', bssid: 'aa:aa:aa:00:00:02'),
        SignalPoint(0.4, 0.4, -65, ssid: 'Guest', bssid: 'bb:bb:bb:00:00:01'),
        SignalPoint(0.5, 0.5, -70), // no AP details
      ], 1)!;
      expect(s.network, 'PSU WiFi');
      expect(s.apCount, 3);
    });

    test('points without AP details give no network', () {
      final s = summarizeSignal(const [SignalPoint(0.5, 0.5, -40)], 1)!;
      expect(s.network, isNull);
      expect(s.apCount, 0);
    });

    test('measured only: the floor beyond 3 m of every point is not measured', () {
      const points = [SignalPoint(0.5, 0.5, -40)];
      final s = summarizeSignal(points, 1, widthMeters: 10, measuredOnly: true)!;
      // A 3 m circle on a 10 m × 10 m floor: 28.3 of 100 m²
      expect(s.coverage[0], closeTo(0.283, 0.01));
      expect(s.notMeasured, closeTo(0.717, 0.01));
      expect(s.notMeasuredAreaM2, closeTo(71.7, 1));
      expect(s.coverage.reduce((a, b) => a + b) + s.notMeasured!, closeTo(1, 1e-9));
      // Off: the whole floor is estimated, as before
      final whole = summarizeSignal(points, 1, widthMeters: 10)!;
      expect(whole.notMeasured, isNull);
      expect(whole.notMeasuredAreaM2, isNull);
      expect(whole.coverage[0], 1.0);
    });

    test('measured only reaches 15% of the width until the scale is set', () {
      final s = summarizeSignal(const [SignalPoint(0.5, 0.5, -40)], 1, measuredOnly: true)!;
      expect(s.notMeasured, closeTo(1 - pi * 0.15 * 0.15, 0.01));
    });
  });

  test('reach: 3 m on the plan, or 15% of its width without the scale', () {
    expect(measuredReach(20), 0.15);
    expect(measuredReach(6), 0.5);
    expect(measuredReach(null), 0.15);
    expect(measuredReachLabel(20), '3 m');
    expect(measuredReachLabel(null), '15% of width');
    expect(notMeasuredRange(20), '> 3 m');
    // Distances in plan widths: the plan is half as tall as it is wide
    expect(
      nearestPointDistance(
          const [SignalPoint(0.1, 0.1, -50), SignalPoint(0.5, 0.5, -50)], 0.5, 0.9, 0.5),
      closeTo(0.2, 1e-9),
    );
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

    test('metres when scale is set, with the AP details', () {
      final csv = signalCsv([
        SignalPoint(
          0.25,
          0.5,
          -61.5,
          time: t,
          ssid: 'PSU WiFi (802.1x)',
          bssid: '94:64:24:c8:6a:20',
          frequencyMhz: 5180,
          linkMbps: 866,
          readings: 6,
          rssiMin: -64,
          rssiMax: -60,
        ),
      ], 0.5, widthMeters: 20);
      expect(csv.split('\n'), [
        'no,x_m,y_m,rssi_dbm,rssi_min,rssi_max,readings,quality,'
            'ssid,bssid,band_ghz,channel,link_mbps,time,lat,lon,gps_accuracy_m,gps_mock',
        '1,5.00,5.00,-61.5,-64,-60,6,Good,'
            'PSU WiFi (802.1x),94:64:24:c8:6a:20,5,36,866,2026-09-28 14:05:09,,,,',
        '',
      ]);
    });

    test('grid cells without scale; unknown values stay empty', () {
      final csv = signalCsv(const [SignalPoint(0.15, 0.25, -80)], 1);
      expect(csv.split('\n'), [
        'no,cell,x_pct,y_pct,rssi_dbm,rssi_min,rssi_max,readings,quality,'
            'ssid,bssid,band_ghz,channel,link_mbps,time,lat,lon,gps_accuracy_m,gps_mock',
        '1,B3,15.0,25.0,-80,,,1,Dead zone,,,,,,,,,,',
        '',
      ]);
    });

    test('each point carries the location it was measured at', () {
      final csv = signalCsv([
        SignalPoint(0.5, 0.5, -50,
            geo: GeoFix(latitude: 7.8936123, longitude: 98.3522494, accuracyM: 12.34, time: t)),
        SignalPoint(0.5, 0.5, -50,
            geo: GeoFix(latitude: -33.8688, longitude: 151.2093, accuracyM: 5, time: t, mocked: true)),
      ], 1);
      final rows = csv.split('\n');
      expect(rows[1], endsWith(',7.893612,98.352249,12.3,false'));
      expect(rows[2], endsWith(',-33.868800,151.209300,5.0,true'));
    });

    test('SSIDs with commas or quotes are quoted', () {
      final csv = signalCsv(const [
        SignalPoint(0.5, 0.5, -50, ssid: 'Cafe, 2nd floor'),
        SignalPoint(0.5, 0.5, -50, ssid: 'My "home"'),
      ], 1);
      final rows = csv.split('\n');
      expect(rows[1], contains(',"Cafe, 2nd floor",'));
      expect(rows[2], contains(',"My ""home""",'));
    });
  });

  group('surveyLocation', () {
    final t = DateTime.utc(2026, 11, 8, 3);
    GeoFix fix(double accuracy, {bool mocked = false, int minute = 0}) => GeoFix(
          latitude: 7.89,
          longitude: 98.35,
          accuracyM: accuracy,
          time: t.add(Duration(minutes: minute)),
          mocked: mocked,
        );

    test('the most accurate fix stands for the survey', () {
      final where = surveyLocation([
        SignalPoint(0.1, 0.1, -50, geo: fix(30)),
        SignalPoint(0.2, 0.2, -50, geo: fix(8)),
        const SignalPoint(0.3, 0.3, -50),
        SignalPoint(0.4, 0.4, -50, geo: fix(8, minute: 1)), // as accurate, but later
      ]);
      expect(where.fix, fix(8, minute: 1));
      expect(where.mocked, isFalse);
      expect(surveyLocationLabel(where), 'GPS: 7.890000, 98.350000 ±8 m');
    });

    test('one mocked point marks the whole survey', () {
      final where = surveyLocation([
        SignalPoint(0.1, 0.1, -50, geo: fix(5)),
        SignalPoint(0.2, 0.2, -50, geo: fix(40, mocked: true)),
      ]);
      expect(where.mocked, isTrue);
      expect(surveyLocationLabel(where), endsWith('(may be simulated)'));
    });

    test('no fixes, no location', () {
      final where = surveyLocation(const [SignalPoint(0.1, 0.1, -50)]);
      expect(where.fix, isNull);
      expect(surveyLocationLabel(where), 'GPS: unavailable');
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

  testWidgets('the access point table goes under the summary, leaving the map as it was',
      (tester) async {
    await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawRect(const Rect.fromLTWH(0, 0, 200, 100), Paint());
      final plan = await recorder.endRecording().toImage(200, 100);
      final planPng = (await plan.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
      const points = [
        SignalPoint(0.2, 0.3, -45, bssid: '94:64:24:c8:6a:20', frequencyMhz: 5220),
        SignalPoint(0.8, 0.7, -70, bssid: '94:64:24:c8:72:00', frequencyMhz: 5765),
      ];

      Future<int> height({required bool table}) async {
        final png = await renderMapReport(
          floorPlan: planPng,
          points: points,
          title: 'Wi-Fi Mapper',
          roamMarks: table ? const [Offset(0.8, 0.7)] : const [],
          accessPoints: table ? accessPointStats(points) : const [],
          roamCount: table ? 1 : 0,
          pixelRatio: 1,
        );
        return (await (await ui.instantiateImageCodec(png)).getNextFrame()).image.height;
      }

      // Two rows plus the heading and the note
      expect(await height(table: true), greaterThan(await height(table: false) + 60));
    });
  });

  testWidgets('measured only adds the not-measured row to the report', (tester) async {
    await tester.runAsync(() async {
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawRect(const Rect.fromLTWH(0, 0, 200, 100), Paint());
      final plan = await recorder.endRecording().toImage(200, 100);
      final planPng = (await plan.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();

      Future<int> height({required bool measuredOnly}) async {
        final png = await renderMapReport(
          floorPlan: planPng,
          points: const [SignalPoint(0.2, 0.3, -45)],
          title: 'Wi-Fi Mapper',
          widthMeters: 20,
          measuredOnly: measuredOnly,
          pixelRatio: 1,
        );
        return (await (await ui.instantiateImageCodec(png)).getNextFrame()).image.height;
      }

      expect(await height(measuredOnly: true), greaterThan(await height(measuredOnly: false)));
    });
  });
}
