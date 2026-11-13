import 'package:flutter_test/flutter_test.dart';
import 'package:my_first_app/access_points.dart';
import 'package:my_first_app/signal_point.dart';

void main() {
  const apA = '94:64:24:c8:6a:20';
  const apB = '94:64:24:c8:7b:31';

  SignalPoint point(double rssi, String? bssid, {int freq = 5220, String ssid = 'PSU WiFi'}) =>
      SignalPoint(0.5, 0.5, rssi, bssid: bssid, ssid: ssid, frequencyMhz: freq);

  group('accessPointStats', () {
    test('one entry per AP with its signal, most points first', () {
      final aps = accessPointStats([
        point(-60, apA),
        point(-70, apB),
        point(-50, apA),
        point(-55, apA),
        point(-80, apB),
      ]);
      expect([for (final ap in aps) ap.bssid], [apA, apB]);
      expect(aps[0].points, 3);
      expect(aps[0].average, closeTo(-55, 1e-9));
      expect(aps[0].strongest, -50);
      expect(aps[0].weakest, -60);
      expect(aps[1].points, 2);
      expect(aps[1].average, -75);
    });

    test('an AP takes the band and name most of its points had', () {
      final aps = accessPointStats([
        point(-60, apA, freq: 5220),
        point(-61, apA, freq: 2437),
        point(-62, apA, freq: 5220),
      ]);
      expect(aps.single.frequencyMhz, 5220);
      expect(aps.single.ssid, 'PSU WiFi');
    });

    test('points without an AP are left out', () {
      expect(accessPointStats([point(-60, null)]), isEmpty);
    });

    test('with equal points, the stronger AP comes first', () {
      final aps = accessPointStats([point(-70, apA), point(-50, apB)]);
      expect(aps.first.bssid, apB);
    });
  });

  group('roamIndexes', () {
    test('marks the first point after each switch', () {
      final points = [point(-50, apA), point(-55, apA), point(-60, apB), point(-58, apA)];
      expect(roamIndexes(points), [2, 3]);
    });

    test('a point without an AP neither starts nor breaks a run', () {
      final points = [point(-50, apA), point(-55, null), point(-60, apA), point(-61, apB)];
      expect(roamIndexes(points), [3]);
    });

    test('one AP, no switches', () {
      expect(roamIndexes([point(-50, apA), point(-51, apA)]), isEmpty);
    });
  });

  test('pointsOfAp keeps one AP, or all with no filter', () {
    final points = [point(-50, apA), point(-60, apB), point(-55, apA)];
    expect(pointsOfAp(points, apA).map((p) => p.rssi), [-50, -55]);
    expect(pointsOfAp(points, null), points);
  });

  test('the AP table has a header and one row per AP', () {
    final rows = accessPointTable(accessPointStats([point(-50, apA), point(-55.4, apA)]));
    expect(rows.first,
        ['bssid', 'ssid', 'band_ghz', 'channel', 'points', 'rssi_avg', 'rssi_best', 'rssi_worst']);
    expect(rows[1], [apA, 'PSU WiFi', '5', '44', '2', '-52.7', '-50', '-55.4']);
  });

  test('apLabel shows the last three octets', () {
    expect(apLabel(apA), 'AP …c8:6a:20');
  });

  test('apFileTag numbers the APs in table order and suits a file name', () {
    expect(apFileTag(0, 3, apA), 'ap1_c8-6a-20');
    expect(apFileTag(2, 12, apB), 'ap03_c8-7b-31');
  });
}
