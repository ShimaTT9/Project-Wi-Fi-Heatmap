import 'package:flutter_test/flutter_test.dart';
import 'package:my_first_app/geotag.dart';
import 'package:my_first_app/signal_point.dart';
import 'package:my_first_app/wifi_link.dart';

void main() {
  final t0 = DateTime(2026, 10, 18, 10);
  const apA = 'aa:aa:aa:00:00:01';
  const apB = 'aa:aa:aa:00:00:02';

  LinkSample reading(double seconds, int rssi, {String bssid = apA}) => LinkSample(
        time: t0.add(Duration(milliseconds: (seconds * 1000).round())),
        rssi: rssi,
        linkMbps: 433,
        frequencyMhz: 5180,
        ssid: 'PSU WiFi',
        bssid: bssid,
      );

  group('SignalPoint.fromReadings', () {
    test('median RSSI, range and AP details', () {
      final p = SignalPoint.fromReadings(
          0.2, 0.3, [reading(0, -60), reading(1, -70), reading(2, -62)]);
      expect(p.rssi, -62);
      expect(p.rssiMin, -70);
      expect(p.rssiMax, -60);
      expect(p.readings, 3);
      expect(p.bssid, apA);
      expect(p.ssid, 'PSU WiFi');
      expect(p.frequencyMhz, 5180);
      expect(p.linkMbps, 433);
    });

    test('a roam mid-measurement keeps only the readings of the new AP', () {
      final p = SignalPoint.fromReadings(0.2, 0.3, [
        reading(0, -80, bssid: apA),
        reading(1, -55, bssid: apB),
        reading(2, -57, bssid: apB),
      ]);
      expect(p.bssid, apB);
      expect(p.readings, 2);
      expect(p.rssi, -56);
    });
  });

  group('SpotMeasurement', () {
    // The value showing at the tap (-50) is from where the user stood before
    final atTap = reading(0, -50);

    test('a changed value counts as fresh; the stale one is not used', () {
      final m = SpotMeasurement(const Offset(0.5, 0.5), t0, atTap);
      expect(m.add(reading(0.5, -50)), isFalse);
      expect(m.waitingForFresh, isTrue);
      expect(m.add(reading(1.0, -66)), isFalse); // fresh from here
      expect(m.waitingForFresh, isFalse);
      expect(m.add(reading(2.5, -66)), isFalse);
      expect(m.add(reading(4.0, -64)), isTrue); // 3 s after the fresh reading
      final p = m.toPoint();
      expect(p.readings, 3);
      expect(p.rssi, -66);
      expect(p.rssiMax, -64); // -50 from before the tap is left out
      expect(p.time, t0);
    });

    test('an unchanged value counts as fresh after 3 s', () {
      final m = SpotMeasurement(const Offset(0.5, 0.5), t0, atTap);
      expect(m.add(reading(2.5, -50)), isFalse);
      expect(m.waitingForFresh, isTrue);
      expect(m.add(reading(3.0, -50)), isFalse);
      expect(m.waitingForFresh, isFalse);
      expect(m.add(reading(6.0, -51)), isTrue);
      expect(m.toPoint().readings, 2);
    });

    test('switching AP counts as fresh even with the same RSSI', () {
      final m = SpotMeasurement(const Offset(0.5, 0.5), t0, atTap);
      m.add(reading(0.5, -50, bssid: apB));
      expect(m.waitingForFresh, isFalse);
    });

    test('the point keeps the location it was measured at', () {
      final geo = GeoFix(latitude: 7.89, longitude: 98.35, accuracyM: 15, time: t0);
      final m = SpotMeasurement(const Offset(0.5, 0.5), t0, atTap)
        ..add(reading(1.0, -66))
        ..add(reading(4.0, -64));
      expect(m.toPoint(geo: geo).geo, geo);
      expect(m.toPoint().geo, isNull);
    });
  });
}
