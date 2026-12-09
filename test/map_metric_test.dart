import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:my_first_app/heatmap.dart';
import 'package:my_first_app/mcs.dart';

void main() {
  // Wi-Fi 5, 80 MHz, 866 Mbps: MCS 9 × 2 streams (see mcs_test)
  const vht = SignalPoint(0.2, 0.2, -55,
      linkMbps: 866, frequencyMhz: 5180, standardCode: 5, widthMhz: 80);
  const noSpeed = SignalPoint(0.8, 0.8, -70);
  const legacy = SignalPoint(0.5, 0.5, -60, linkMbps: 54, frequencyMhz: 2437, standardCode: 1);

  group('MapMetric values', () {
    test('signal is the RSSI of every point', () {
      expect(MapMetric.signal.valueOf(vht), -55);
      expect(MapMetric.signal.valueOf(noSpeed), -70);
    });

    test('link speed is the reported rate, or none', () {
      expect(MapMetric.speed.valueOf(vht), 866);
      expect(MapMetric.speed.valueOf(noSpeed), isNull);
    });

    test('MCS is worked out from the rate, standard and width', () {
      expect(MapMetric.mcs.valueOf(vht), 9);
      expect(pointMcs(vht)!.best.streams, 2);
      expect(MapMetric.mcs.valueOf(noSpeed), isNull);
    });

    test('legacy 802.11a/b/g links have no MCS', () {
      expect(MapMetric.mcs.valueOf(legacy), isNull);
      expect(MapMetric.speed.valueOf(legacy), 54);
    });

    test('a point saved before the MCS layer still gets an estimate', () {
      const old = SignalPoint(0.1, 0.1, -60, linkMbps: 866, frequencyMhz: 5180);
      expect(MapMetric.mcs.valueOf(old), 9);
    });

    test('metricValues keeps only the points with a value', () {
      final (:points, :values) = metricValues([vht, noSpeed, legacy], MapMetric.speed);
      expect(points, [vht, legacy]);
      expect(values, [866, 54]);
    });
  });

  group('MapMetric colour scales', () {
    test('signal colours are the RSSI scale', () {
      for (final v in [-30.0, -47.0, -65.0, -90.0, -100.0]) {
        expect(MapMetric.signal.color(v), rssiColor(v));
      }
      expect(rssiColor(-30), const Color(0xFF00873D));
      expect(rssiColor(-120), const Color(0xFF8E0000));
    });

    test('ends of each scale, and values past them', () {
      for (final m in MapMetric.values) {
        final ticks = m.ticks;
        expect(m.fraction(ticks.first), 0);
        expect(m.fraction(ticks.last), 1);
      }
      expect(MapMetric.speed.color(2402), const Color(0xFF00873D));
      expect(MapMetric.speed.color(6), const Color(0xFF8E0000));
      expect(MapMetric.mcs.color(13), const Color(0xFF00873D));
      expect(MapMetric.mcs.color(0), const Color(0xFF8E0000));
    });

    test('link speed is on a log scale: 100 Mbps sits mid-bar', () {
      expect(MapMetric.speed.fraction(100), closeTo(0.5, 1e-9));
      expect(MapMetric.speed.fraction(400), lessThan(MapMetric.speed.fraction(160)));
    });

    test('ticks run from best to worst', () {
      for (final m in MapMetric.values) {
        final f = [for (final t in m.ticks) m.fraction(t)];
        for (var i = 1; i < f.length; i++) {
          expect(f[i], greaterThan(f[i - 1]));
        }
      }
    });

    test('probe text', () {
      expect(MapMetric.signal.format(-61.6), '-62 dBm');
      expect(MapMetric.signal.describe(-61.6), 'Good');
      expect(MapMetric.speed.format(433.2), '433 Mbps');
      expect(MapMetric.mcs.format(6.6), 'MCS 7');
      expect(MapMetric.mcs.describe(6.6), '64-QAM 5/6');
    });
  });

  group('interpolateValue', () {
    test('matches interpolateRssi on RSSI values', () {
      const points = [
        SignalPoint(0.1, 0.1, -50),
        SignalPoint(0.9, 0.3, -80),
        SignalPoint(0.4, 0.8, -65),
      ];
      final values = [for (final p in points) p.rssi];
      for (final (x, y) in [(0.5, 0.5), (0.1, 0.1), (0.0, 1.0)]) {
        expect(interpolateValue(points, values, x, y, 1.3),
            closeTo(interpolateRssi(points, x, y, 1.3), 1e-9));
      }
    });
  });

  group('mcs.dart helpers', () {
    test('standard codes to PHY', () {
      expect(phyFromStandardCode(4), Phy.ht);
      expect(phyFromStandardCode(5), Phy.vht);
      expect(phyFromStandardCode(6), Phy.he);
      expect(phyFromStandardCode(8), Phy.eht);
      expect(phyFromStandardCode(1), isNull);
      expect(phyFromStandardCode(null), isNull);
    });

    test('modulation of an MCS index', () {
      expect(mcsModulation(0), 'BPSK 1/2');
      expect(mcsModulation(9), '256-QAM 5/6');
      expect(mcsModulation(11), '1024-QAM 5/6');
    });
  });

  group('HeatmapLegend', () {
    testWidgets('its title picks the layer', (tester) async {
      MapMetric? picked;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: HeatmapLegend(metric: MapMetric.signal, onMetricChanged: (m) => picked = m),
        ),
      ));
      expect(find.text('Strong'), findsOneWidget);
      await tester.tap(find.text('Signal (dBm)'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('MCS (estimated)').last);
      await tester.pumpAndSettle();
      expect(picked, MapMetric.mcs);
    });

    testWidgets('shows the ends and ticks of its layer', (tester) async {
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(body: HeatmapLegend(metric: MapMetric.speed)),
      ));
      expect(find.text('Link speed (Mbps)'), findsOneWidget);
      expect(find.text('Fast'), findsOneWidget);
      expect(find.text('Slow'), findsOneWidget);
      expect(find.text('1000'), findsOneWidget);
      expect(find.text('10'), findsOneWidget);
    });
  });

  group('SignalProbe', () {
    Future<void> probe(WidgetTester tester, MapMetric metric, List<SignalPoint> points) =>
        tester.pumpWidget(MaterialApp(
          home: Scaffold(
            body: Stack(children: [
              SignalProbe(
                points: points,
                rel: const Offset(0.2, 0.2),
                size: const Size(300, 400),
                metric: metric,
              ),
            ]),
          ),
        ));

    testWidgets('shows the value of the chosen layer', (tester) async {
      await probe(tester, MapMetric.speed, [vht, noSpeed]);
      expect(find.text('866 Mbps'), findsOneWidget);
      await probe(tester, MapMetric.mcs, [vht, noSpeed]);
      expect(find.text('MCS 9'), findsOneWidget);
      expect(find.text('256-QAM 5/6'), findsOneWidget);
    });

    testWidgets('says so when no point has the value', (tester) async {
      await probe(tester, MapMetric.speed, [noSpeed]);
      expect(find.text('No link speed'), findsOneWidget);
    });
  });
}
