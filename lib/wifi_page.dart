import 'dart:async';
import 'package:flutter/material.dart';
import 'package:network_info_plus/network_info_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:flutter_internet_signal/flutter_internet_signal.dart';
import 'package:wifi_scan/wifi_scan.dart';

class WifiPage extends StatefulWidget {
  const WifiPage({super.key});

  @override
  State<WifiPage> createState() => _WifiPageState();
}

class _WifiPageState extends State<WifiPage> {
  String _ssid = '-';
  int? _rssi;
  int? _linkSpeedMbps;
  List<WiFiAccessPoint> _nearbyNetworks = [];
  bool _isScanning = false;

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
    }
  }

  Future<void> _refresh() async {
    try {
      final ssid = await _networkInfo.getWifiName();
      final wifiInfo = await _internetSignal.getWifiSignalInfo();
      if (!mounted) return;
      setState(() {
        _ssid = ssid ?? 'Not connected';
        _rssi = wifiInfo?.dbm;
        _linkSpeedMbps = wifiInfo?.mbps;
      });
    } catch (e) {
      debugPrint('refresh error: $e');
    }
    await _scanNearby();
  }

  Future<void> _scanNearby() async {
    if (_isScanning) return;
    if (mounted) setState(() => _isScanning = true);
    try {
      final can = await WiFiScan.instance.canStartScan(askPermissions: true);
      if (can == CanStartScan.yes) await WiFiScan.instance.startScan();
      final canGet = await WiFiScan.instance.canGetScannedResults(askPermissions: false);
      if (canGet == CanGetScannedResults.yes) {
        final networks = await WiFiScan.instance.getScannedResults();
        if (!mounted) return;
        setState(() {
          _nearbyNetworks = networks..sort((a, b) => b.level.compareTo(a.level));
        });
      }
    } catch (e) {
      debugPrint('scan error: $e');
    } finally {
      if (mounted) setState(() => _isScanning = false);
    }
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

  // Channel number from frequency (MHz)
  String _channel(int freq) {
    if (freq >= 2412 && freq <= 2484) return 'CH ${(freq - 2407) ~/ 5}';
    if (freq >= 5170 && freq <= 5825) return 'CH ${(freq - 5000) ~/ 5}';
    if (freq >= 5955) return 'CH ${(freq - 5955) ~/ 5 + 1}';
    return 'CH ?';
  }

  // Band from frequency
  String _band(int freq) {
    if (freq < 3000) return '2.4 GHz';
    if (freq < 6000) return '5 GHz';
    return '6 GHz';
  }

  // Security from capabilities string
  String _security(String cap) {
    if (cap.contains('WPA3')) return 'WPA3';
    if (cap.contains('WPA2')) return 'WPA2';
    if (cap.contains('WPA')) return 'WPA';
    if (cap.contains('WEP')) return 'WEP';
    return 'Open';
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
              // --- Connected Network ---
              const Text(
                'CONNECTED NETWORK',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: Colors.grey,
                  letterSpacing: 1.0,
                ),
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
                            child: Text(
                              _ssid,
                              style: const TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      Row(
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
                              label: 'Link Speed',
                              value: _linkSpeedMbps != null ? '$_linkSpeedMbps Mbps' : '-',
                              sub: '',
                              subColor: Colors.purple,
                              bgColor: const Color(0xFFF3EEFF),
                              textColor: Colors.purple,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        decoration: BoxDecoration(
                          color: _isGoodQuality(_rssi)
                              ? Colors.green.shade50
                              : Colors.orange.shade50,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: _isGoodQuality(_rssi)
                                ? Colors.green.shade200
                                : Colors.orange.shade200,
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              _isGoodQuality(_rssi)
                                  ? Icons.check_circle
                                  : Icons.warning_amber_rounded,
                              color: _isGoodQuality(_rssi) ? Colors.green : Colors.orange,
                              size: 18,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _linkQualityMessage(_rssi, _linkSpeedMbps),
                                style: TextStyle(
                                  fontSize: 13,
                                  color: _isGoodQuality(_rssi)
                                      ? Colors.green.shade800
                                      : Colors.orange.shade800,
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

              // --- Nearby Networks ---
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      'NEARBY NETWORKS',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Colors.grey,
                        letterSpacing: 1.0,
                      ),
                    ),
                  ),
                  if (_isScanning)
                    const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  else
                    Text(
                      '${_nearbyNetworks.length} found',
                      style: const TextStyle(fontSize: 12, color: Colors.grey),
                    ),
                ],
              ),
              const SizedBox(height: 8),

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
                            subtitle: Text(
                              '${_channel(ap.frequency)} • ${_band(ap.frequency)} • ${_security(ap.capabilities)}',
                              style: const TextStyle(fontSize: 12),
                            ),
                            trailing: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.end,
                              children: [
                                Text(
                                  '$rssi dBm',
                                  style: const TextStyle(fontWeight: FontWeight.bold),
                                ),
                                Text(
                                  _signalLabel(rssi),
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: _signalColor(rssi),
                                    fontWeight: FontWeight.w600,
                                  ),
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
  }) =>
      Container(
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: const TextStyle(fontSize: 12, color: Colors.grey)),
            const SizedBox(height: 4),
            Text(
              value,
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.bold,
                color: textColor,
              ),
            ),
            if (sub.isNotEmpty)
              Text(sub, style: TextStyle(fontSize: 12, color: subColor, fontWeight: FontWeight.w600)),
          ],
        ),
      );
}
