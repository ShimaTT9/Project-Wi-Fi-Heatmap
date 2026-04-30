import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:network_info_plus/network_info_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:flutter_internet_signal/flutter_internet_signal.dart';
import 'package:wifi_scan/wifi_scan.dart';

// Platform channel to read WifiInfo fields that no Flutter package exposes.
// Requires the native handler registered in MainActivity.kt.
// Returns null gracefully on any API-level or permission failure.
class _NativeWifi {
  static const _ch = MethodChannel('com.example.my_first_app/wifi');

  // WifiInfo.getFrequency() — API 21+, works on Android 10
  static Future<int?> frequency() =>
      _ch.invokeMethod<int>('getFrequency').catchError((_) => null);

  // WifiInfo.getWifiStandard() — API 30+ (Android 11+), returns 4/5/6/7
  // Returns -1 on Android 10 and below (handled gracefully as unkown)
  static Future<int?> wifiStandard() =>
      _ch.invokeMethod<int>('getWifiStandard').catchError((_) => null);

  // BSS Load IE channel utilization — API 30+ (Android 11+)
  // Returns Map<BSSID, utilization%>; empty map on older Android or if AP omits BSS Load IE
  static Future<Map<String, int>> channelUtilization() async {
    try {
      final raw = await _ch.invokeMethod<Map>('getChannelUtilization');
      if (raw == null) return {};
      return raw.map((k, v) => MapEntry(k.toString(), (v as num).toInt()));
    } catch (_) {
      return {};
    }
  }

  // Native BSSID-matched BSS Load IE for the connected AP — API 30+ (Android 11+)
  // Avoids Dart-side BSSID format mismatch by matching entirely within WifiManager.
  // Returns utilization% (0–100), or null if not available / AP omits BSS Load IE.
  static Future<int?> connectedChannelUtilization() async {
    try {
      final val = await _ch.invokeMethod<int>('getConnectedChannelUtilization');
      if (val == null || val < 0) return null;
      return val;
    } catch (_) {
      return null;
    }
  }
}

class WifiPage extends StatefulWidget {
  const WifiPage({super.key});

  @override
  State<WifiPage> createState() => _WifiPageState();
}

class _WifiPageState extends State<WifiPage> {
  String _ssid = '-';
  String _bssid = '';
  String _connectedSecurity = '';
  int? _rssi;
  int? _linkSpeedMbps;
  WiFiChannelWidth? _connectedChannelWidth;
  WiFiStandards _connectedStandard = WiFiStandards.unkown;
  int? _connectedFrequency;
  int? _estimatedMcs;
  List<WiFiAccessPoint> _nearbyNetworks = [];
  Map<String, int> _channelUtilizationMap = {};
  int? _connectedUtilPct;
  bool _isScanning = false;
  String? _scanError;

  final NetworkInfo _networkInfo = NetworkInfo();
  final FlutterInternetSignal _internetSignal = FlutterInternetSignal();
  Timer? _refreshTimer;

  @override
  void initState() {
    super.initState();
    _requestAndStart();
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    super.dispose();
  }

  Future<void> _requestAndStart() async {
    final status = await Permission.location.request();
    if (status.isGranted) {
      await _refresh();
      _refreshTimer = Timer.periodic(const Duration(seconds: 5), (_) => _refresh());
    } else {
      if (mounted) setState(() => _scanError = 'permission_denied');
    }
  }

  Future<void> _refresh() async {
    try {
      final ssid = await _networkInfo.getWifiName();
      final bssid = await _networkInfo.getWifiBSSID();
      final wifiInfo = await _internetSignal.getWifiSignalInfo();

      // Get frequency (API 21+) and standard (API 30+) from native WifiInfo
      final freqCode = await _NativeWifi.frequency();
      final standardCode = await _NativeWifi.wifiStandard();

      if (!mounted) return;
      setState(() {
        _ssid = ssid ?? 'Not connected';
        _bssid = bssid ?? '';
        _connectedSecurity = '';
        _rssi = wifiInfo?.dbm;
        _linkSpeedMbps = wifiInfo?.mbps;
        if (freqCode != null && freqCode > 0) _connectedFrequency = freqCode;
        if (standardCode != null && standardCode >= 0) {
          _connectedStandard = _decodeStandard(standardCode);
        }
      });
    } catch (e) {
      debugPrint('refresh error: $e');
    }
    await _scanNearby();

    // BSSID-match fallback: fills channel width / standard if native call failed
    _matchConnectedAp();

    // Estimate MCS once we have link speed + channel width
    if (mounted) {
      setState(() {
        _estimatedMcs = _estimateMcs(_linkSpeedMbps, _connectedChannelWidth, _connectedStandard);
      });
    }
  }

  Future<void> _scanNearby() async {
    if (_isScanning) return;
    if (mounted) setState(() { _isScanning = true; _scanError = null; });
    try {
      final can = await WiFiScan.instance.canStartScan(askPermissions: true);
      switch (can) {
        case CanStartScan.yes:
          await WiFiScan.instance.startScan();
        case CanStartScan.noLocationServiceDisabled:
          if (mounted) setState(() => _scanError = 'location_off');
          return;
        case CanStartScan.noLocationPermissionDenied:
        case CanStartScan.noLocationPermissionRequired:
        case CanStartScan.noLocationPermissionUpgradeAccuracy:
          if (mounted) setState(() => _scanError = 'permission_denied');
          return;
        case CanStartScan.notSupported:
          if (mounted) setState(() => _scanError = 'not_supported');
          return;
        default:
          if (mounted) setState(() => _scanError = 'failed');
          return;
      }
      final canGet = await WiFiScan.instance.canGetScannedResults(askPermissions: false);
      if (canGet == CanGetScannedResults.yes) {
        final networks = await WiFiScan.instance.getScannedResults();
        final utilMap = await _NativeWifi.channelUtilization();
        final connUtil = await _NativeWifi.connectedChannelUtilization();
        if (!mounted) return;
        setState(() {
          _nearbyNetworks = networks..sort((a, b) => b.level.compareTo(a.level));
          _channelUtilizationMap = utilMap;
          _connectedUtilPct = connUtil;
        });
      }
    } catch (e) {
      debugPrint('scan error: $e');
      if (mounted) setState(() => _scanError = 'failed');
    } finally {
      if (mounted) setState(() => _isScanning = false);
    }
  }

  // Fallback: find connected AP in scan results by BSSID to get channel width + standard
  void _matchConnectedAp() {
    if (_bssid.isEmpty || _bssid == '02:00:00:00:00:00') return;
    final target = _bssid.toLowerCase();
    for (final ap in _nearbyNetworks) {
      if (ap.bssid.toLowerCase() == target) {
        if (!mounted) return;
        setState(() {
          _connectedSecurity = _security(ap.capabilities);
          _connectedChannelWidth ??= ap.channelWidth;
          _connectedFrequency ??= ap.frequency;
          // Always use scan result standard so connected card matches nearby list
          // (WifiInfo.getWifiStandard = negotiated device standard; ScanResult = AP capability)
          _connectedStandard = ap.standard;
        });
        return;
      }
    }
  }

  // Decode native WifiInfo.getWifiStandard() int → WiFiStandards enum
  WiFiStandards _decodeStandard(int code) {
    switch (code) {
      case 1: return WiFiStandards.legacy;
      case 4: return WiFiStandards.n;
      case 5: return WiFiStandards.ac;
      case 6: return WiFiStandards.ax;
      case 7: return WiFiStandards.ad;
      default: return WiFiStandards.unkown;
    }
  }

  // Estimate MCS index from link speed + channel width + WiFi standard.
  // Searches 1–4 spatial streams against a standard rate table to find the closest match.
  int? _estimateMcs(int? mbps, WiFiChannelWidth? width, WiFiStandards standard) {
    if (mbps == null || width == null || width == WiFiChannelWidth.unkown) return null;
    final widthIdx = const {
      WiFiChannelWidth.mhz20: 0,
      WiFiChannelWidth.mhz40: 1,
      WiFiChannelWidth.mhz80: 2,
      WiFiChannelWidth.mhz80Plus80: 2,
      WiFiChannelWidth.mhz160: 3,
    }[width] ?? 0;
    // 1-stream Mbps per MCS index, columns: [20, 40, 80, 160] MHz
    const rates = [
      [6.5,  13.5,  29.3,  58.5],   // MCS 0  — BPSK 1/2
      [13.0, 27.0,  58.5,  117.0],  // MCS 1  — QPSK 1/2
      [19.5, 40.5,  87.8,  175.5],  // MCS 2  — QPSK 3/4
      [26.0, 54.0,  117.0, 234.0],  // MCS 3  — 16-QAM 1/2
      [39.0, 81.0,  175.5, 351.0],  // MCS 4  — 16-QAM 3/4
      [52.0, 108.0, 234.0, 468.0],  // MCS 5  — 64-QAM 2/3
      [58.5, 121.5, 263.3, 526.5],  // MCS 6  — 64-QAM 3/4
      [65.0, 135.0, 292.5, 585.0],  // MCS 7  — 64-QAM 5/6
      [78.0, 162.0, 351.0, 702.0],  // MCS 8  — 256-QAM 3/4
      [86.7, 180.0, 390.0, 780.0],  // MCS 9  — 256-QAM 5/6
      [129.0, 258.1, 540.4, 1080.9], // MCS 10 — 1024-QAM 3/4 (Wi-Fi 6)
      [143.4, 286.8, 600.4, 1201.0], // MCS 11 — 1024-QAM 5/6 (Wi-Fi 6)
    ];
    final maxMcs = standard == WiFiStandards.ax ? 11 : 9;
    int bestMcs = 0;
    double bestDiff = double.infinity;
    for (int streams = 1; streams <= 4; streams++) {
      for (int mcs = 0; mcs <= maxMcs; mcs++) {
        final diff = (rates[mcs][widthIdx] * streams - mbps).abs();
        if (diff < bestDiff) {
          bestDiff = diff;
          bestMcs = mcs;
        }
      }
    }
    return bestMcs;
  }

  // --- Helpers ---

  String _signalLabel(int? rssi) {
    if (rssi == null) return '-';
    if (rssi >= -50) return 'Excellent';
    if (rssi >= -60) return 'Good';
    if (rssi >= -70) return 'Fair';
    return 'Weak';
  }

  Color _signalColor(int? rssi) {
    if (rssi == null) return Colors.grey;
    if (rssi >= -50) return Colors.green;
    if (rssi >= -60) return const Color(0xFF4CAF50);
    if (rssi >= -70) return Colors.orange;
    return Colors.red;
  }

  IconData _signalIcon(int? rssi) {
    if (rssi == null) return Icons.signal_wifi_0_bar;
    if (rssi >= -50) return Icons.signal_wifi_4_bar;
    if (rssi >= -60) return Icons.network_wifi_3_bar;
    if (rssi >= -70) return Icons.network_wifi_2_bar;
    return Icons.network_wifi_1_bar;
  }

  String _linkQualityMessage(int? rssi, int? mbps) {
    if (rssi == null) return 'No signal data available.';
    if (rssi >= -50) return 'Excellent link quality — strong signal and high transmission rate.';
    if (rssi >= -60) return 'Good link quality — reliable connection.';
    if (rssi >= -70) return 'Fair link quality — acceptable for most tasks.';
    return 'Weak link quality — consider moving closer to the router.';
  }

  bool _isGoodQuality(int? rssi) => rssi != null && rssi >= -60;

  String _channel(int freq) {
    if (freq >= 2412 && freq <= 2484) return 'CH ${(freq - 2407) ~/ 5}';
    if (freq >= 5170 && freq <= 5825) return 'CH ${(freq - 5000) ~/ 5}';
    if (freq >= 5955) return 'CH ${(freq - 5955) ~/ 5 + 1}';
    return 'CH ?';
  }

  String _band(int freq) {
    if (freq < 3000) return '2.4 GHz';
    if (freq < 6000) return '5 GHz';
    return '6 GHz';
  }

  String _security(String cap) {
    if (cap.contains('WPA3')) return 'WPA3';
    if (cap.contains('WPA2')) return 'WPA2';
    if (cap.contains('WPA')) return 'WPA';
    if (cap.contains('WEP')) return 'WEP';
    return 'Open';
  }

  String _channelWidthLabel(WiFiChannelWidth? w) {
    switch (w) {
      case WiFiChannelWidth.mhz20: return '20 MHz';
      case WiFiChannelWidth.mhz40: return '40 MHz';
      case WiFiChannelWidth.mhz80: return '80 MHz';
      case WiFiChannelWidth.mhz160: return '160 MHz';
      case WiFiChannelWidth.mhz80Plus80: return '80+80 MHz';
      default: return '-';
    }
  }

  String _standardLabel(WiFiStandards s) {
    switch (s) {
      case WiFiStandards.legacy: return 'Wi-Fi 3';
      case WiFiStandards.n: return 'Wi-Fi 4';
      case WiFiStandards.ac: return 'Wi-Fi 5';
      case WiFiStandards.ax: return 'Wi-Fi 6';
      case WiFiStandards.ad: return 'Wi-Fi AD';
      default: return '-';
    }
  }

  String _modulationLabel(int? mcs) {
    if (mcs == null) return '-';
    const labels = ['BPSK', 'QPSK', 'QPSK', '16-QAM', '16-QAM', '64-QAM', '64-QAM', '64-QAM', '256-QAM', '256-QAM', '1024-QAM', '1024-QAM'];
    return mcs < labels.length ? labels[mcs] : '-';
  }

  String _utilizationLabel(int pct) {
    if (pct <= 25) return 'Low load';
    if (pct <= 50) return 'Moderate';
    if (pct <= 75) return 'High load';
    return 'Very busy';
  }

  Color _utilizationColor(int pct) {
    if (pct <= 25) return Colors.green;
    if (pct <= 50) return Colors.orange;
    if (pct <= 75) return Colors.deepOrange;
    return Colors.red;
  }

  String _apUtil(String bssid) {
    final lower = bssid.toLowerCase();
    for (final e in _channelUtilizationMap.entries) {
      if (e.key.toLowerCase() == lower) return ' • ${e.value}% util.';
    }
    return '';
  }

  // Banner shown when scanning cannot proceed
  Widget _buildScanErrorBanner() {
    String message;
    String actionLabel;
    VoidCallback action;

    switch (_scanError) {
      case 'location_off':
        message = 'Location Services are OFF. Enable them to scan Wi-Fi networks.';
        actionLabel = 'Open Settings';
        action = openAppSettings;
      case 'permission_denied':
        message = 'Location permission is required to scan nearby networks.';
        actionLabel = 'Grant Permission';
        action = () => Permission.location.request().then((_) => _refresh());
      case 'not_supported':
        message = 'Wi-Fi scanning is not supported on this device.';
        actionLabel = '';
        action = () {};
      default:
        message = 'Scan failed. Pull down to retry.';
        actionLabel = 'Retry';
        action = _refresh;
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.orange.shade50,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.orange.shade200),
      ),
      child: Row(
        children: [
          Icon(Icons.warning_amber_rounded, color: Colors.orange.shade700, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text(message, style: TextStyle(fontSize: 13, color: Colors.orange.shade900)),
          ),
          if (actionLabel.isNotEmpty) ...[
            const SizedBox(width: 8),
            TextButton(
              onPressed: action,
              child: Text(actionLabel, style: const TextStyle(fontSize: 12)),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final purple = theme.colorScheme.primary;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Wi-Fi Scanner'),
        centerTitle: true,
      ),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'CONNECTED NETWORK',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Colors.grey, letterSpacing: 1.0),
              ),
              const SizedBox(height: 8),
              Card(
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(_signalIcon(_rssi), color: purple, size: 22),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _ssid,
                                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                                ),
                                Row(
                                  children: [
                                    Text(
                                      _bssid.isNotEmpty && _bssid != '02:00:00:00:00:00'
                                          ? _bssid
                                          : 'BSSID unavailable',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: Colors.grey.shade500,
                                        fontFeatures: const [FontFeature.tabularFigures()],
                                      ),
                                    ),
                                    if (_connectedSecurity.isNotEmpty) ...[
                                      const SizedBox(width: 6),
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                        decoration: BoxDecoration(
                                          color: Colors.green.shade50,
                                          borderRadius: BorderRadius.circular(4),
                                          border: Border.all(color: Colors.green.shade300),
                                        ),
                                        child: Text(
                                          _connectedSecurity,
                                          style: TextStyle(
                                            fontSize: 10,
                                            color: Colors.green.shade800,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      // 2×2 metric grid — row 1: RSSI | MCS
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: _buildStatCard(
                              label: 'RSSI',
                              value: _rssi != null ? '$_rssi dBm' : '-',
                              sub: _signalLabel(_rssi),
                              subColor: _signalColor(_rssi),
                              bgColor: const Color(0xFFEEF0FF),
                              textColor: purple,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: _buildStatCard(
                              label: 'MCS (~est.)',
                              value: _estimatedMcs != null ? 'MCS $_estimatedMcs' : '-',
                              sub: _modulationLabel(_estimatedMcs),
                              subColor: Colors.deepOrange,
                              bgColor: const Color(0xFFFFF3E0),
                              textColor: Colors.deepOrange.shade700,
                              sub2: _linkSpeedMbps != null ? 'Link speed:  $_linkSpeedMbps Mbps' : null,
                              sub2Color: Colors.orange.shade800,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      // 2×2 metric grid — row 2: Channel Width | Ch. Utilization
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: _buildStatCard(
                              label: 'Channel Width',
                              value: _channelWidthLabel(_connectedChannelWidth),
                              sub: [
                                if (_connectedFrequency != null) _channel(_connectedFrequency!),
                                if (_connectedStandard != WiFiStandards.unkown) _standardLabel(_connectedStandard),
                              ].join(' • '),
                              subColor: Colors.teal,
                              bgColor: const Color(0xFFE0F2F1),
                              textColor: Colors.teal.shade700,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Builder(builder: (ctx) {
                              final util = _connectedUtilPct;
                              return _buildStatCard(
                                label: 'Ch. Utilization',
                                value: util != null ? '$util%' : 'N/A',
                                sub: util != null
                                    ? _utilizationLabel(util)
                                    : 'AP does not broadcast BSS Load IE',
                                subColor: util != null
                                    ? _utilizationColor(util)
                                    : Colors.grey.shade500,
                                bgColor: const Color(0xFFF3E5F5),
                                textColor: Colors.deepPurple.shade700,
                              );
                            }),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        decoration: BoxDecoration(
                          color: _isGoodQuality(_rssi) ? Colors.green.shade50 : Colors.orange.shade50,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: _isGoodQuality(_rssi) ? Colors.green.shade200 : Colors.orange.shade200,
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              _isGoodQuality(_rssi) ? Icons.check_circle : Icons.warning_amber_rounded,
                              color: _isGoodQuality(_rssi) ? Colors.green : Colors.orange,
                              size: 18,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _linkQualityMessage(_rssi, _linkSpeedMbps),
                                style: TextStyle(
                                  fontSize: 13,
                                  color: _isGoodQuality(_rssi) ? Colors.green.shade800 : Colors.orange.shade800,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              const SizedBox(height: 24),

              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'NEARBY NETWORKS',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Colors.grey, letterSpacing: 1.0),
                    ),
                  ),
                  if (_isScanning)
                    const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                  else
                    Text('${_nearbyNetworks.length} found', style: const TextStyle(fontSize: 12, color: Colors.grey)),
                ],
              ),
              const SizedBox(height: 8),

              if (_scanError != null) _buildScanErrorBanner(),

              Card(
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                child: _nearbyNetworks.isEmpty && !_isScanning
                    ? const Padding(
                        padding: EdgeInsets.all(24),
                        child: Center(child: Text('No networks found')),
                      )
                    : ListView.separated(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        itemCount: _nearbyNetworks.length,
                        separatorBuilder: (_, _) => const Divider(height: 1, indent: 56),
                        itemBuilder: (context, i) {
                          final ap = _nearbyNetworks[i];
                          final rssi = ap.level;
                          return ListTile(
                            leading: Icon(_signalIcon(rssi), color: _signalColor(rssi)),
                            title: Text(
                              ap.ssid.isEmpty ? '(Hidden)' : ap.ssid,
                              style: const TextStyle(fontWeight: FontWeight.w600),
                            ),
                            subtitle: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '${_channel(ap.frequency)} • ${_band(ap.frequency)} • ${_security(ap.capabilities)}',
                                  style: const TextStyle(fontSize: 12),
                                ),
                                Text(
                                  '${_standardLabel(ap.standard)} • ${_channelWidthLabel(ap.channelWidth)}${_apUtil(ap.bssid)}',
                                  style: TextStyle(fontSize: 11, color: Colors.grey.shade500),
                                ),
                                Text(
                                  ap.bssid,
                                  style: TextStyle(
                                    fontSize: 10,
                                    color: Colors.grey.shade400,
                                    fontFeatures: const [FontFeature.tabularFigures()],
                                  ),
                                ),
                              ],
                            ),
                            isThreeLine: true,
                            trailing: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                Text('$rssi dBm', style: const TextStyle(fontWeight: FontWeight.bold)),
                                Text(
                                  _signalLabel(rssi),
                                  style: TextStyle(fontSize: 12, color: _signalColor(rssi), fontWeight: FontWeight.w600),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStatCard({
    required String label,
    required String value,
    required String sub,
    required Color subColor,
    required Color bgColor,
    required Color textColor,
    String? sub2,
    Color? sub2Color,
  }) =>
      Container(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
        decoration: BoxDecoration(color: bgColor, borderRadius: BorderRadius.circular(12)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: const TextStyle(fontSize: 11, color: Colors.grey)),
            const SizedBox(height: 4),
            Text(value, style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: textColor)),
            if (sub.isNotEmpty)
              Text(sub, style: TextStyle(fontSize: 11, color: subColor, fontWeight: FontWeight.w600)),
            if (sub2 != null && sub2.isNotEmpty)
              Text(sub2, style: TextStyle(fontSize: 11, color: sub2Color ?? subColor, fontWeight: FontWeight.w600)),
          ],
        ),
      );
}
