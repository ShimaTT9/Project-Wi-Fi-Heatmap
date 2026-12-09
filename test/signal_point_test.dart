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
        standardCode: 5,
        widthCode: 2,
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
      expect(p.standardCode, 5);
      expect(p.widthMhz, 80);
      final moved = p.movedTo(0.5, 0.6);
      expect(moved.standardCode, 5);
      expect(moved.widthMhz, 80);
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

  group('FreshReadings', () {
    DateTime at(double seconds) => t0.add(Duration(milliseconds: (seconds * 1000).round()));

    test('the first step of a walk records the reading taken at the start', () {
      final f = FreshReadings()..add(reading(0, -50));
      expect(f.take(at(0.6))?.rssi, -50);
    });

    test('steps record nothing until a new value comes in, then once', () {
      final f = FreshReadings()..add(reading(0, -50));
      f.take(at(0.5));
      f.add(reading(0.5, -50));
      expect(f.take(at(1.1)), isNull);
      f.add(reading(1.0, -50));
      expect(f.take(at(1.6)), isNull);
      f.add(reading(1.5, -58)); // Android refreshed
      expect(f.take(at(2.2))?.rssi, -58);
      expect(f.take(at(2.8)), isNull); // already used
    });

    test('an unchanged value counts as new 3 s after the last point', () {
      final f = FreshReadings()..add(reading(0, -50));
      f.take(at(0.5));
      f.add(reading(3.0, -50));
      expect(f.take(at(3.4)), isNull);
      expect(f.take(at(3.5))?.rssi, -50);
    });

    test('switching AP counts as new even with the same RSSI', () {
      final f = FreshReadings()..add(reading(0, -50));
      f.take(at(0.5));
      f.add(reading(1.0, -50, bssid: apB));
      expect(f.take(at(1.2))?.bssid, apB);
    });

    test('nothing while disconnected; a new walk records at once', () {
      final f = FreshReadings()..add(reading(0, -50));
      f.take(at(0.5));
      f.add(null);
      expect(f.take(at(4)), isNull);
      f.add(reading(4.5, -50)); // connected again: counts as new
      expect(f.take(at(5))?.rssi, -50);
      f.restart();
      expect(f.take(at(5.5))?.rssi, -50);
    });
  });
}
