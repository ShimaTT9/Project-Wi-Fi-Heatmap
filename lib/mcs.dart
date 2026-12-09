// 802.11 PHY data-rate model, used to work out which MCS / stream count /
// guard interval produces the link speed Android reports.
//
// rate (Mbps) = data subcarriers × bits per subcarrier × coding rate × streams
//               ÷ (OFDM symbol µs + guard interval µs)

enum Phy { ht, vht, he, eht }

const _modulations = [
  'BPSK 1/2', 'QPSK 1/2', 'QPSK 3/4', '16-QAM 1/2', '16-QAM 3/4', '64-QAM 2/3',
  '64-QAM 3/4', '64-QAM 5/6', '256-QAM 3/4', '256-QAM 5/6', '1024-QAM 3/4',
  '1024-QAM 5/6', '4096-QAM 3/4', '4096-QAM 5/6',
];
const _bitsPerSubcarrier = [1, 2, 2, 4, 4, 6, 6, 6, 8, 8, 10, 10, 12, 12];
const _codingRate = [
  1 / 2, 1 / 2, 3 / 4, 1 / 2, 3 / 4, 2 / 3, 3 / 4, 5 / 6, 3 / 4, 5 / 6, 3 / 4, 5 / 6, 3 / 4, 5 / 6,
];

// Phones are at most 2×2 MIMO, so higher stream counts only add false matches
const _maxStreams = 2;
// Android reports link speed in whole Mbps, normally truncated (866.7 → 866),
// so the true rate lies in [reported − 0.5, reported + 1)
const _approxTolerance = 0.1;

bool _fits(double rate, int linkMbps) {
  final diff = rate - linkMbps;
  return diff >= -0.5 && diff < 1.0;
}

int? _dataSubcarriers(Phy phy, int widthMhz) => switch (phy) {
      Phy.ht => const {20: 52, 40: 108}[widthMhz],
      Phy.vht => const {20: 52, 40: 108, 80: 234, 160: 468}[widthMhz],
      Phy.he => const {20: 234, 40: 468, 80: 980, 160: 1960}[widthMhz],
      Phy.eht => const {20: 234, 40: 468, 80: 980, 160: 1960, 320: 3920}[widthMhz],
    };

double _symbolUs(Phy phy) => phy == Phy.ht || phy == Phy.vht ? 3.2 : 12.8;

List<double> _guardIntervals(Phy phy) =>
    phy == Phy.ht || phy == Phy.vht ? const [0.8, 0.4] : const [0.8, 1.6, 3.2];

int _maxMcs(Phy phy) => switch (phy) {
      Phy.ht => 7,
      Phy.vht => 9,
      Phy.he => 11,
      Phy.eht => 13,
    };

/// WifiInfo / ScanResult Wi-Fi standard code → PHY; null for legacy 802.11a/b/g,
/// 802.11ad and unknown, which have no MCS in this model.
Phy? phyFromStandardCode(int? code) => switch (code) {
      4 => Phy.ht,
      5 => Phy.vht,
      6 => Phy.he,
      8 => Phy.eht,
      _ => null,
    };

/// Modulation and coding rate of an MCS index, e.g. "64-QAM 5/6".
String mcsModulation(int mcs) => _modulations[mcs.clamp(0, _modulations.length - 1)];

String phyLabel(Phy phy) => switch (phy) {
      Phy.ht => 'Wi-Fi 4',
      Phy.vht => 'Wi-Fi 5',
      Phy.he => 'Wi-Fi 6',
      Phy.eht => 'Wi-Fi 7',
    };

double phyRate(Phy phy, int mcs, int streams, int widthMhz, double giUs) =>
    _dataSubcarriers(phy, widthMhz)! *
    _bitsPerSubcarrier[mcs] *
    _codingRate[mcs] *
    streams /
    (_symbolUs(phy) + giUs);

class McsMatch {
  final Phy phy;
  final int mcs;
  final int streams;
  final int widthMhz;
  final double giUs;
  final double rateMbps;

  const McsMatch(this.phy, this.mcs, this.streams, this.widthMhz, this.giUs, this.rateMbps);

  String get modulation => _modulations[mcs];
}

class McsEstimate {
  final McsMatch best;
  // Another MCS/stream combination that gives the same rate (the link speed
  // alone cannot tell them apart)
  final McsMatch? alternative;
  // false → no combination matches exactly; `best` is only the nearest rate
  final bool exact;

  const McsEstimate(this.best, this.alternative, this.exact);
}

// `negotiated` is the PHY actually in use (WifiInfo.getWifiStandard, Android 11+);
// `apPhy` is what the access point supports, used when `negotiated` is unknown.
McsEstimate? estimateMcs(
  int linkMbps, {
  Phy? negotiated,
  Phy? apPhy,
  int? apWidthMhz,
  int? frequencyMhz,
}) {
  if (linkMbps <= 0) return null;

  final phys = _candidatePhys(negotiated, apPhy, frequencyMhz);
  final widths = _candidateWidths(apWidthMhz, frequencyMhz);

  final all = <McsMatch>[];
  for (final phy in phys) {
    for (final w in widths) {
      if (_dataSubcarriers(phy, w) == null) continue;
      for (final gi in _guardIntervals(phy)) {
        for (var ss = 1; ss <= _maxStreams; ss++) {
          for (var mcs = 0; mcs <= _maxMcs(phy); mcs++) {
            // 802.11ac does not define 20 MHz MCS 9 for 1, 2 or 4 streams
            if (phy == Phy.vht && w == 20 && mcs == 9 && ss != 3) continue;
            all.add(McsMatch(phy, mcs, ss, w, gi, phyRate(phy, mcs, ss, w, gi)));
          }
        }
      }
    }
  }
  if (all.isEmpty) return null;

  final exact = [
    for (final m in all)
      if (_fits(m.rateMbps, linkMbps)) m,
  ];

  if (exact.isEmpty) {
    all.sort((a, b) =>
        (a.rateMbps - linkMbps).abs().compareTo((b.rateMbps - linkMbps).abs()));
    final nearest = all.first;
    if ((nearest.rateMbps - linkMbps).abs() / linkMbps > _approxTolerance) return null;
    return McsEstimate(nearest, null, false);
  }

  int widthRank(int w) => apWidthMhz == null || w == apWidthMhz ? 0 : 1;

  // Preference: expected PHY, the AP's channel width, then the lowest MCS
  // (same rate at a lower MCS needs less signal, so it is the likelier choice),
  // then the standard guard interval.
  exact.sort((a, b) {
    var c = phys.indexOf(a.phy).compareTo(phys.indexOf(b.phy));
    if (c != 0) return c;
    c = widthRank(a.widthMhz).compareTo(widthRank(b.widthMhz));
    if (c != 0) return c;
    c = a.mcs.compareTo(b.mcs);
    if (c != 0) return c;
    return _guardIntervals(a.phy).indexOf(a.giUs).compareTo(_guardIntervals(b.phy).indexOf(b.giUs));
  });

  final best = exact.first;
  McsMatch? alternative;
  for (final m in exact.skip(1)) {
    if (m.mcs != best.mcs || m.streams != best.streams) {
      alternative = m;
      break;
    }
  }
  return McsEstimate(best, alternative, true);
}

List<Phy> _candidatePhys(Phy? negotiated, Phy? apPhy, int? frequencyMhz) {
  if (negotiated != null) return [negotiated];

  // Newest first; the AP's own standard is the ceiling
  var phys = [Phy.eht, Phy.he, Phy.vht, Phy.ht];
  if (apPhy != null) phys = phys.sublist(phys.indexOf(apPhy));

  if (frequencyMhz != null) {
    if (frequencyMhz >= 5925) {
      phys = phys.where((p) => p == Phy.he || p == Phy.eht).toList();
    } else if (frequencyMhz < 3000) {
      phys = phys.where((p) => p != Phy.vht).toList(); // 802.11ac is 5 GHz only
    }
  }
  return phys;
}

List<int> _candidateWidths(int? apWidthMhz, int? frequencyMhz) {
  const all = [20, 40, 80, 160, 320];
  final max = apWidthMhz ?? (frequencyMhz != null && frequencyMhz < 3000 ? 40 : 320);
  return all.where((w) => w <= max).toList();
}
