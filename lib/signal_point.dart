import 'dart:math';
import 'dart:ui' show Offset;
import 'package:flutter/foundation.dart';
import 'geotag.dart';
import 'stats.dart';
import 'wifi_link.dart';

/// One measurement on the floor plan.
@immutable
class SignalPoint {
  final double x; // 0–1 relative to image width
  final double y; // 0–1 relative to image height
  final double rssi; // dBm; the median when several readings were combined
  final DateTime? time; // when it was measured

  // The access point the reading came from; null when unknown
  final String? ssid;
  final String? bssid;
  final int? frequencyMhz;
  final int? linkMbps;
  // For the MCS estimate: the Wi-Fi standard code of the link
  // (WifiInfo.getWifiStandard, Android 11+) and the AP's channel width
  final int? standardCode;
  final int? widthMhz;

  // How many readings were combined into [rssi], and their range
  final int readings;
  final int? rssiMin;
  final int? rssiMax;

  // Where the phone was, from the location service; null when unknown
  final GeoFix? geo;

  const SignalPoint(
    this.x,
    this.y,
    this.rssi, {
    this.time,
    this.ssid,
    this.bssid,
    this.frequencyMhz,
    this.linkMbps,
    this.standardCode,
    this.widthMhz,
    this.readings = 1,
    this.rssiMin,
    this.rssiMax,
    this.geo,
  });

  /// A point from the readings taken at one spot: their median RSSI and the
  /// access point of the latest reading. Readings from another AP (a roam
  /// during the measurement) are left out, so a point never mixes two APs.
  factory SignalPoint.fromReadings(
    double x,
    double y,
    List<LinkSample> samples, {
    DateTime? time,
    GeoFix? geo,
  }) {
    final last = samples.last;
    final values = [for (final s in samples) if (s.bssid == last.bssid) s.rssi];
    return SignalPoint(
      x,
      y,
      median([for (final v in values) v.toDouble()]),
      time: time ?? last.time,
      ssid: last.ssid,
      bssid: last.bssid,
      frequencyMhz: last.frequencyMhz,
      linkMbps: last.linkMbps,
      standardCode: last.standardCode,
      widthMhz: channelWidthMhz(last.widthCode),
      readings: values.length,
      rssiMin: values.reduce(min),
      rssiMax: values.reduce(max),
      geo: geo,
    );
  }

  /// The same measurement at another spot on the plan, as when a drift
  /// correction moves a Tracker point.
  SignalPoint movedTo(double x, double y) => SignalPoint(
        x,
        y,
        rssi,
        time: time,
        ssid: ssid,
        bssid: bssid,
        frequencyMhz: frequencyMhz,
        linkMbps: linkMbps,
        standardCode: standardCode,
        widthMhz: widthMhz,
        readings: readings,
        rssiMin: rssiMin,
        rssiMax: rssiMax,
        geo: geo,
      );

  @override
  bool operator ==(Object other) =>
      other is SignalPoint &&
      other.x == x &&
      other.y == y &&
      other.rssi == rssi &&
      other.time == time &&
      other.ssid == ssid &&
      other.bssid == bssid &&
      other.frequencyMhz == frequencyMhz &&
      other.linkMbps == linkMbps &&
      other.standardCode == standardCode &&
      other.widthMhz == widthMhz &&
      other.readings == readings &&
      other.rssiMin == rssiMin &&
      other.rssiMax == rssiMax &&
      other.geo == geo;

  @override
  int get hashCode => Object.hash(x, y, rssi, time, ssid, bssid, frequencyMhz, linkMbps,
      standardCode, widthMhz, readings, rssiMin, rssiMax, geo);
}

/// Collects readings at the spot the user tapped in the Mapper.
///
/// Android refreshes RSSI only every few seconds, so the value showing at the
/// moment of the tap may still come from where the user stood before. The
/// measurement first waits for a fresh reading — the value or the AP changes,
/// or [settle] passes — then keeps readings for [collect], and the point uses
/// their median.
class SpotMeasurement {
  static const settle = Duration(seconds: 3);
  static const collect = Duration(seconds: 3);

  final Offset position; // relative 0–1
  final DateTime start;
  final LinkSample? _atTap;
  DateTime? _freshAt;
  final List<LinkSample> _readings = [];

  SpotMeasurement(this.position, this.start, this._atTap);

  bool get waitingForFresh => _freshAt == null;
  int get readingCount => _readings.length;

  /// Adds a reading; returns true once the measurement is complete.
  bool add(LinkSample reading) {
    if (_freshAt == null) {
      final tap = _atTap;
      final changed = tap == null || reading.rssi != tap.rssi || reading.bssid != tap.bssid;
      if (!changed && reading.time.difference(start) < settle) return false;
      _freshAt = reading.time;
    }
    _readings.add(reading);
    return reading.time.difference(_freshAt!) >= collect;
  }

  SignalPoint toPoint({GeoFix? geo}) =>
      SignalPoint.fromReadings(position.dx, position.dy, _readings, time: start, geo: geo);
}

/// Decides which steps of a Tracker walk record a point.
///
/// Android refreshes RSSI only every few seconds, so most steps would repeat
/// a value read at a spot already passed. A step records a point only once a
/// new reading has come in since the last point: the value or the AP changed,
/// or [settle] passed, as Android may refresh to the same value. The first
/// step of a walk records the reading taken at the start.
class FreshReadings {
  static const settle = SpotMeasurement.settle;

  LinkSample? _latest;
  DateTime? _changedAt; // when the latest value came in
  DateTime? _usedAt; // when the last point was recorded

  /// Every poll's reading; null while not connected.
  void add(LinkSample? reading) {
    final last = _latest;
    if (reading != null &&
        (last == null || reading.rssi != last.rssi || reading.bssid != last.bssid)) {
      _changedAt = reading.time;
    }
    _latest = reading;
  }

  /// A new walk: its first step records a point.
  void restart() => _usedAt = null;

  /// The reading for a point at the step taken at [now], or null when nothing
  /// new has come in since the last point.
  LinkSample? take(DateTime now) {
    final reading = _latest;
    if (reading == null) return null;
    final used = _usedAt;
    if (used != null && !_changedAt!.isAfter(used) && now.difference(used) < settle) {
      return null;
    }
    _usedAt = now;
    return reading;
  }
}
