import 'package:flutter_test/flutter_test.dart';
import 'package:my_first_app/wifi_link.dart';

void main() {
  final t = DateTime(2026, 10, 18, 10);

  group('LinkSample.fromNative', () {
    test('cleans up what Android returns', () {
      final s = LinkSample.fromNative({
        'rssi': -61,
        'linkSpeed': 866,
        'frequency': 5180,
        'ssid': '"PSU WiFi (802.1x)"',
        'bssid': '94:64:24:C8:6A:20',
        'standard': 6,
        'width': 2,
      }, t)!;
      expect(s.widthCode, 2);
      expect(s.rssi, -61);
      expect(s.linkMbps, 866);
      expect(s.frequencyMhz, 5180);
      expect(s.ssid, 'PSU WiFi (802.1x)');
      expect(s.bssid, '94:64:24:c8:6a:20');
      expect(s.standardCode, 6);
      expect(s.time, t);
    });

    test('values Android hides or does not know become null', () {
      final s = LinkSample.fromNative({
        'rssi': -70,
        'linkSpeed': -1,
        'frequency': 2437,
        'ssid': '<unknown ssid>',
        'bssid': '02:00:00:00:00:00',
        'standard': -1, // Android 10
        'width': -1, // the AP is not in the scan results
      }, t)!;
      expect(s.widthCode, isNull);
      expect(s.linkMbps, isNull);
      expect(s.ssid, isNull);
      expect(s.bssid, isNull);
      expect(s.standardCode, isNull);
    });

    test('a 20 MHz channel (code 0) is kept', () {
      final s = LinkSample.fromNative({'rssi': -60, 'frequency': 2437, 'width': 0}, t)!;
      expect(s.widthCode, 0);
      expect(channelWidthMhz(s.widthCode), 20);
    });

    test('not connected gives no sample', () {
      expect(LinkSample.fromNative(null, t), isNull);
      expect(LinkSample.fromNative({'rssi': -127, 'frequency': 2437}, t), isNull);
    });
  });

  test('channel numbers follow the 802.11 channel plan', () {
    expect(wifiChannel(2412), 1);
    expect(wifiChannel(2437), 6);
    expect(wifiChannel(2484), 14); // the old formula gave 15
    expect(wifiChannel(5180), 36);
    expect(wifiChannel(5765), 153);
    expect(wifiChannel(5955), 1); // 6 GHz
    expect(wifiChannel(6115), 33);
    expect(wifiChannel(1000), isNull);
  });

  test('band and channel labels', () {
    expect(wifiBand(2437), '2.4 GHz');
    expect(wifiBand(5180), '5 GHz');
    expect(wifiBand(5955), '6 GHz');
    expect(bandChannelLabel(5180), '5 GHz ch 36');
    expect(bandChannelLabel(null), isNull);
  });

  test('Wi-Fi 7 and 320 MHz have labels', () {
    expect(wifiStandardLabel(8), 'Wi-Fi 7');
    expect(wifiStandardLabel(6), 'Wi-Fi 6');
    expect(wifiStandardLabel(0), isNull);
    expect(channelWidthLabel(5), '320 MHz');
    expect(channelWidthMhz(5), 320);
    expect(channelWidthMhz(4), 160); // 80+80 counts as 160 in the rate formula
  });

  test('roaming message only when the BSSID changes', () {
    LinkSample sample(String? bssid) =>
        LinkSample(time: t, rssi: -60, frequencyMhz: 5180, bssid: bssid);
    expect(roamMessage(sample('94:64:24:c8:6a:20'), sample('94:64:24:c8:6a:20')), isNull);
    expect(roamMessage(sample(null), sample('94:64:24:c8:6a:20')), isNull);
    expect(
      roamMessage(sample('94:64:24:c8:6a:20'), sample('94:64:24:c8:ac:60')),
      'Switched AP: …c8:6a:20 → …c8:ac:60 (5 GHz ch 36)',
    );
  });
}
