import 'package:flutter_test/flutter_test.dart';
import 'package:my_first_app/mcs.dart';

void main() {
  group('phyRate matches published 802.11 rates', () {
    test('Wi-Fi 4 20 MHz MCS 7, 1 stream, short GI = 72.2', () {
      expect(phyRate(Phy.ht, 7, 1, 20, 0.4), closeTo(72.2, 0.05));
    });
    test('Wi-Fi 5 80 MHz MCS 9, 2 streams, 0.8 GI = 780', () {
      expect(phyRate(Phy.vht, 9, 2, 80, 0.8), closeTo(780, 0.05));
    });
    test('Wi-Fi 5 80 MHz MCS 9, 2 streams, short GI = 866.7', () {
      expect(phyRate(Phy.vht, 9, 2, 80, 0.4), closeTo(866.7, 0.05));
    });
    test('Wi-Fi 6 20 MHz MCS 0, 1 stream = 8.6', () {
      expect(phyRate(Phy.he, 0, 1, 20, 0.8), closeTo(8.6, 0.05));
    });
    test('Wi-Fi 6 80 MHz MCS 11, 2 streams = 1201', () {
      expect(phyRate(Phy.he, 11, 2, 80, 0.8), closeTo(1201, 0.1));
    });
    test('Wi-Fi 7 320 MHz MCS 13, 2 streams = 5764.7', () {
      expect(phyRate(Phy.eht, 13, 2, 320, 0.8), closeTo(5764.7, 0.1));
    });
  });

  group('estimateMcs', () {
    test('Wi-Fi 6 at 961 Mbps is MCS 9 × 2 (old table said MCS 10)', () {
      final e = estimateMcs(961, negotiated: Phy.he, apWidthMhz: 80)!;
      expect(e.exact, isTrue);
      expect(e.best.mcs, 9);
      expect(e.best.streams, 2);
    });

    test('Wi-Fi 6 at 1201 Mbps is MCS 11 × 2', () {
      final e = estimateMcs(1201, negotiated: Phy.he, apWidthMhz: 80)!;
      expect(e.best.mcs, 11);
      expect(e.best.streams, 2);
    });

    test('truncated 866 Mbps is Wi-Fi 5 MCS 9 × 2 with short GI', () {
      final e = estimateMcs(866, negotiated: Phy.vht, apWidthMhz: 80)!;
      expect(e.best.mcs, 9);
      expect(e.best.streams, 2);
      expect(e.best.giUs, 0.4);
    });

    test('Wi-Fi 5 phone on a Wi-Fi 6 AP uses Wi-Fi 5 rates', () {
      final e = estimateMcs(866, negotiated: Phy.vht, apPhy: Phy.he, apWidthMhz: 80)!;
      expect(e.best.phy, Phy.vht);
      expect(e.best.mcs, 9);
    });

    test('without negotiated standard, falls back to the AP standard', () {
      final e = estimateMcs(1201, apPhy: Phy.he, apWidthMhz: 80, frequencyMhz: 5180)!;
      expect(e.best.phy, Phy.he);
      expect(e.best.mcs, 11);
    });

    test('2.4 GHz skips Wi-Fi 5 and finds Wi-Fi 4 MCS 7 × 2', () {
      final e = estimateMcs(144, apPhy: Phy.he, apWidthMhz: 20, frequencyMhz: 2437)!;
      expect(e.best.phy, Phy.ht);
      expect(e.best.mcs, 7);
      expect(e.best.streams, 2);
    });

    test('ambiguous rate prefers the lower MCS and reports an alternative', () {
      // 390 Mbps at 80 MHz = MCS 4 × 2 (short GI) or MCS 8 × 1 (short GI)
      final e = estimateMcs(390, negotiated: Phy.vht, apWidthMhz: 80)!;
      expect(e.best.mcs, 4);
      expect(e.best.streams, 2);
      expect(e.alternative, isNotNull);
      expect(e.alternative!.mcs, 8);
      expect(e.alternative!.streams, 1);
    });

    test('rate far from any MCS returns null', () {
      expect(estimateMcs(3, negotiated: Phy.ht, apWidthMhz: 20), isNull);
    });
  });
}
