import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:network_info_plus/network_info_plus.dart';

// Native handler in MainActivity.kt
const _channel = MethodChannel('com.example.my_first_app/wifi');

/// One reading of the connected Wi-Fi link.
@immutable
class LinkSample {
  final DateTime time;
  final int rssi; // dBm
  final int? linkMbps;
  final int? frequencyMhz;
  final String? ssid; // null when Android hides it (no location permission)
  final String? bssid; // lower case; null when Android hides it
  final int? standardCode; // WifiInfo.getWifiStandard(), Android 11+
  // ScanResult channel width code of the connected AP, from the scan results
  // Android already holds (no new scan); null when the AP is not in them
  final int? widthCode;

  const LinkSample({
    required this.time,
    required this.rssi,
    this.linkMbps,
    this.frequencyMhz,
    this.ssid,
    this.bssid,
    this.standardCode,
    this.widthCode,
  });

  /// Parses the result of the native `getLinkInfo` call; null when the phone
  /// is not connected to Wi-Fi.
  static LinkSample? fromNative(Map<String, Object?>? info, DateTime time) {
    final rssi = info?['rssi'];
    // -127 is WifiInfo.INVALID_RSSI
    if (info == null || rssi is! int || rssi <= -127 || rssi >= 0) return null;
    int? positive(Object? v) => v is int && v > 0 ? v : null;
    return LinkSample(
      time: time,
      rssi: rssi,
      linkMbps: positive(info['linkSpeed']),
      frequencyMhz: positive(info['frequency']),
      ssid: normalizeSsid(info['ssid'] as String?),
      bssid: normalizeBssid(info['bssid'] as String?),
      standardCode: positive(info['standard']),
      widthCode: switch (info['width']) { int w when w >= 0 => w, _ => null },
    );
  }

  LinkSample _withIds(String? ssid, String? bssid) => LinkSample(
        time: time,
        rssi: rssi,
        linkMbps: linkMbps,
        frequencyMhz: frequencyMhz,
        ssid: this.ssid ?? ssid,
        bssid: this.bssid ?? bssid,
        standardCode: standardCode,
        widthCode: widthCode,
      );
}

/// Reads the connected link with one native call, so RSSI, link speed,
/// frequency and BSSID all describe the same moment. Android itself refreshes
/// these values only every few seconds.
class LinkSampler {
  // network_info_plus is only a fallback for when WifiManager hides the
  // SSID/BSSID; it is asked at most every 10 s
  final NetworkInfo _networkInfo = NetworkInfo();
  DateTime? _fallbackAt;
  String? _fallbackSsid;
  String? _fallbackBssid;

  Future<LinkSample?> read() async {
    try {
      final now = DateTime.now();
      final sample = LinkSample.fromNative(
        await _channel.invokeMapMethod<String, Object?>('getLinkInfo'),
        now,
      );
      if (sample == null || (sample.ssid != null && sample.bssid != null)) return sample;
      await _refreshFallback(now);
      return sample._withIds(_fallbackSsid, _fallbackBssid);
    } catch (_) {
      return null;
    }
  }

  Future<void> _refreshFallback(DateTime now) async {
    final last = _fallbackAt;
    if (last != null && now.difference(last) < const Duration(seconds: 10)) return;
    _fallbackAt = now;
    _fallbackSsid = normalizeSsid(await _networkInfo.getWifiName());
    _fallbackBssid = normalizeBssid(await _networkInfo.getWifiBSSID());
  }
}

/// Android API level (29 = Android 10), or null if unknown.
Future<int?> androidSdkInt() async {
  try {
    return await _channel.invokeMethod<int>('getSdkInt');
  } catch (_) {
    return null;
  }
}

/// Android wraps SSIDs in quotes and reports `<unknown ssid>` when it hides
/// the name; returns the bare name, or null.
String? normalizeSsid(String? raw) {
  if (raw == null) return null;
  var ssid = raw;
  if (ssid.length >= 2 && ssid.startsWith('"') && ssid.endsWith('"')) {
    ssid = ssid.substring(1, ssid.length - 1);
  }
  return ssid.isEmpty || ssid == '<unknown ssid>' ? null : ssid;
}

/// Lower-case BSSID, or null when Android hides it (02:00:00:00:00:00).
String? normalizeBssid(String? raw) {
  final bssid = raw?.trim().toLowerCase();
  return bssid == null || bssid.isEmpty || bssid == '02:00:00:00:00:00' ? null : bssid;
}

/// Last three octets, enough to tell the APs of one network apart.
String shortBssid(String bssid) =>
    bssid.length > 8 ? bssid.substring(bssid.length - 8) : bssid;

// ── Channel plan (IEEE 802.11) ───────────────────────────────────────────────

/// Channel number from the centre frequency in MHz.
int? wifiChannel(int frequencyMhz) {
  final f = frequencyMhz;
  if (f == 2484) return 14;
  if (f >= 2412 && f <= 2472) return (f - 2407) ~/ 5;
  if (f >= 5160 && f <= 5885) return (f - 5000) ~/ 5;
  if (f >= 5955 && f <= 7115) return (f - 5950) ~/ 5;
  return null;
}

/// "2.4", "5" or "6".
String? wifiBandGhz(int frequencyMhz) {
  final f = frequencyMhz;
  if (f >= 2400 && f < 2500) return '2.4';
  if (f >= 4900 && f < 5925) return '5';
  if (f >= 5925 && f <= 7125) return '6';
  return null;
}

String? wifiBand(int frequencyMhz) {
  final ghz = wifiBandGhz(frequencyMhz);
  return ghz == null ? null : '$ghz GHz';
}

/// e.g. "5 GHz ch 36"; null when the frequency is unknown.
String? bandChannelLabel(int? frequencyMhz) {
  if (frequencyMhz == null) return null;
  final band = wifiBand(frequencyMhz);
  final channel = wifiChannel(frequencyMhz);
  if (band == null) return null;
  return channel == null ? band : '$band ch $channel';
}

/// WifiInfo / ScanResult Wi-Fi standard code → generation.
String? wifiStandardLabel(int? code) => switch (code) {
      1 => 'Wi-Fi 3',
      4 => 'Wi-Fi 4',
      5 => 'Wi-Fi 5',
      6 => 'Wi-Fi 6',
      7 => 'Wi-Fi AD',
      8 => 'Wi-Fi 7',
      _ => null,
    };

/// ScanResult channel width code → label.
String? channelWidthLabel(int? code) => switch (code) {
      0 => '20 MHz',
      1 => '40 MHz',
      2 => '80 MHz',
      3 => '160 MHz',
      4 => '80+80 MHz',
      5 => '320 MHz',
      _ => null,
    };

/// ScanResult channel width code → MHz for the rate formula (80+80 counts as 160).
int? channelWidthMhz(int? code) => switch (code) {
      0 => 20,
      1 => 40,
      2 => 80,
      3 || 4 => 160,
      5 => 320,
      _ => null,
    };

/// Snackbar text when the phone switched to another access point between two
/// readings (roaming); null when it did not.
String? roamMessage(LinkSample? before, LinkSample? after) {
  final from = before?.bssid;
  final to = after?.bssid;
  if (from == null || to == null || from == to) return null;
  final where = bandChannelLabel(after?.frequencyMhz);
  return 'Switched AP: …${shortBssid(from)} → …${shortBssid(to)}'
      '${where == null ? '' : ' ($where)'}';
}
