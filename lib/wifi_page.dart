import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:wifi_scan/wifi_scan.dart';
import 'guide.dart';
import 'mcs.dart';
import 'wifi_link.dart';

// Per-AP details that wifi_scan does not expose (getScanDetails in MainActivity.kt)
typedef _ScanDetail = ({int? util, int? standard, int? width});

// Platform channel for ScanResult fields that no Flutter package exposes.
// Returns empty / null gracefully on any API-level or permission failure.
class _NativeWifi {
  static const _ch = MethodChannel('com.example.my_first_app/wifi');

  // BSS Load channel utilization (%), raw Wi-Fi standard and channel width
  // code of every scanned AP, keyed by lower-case BSSID. Android 11+; empty before.
  static Future<Map<String, _ScanDetail>> scanDetails() async {
    try {
      final raw = await _ch.invokeMapMethod<String, Object?>('getScanDetails');
      if (raw == null) return {};
      int? atLeast(Object? v, int min) => v is int && v >= min ? v : null;
      return {
        for (final e in raw.entries)
          if (e.value case final Map d)
            e.key: (
              util: atLeast(d['util'], 0),
              standard: atLeast(d['standard'], 1), // 0 = unknown
              width: atLeast(d['width'], 0), // 0 = 20 MHz
            ),
      };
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
  // False while another tab is shown or the app is in the background
  final bool active;
  const WifiPage({super.key, this.active = true});

  @override
  State<WifiPage> createState() => _WifiPageState();
}

class _WifiPageState extends State<WifiPage> {
  LinkSample? _link; // the connected link, refreshed every 5 s
  bool _linkRead = false;
  int? _sdkInt;

  // The connected AP as found in the scan results (matched by BSSID)
  String? _apBssid;
  String _connectedSecurity = '';
  int? _apStandardCode;
  int? _apWidthCode;

  McsEstimate? _mcs;
  List<WiFiAccessPoint> _nearbyNetworks = [];
  Map<String, _ScanDetail> _scanDetails = {};
  int? _connectedUtilPct;
  DateTime? _resultsAt; // when fresh scan results last arrived
  DateTime? _lastScanRequest;
  int _scanRequestId = 0;
  bool _isScanning = false;
  String? _scanError;
  bool _permissionGranted = false;

  final LinkSampler _sampler = LinkSampler();
  Timer? _linkTimer;
  Timer? _scanTimer;
  StreamSubscription<List<WiFiAccessPoint>>? _scanSub;

  // Android lets a foreground app start only 4 scans in 2 minutes
  static const _scanInterval = Duration(seconds: 30);

  @override
  void initState() {
    super.initState();
    androidSdkInt().then((sdk) {
      if (mounted) setState(() => _sdkInt = sdk);
    });
    _requestPermission();
  }

  @override
  void didUpdateWidget(WifiPage old) {
    super.didUpdateWidget(old);
    if (widget.active == old.active) return;
    widget.active ? _start() : _stop();
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  Future<void> _requestPermission() async {
    final status = await Permission.location.request();
    if (!mounted) return;
    _permissionGranted = status.isGranted;
    if (!_permissionGranted) {
      setState(() => _scanError = 'permission_denied');
      return;
    }
    if (_scanError == 'permission_denied') setState(() => _scanError = null);
    if (widget.active) _start();
  }

  // While the tab is visible: the connected link every 5 s, a scan request
  // every 30 s, and the list updates whenever Android delivers scan results.
  void _start() {
    if (!_permissionGranted) return;
    _stop();
    _scanSub = WiFiScan.instance.onScannedResultsAvailable.listen(
      _onScanResults,
      onError: (Object e) => debugPrint('scan results error: $e'),
    );
    _refreshLink();
    _loadCachedResults();
    _requestScan();
    _linkTimer = Timer.periodic(const Duration(seconds: 5), (_) => _refreshLink());
    _scanTimer = Timer.periodic(_scanInterval, (_) => _requestScan());
  }

  void _stop() {
    _linkTimer?.cancel();
    _scanTimer?.cancel();
    _scanSub?.cancel();
    _linkTimer = null;
    _scanTimer = null;
    _scanSub = null;
  }

  Future<void> _refreshLink() async {
    final link = await _sampler.read();
    if (!mounted) return;
    setState(() {
      _link = link;
      _linkRead = true;
    });
    _updateConnectedAp();
  }

  Future<void> _pullToRefresh() async {
    await _refreshLink();
    await _requestScan(force: true);
  }

  // Asks Android for a new scan; the results arrive on onScannedResultsAvailable.
  // Requests over the throttle limit are refused and the list keeps the last results.
  Future<void> _requestScan({bool force = false}) async {
    final last = _lastScanRequest;
    if (!force && last != null && DateTime.now().difference(last) < _scanInterval) return;
    _lastScanRequest = DateTime.now();
    try {
      final can = await WiFiScan.instance.canStartScan(askPermissions: false);
      if (!mounted) return;
      final error = switch (can) {
        CanStartScan.yes => null,
        CanStartScan.noLocationServiceDisabled => 'location_off',
        CanStartScan.noLocationPermissionDenied ||
        CanStartScan.noLocationPermissionRequired ||
        CanStartScan.noLocationPermissionUpgradeAccuracy =>
          'permission_denied',
        CanStartScan.notSupported => 'not_supported',
        _ => 'failed',
      };
      setState(() => _scanError = error);
      if (error != null) return;

      final started = await WiFiScan.instance.startScan();
      if (!mounted) return;
      final id = ++_scanRequestId;
      setState(() => _isScanning = started);
      // Stop the spinner if Android never delivers the results
      if (started) {
        Future.delayed(const Duration(seconds: 10), () {
          if (mounted && _isScanning && _scanRequestId == id) {
            setState(() => _isScanning = false);
          }
        });
      }
    } catch (e) {
      debugPrint('scan error: $e');
      if (mounted) {
        setState(() {
          _scanError = 'failed';
          _isScanning = false;
        });
      }
    }
  }

  // Shows whatever Android already has, so the list is not empty on start
  Future<void> _loadCachedResults() async {
    try {
      final can = await WiFiScan.instance.canGetScannedResults(askPermissions: false);
      if (can != CanGetScannedResults.yes) return;
      await _onScanResults(await WiFiScan.instance.getScannedResults(), fresh: false);
    } catch (e) {
      debugPrint('cached results error: $e');
    }
  }

  Future<void> _onScanResults(List<WiFiAccessPoint> results, {bool fresh = true}) async {
    final details = await _NativeWifi.scanDetails();
    final connectedUtil = await _NativeWifi.connectedChannelUtilization();
    if (!mounted) return;
    setState(() {
      _nearbyNetworks = List.of(results)..sort((a, b) => b.level.compareTo(a.level));
      _scanDetails = details;
      _connectedUtilPct = connectedUtil;
      if (fresh) {
        _resultsAt = DateTime.now();
        _isScanning = false;
      }
    });
    _updateConnectedAp();
  }

  // The connected AP's security, standard and channel width come from its
  // scan result. They are kept while the AP is briefly missing from the list.
  void _updateConnectedAp() {
    final bssid = _link?.bssid;
    WiFiAccessPoint? ap;
    if (bssid != null) {
      for (final a in _nearbyNetworks) {
        if (a.bssid.toLowerCase() == bssid) {
          ap = a;
          break;
        }
      }
    }
    setState(() {
      if (ap != null) {
        _apBssid = bssid;
        _connectedSecurity = _security(ap.capabilities);
        _apStandardCode = _standardCodeOf(ap);
        _apWidthCode = _widthCodeOf(ap);
      } else if (bssid != _apBssid) {
        _apBssid = null;
        _connectedSecurity = '';
        _apStandardCode = null;
        _apWidthCode = null;
      }
      _mcs = _estimateMcs();
    });
  }

  // Raw codes from getScanDetails when available: wifi_scan has no Wi-Fi 7
  // or 320 MHz
  int? _standardCodeOf(WiFiAccessPoint ap) =>
      _scanDetails[ap.bssid.toLowerCase()]?.standard ??
      switch (ap.standard) {
        WiFiStandards.legacy => 1,
        WiFiStandards.n => 4,
        WiFiStandards.ac => 5,
        WiFiStandards.ax => 6,
        WiFiStandards.ad => 7,
        WiFiStandards.unkown => null,
      };

  int? _widthCodeOf(WiFiAccessPoint ap) =>
      _scanDetails[ap.bssid.toLowerCase()]?.width ??
      switch (ap.channelWidth) {
        WiFiChannelWidth.mhz20 => 0,
        WiFiChannelWidth.mhz40 => 1,
        WiFiChannelWidth.mhz80 => 2,
        WiFiChannelWidth.mhz160 => 3,
        WiFiChannelWidth.mhz80Plus80 => 4,
        _ => null,
      };

  // Work out MCS / streams / guard interval from the link speed with the
  // 802.11 rate formula (see mcs.dart).
  McsEstimate? _estimateMcs() {
    final link = _link;
    final mbps = link?.linkMbps;
    // Legacy 802.11a/b/g links have no MCS
    if (link == null || mbps == null || link.standardCode == 1) return null;
    return estimateMcs(
      mbps,
      negotiated: _phy(link.standardCode),
      apPhy: _phy(_apStandardCode),
      apWidthMhz: channelWidthMhz(_apWidthCode),
      frequencyMhz: link.frequencyMhz,
    );
  }

  Phy? _phy(int? standardCode) => switch (standardCode) {
        4 => Phy.ht,
        5 => Phy.vht,
        6 => Phy.he,
        8 => Phy.eht,
        _ => null,
      };

  String _streamsLabel(int n) => '$n stream${n > 1 ? 's' : ''}';

  String? _mcsDetails() {
    final mcs = _mcs;
    final mbps = _link?.linkMbps;
    final lines = [
      if (mbps != null) 'Link speed:  $mbps Mbps',
      if (mcs != null) '${phyLabel(mcs.best.phy)} · ${mcs.best.widthMhz} MHz · ${mcs.best.giUs} µs GI',
      if (mcs?.alternative case final alt?) 'or MCS ${alt.mcs} × ${_streamsLabel(alt.streams)}',
    ];
    return lines.isEmpty ? null : lines.join('\n');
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

  String _linkQualityMessage(int? rssi) {
    if (rssi == null) return 'No signal data available.';
    if (rssi >= -50) return 'Excellent link quality — strong signal and high transmission rate.';
    if (rssi >= -60) return 'Good link quality — reliable connection.';
    if (rssi >= -70) return 'Fair link quality — acceptable for most tasks.';
    return 'Weak link quality — consider moving closer to the router.';
  }

  bool _isGoodQuality(int? rssi) => rssi != null && rssi >= -60;

  String _channelText(int frequencyMhz) => 'CH ${wifiChannel(frequencyMhz) ?? '?'}';

  String _security(String cap) {
    if (cap.contains('WPA3')) return 'WPA3';
    if (cap.contains('WPA2')) return 'WPA2';
    if (cap.contains('WPA')) return 'WPA';
    if (cap.contains('WEP')) return 'WEP';
    return 'Open';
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

  // Why the connected AP has no utilization value
  String _noUtilizationReason() {
    if (_link == null) return 'Not connected';
    final sdk = _sdkInt;
    if (sdk != null && sdk < 30) return 'Needs Android 11+';
    return 'AP does not broadcast BSS Load IE';
  }

  String _apUtil(WiFiAccessPoint ap) {
    final util = _scanDetails[ap.bssid.toLowerCase()]?.util;
    return util == null ? '' : ' • $util% util.';
  }

  String _resultsAge() {
    final at = _resultsAt;
    if (at == null) return '';
    final s = DateTime.now().difference(at).inSeconds;
    if (s < 5) return ' · just now';
    return s < 60 ? ' · ${s}s ago' : ' · ${s ~/ 60} min ago';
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
        action = _requestPermission;
      case 'not_supported':
        message = 'Wi-Fi scanning is not supported on this device.';
        actionLabel = '';
        action = () {};
      default:
        message = 'Scan failed. Pull down to retry.';
        actionLabel = 'Retry';
        action = _pullToRefresh;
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
    final link = _link;
    final rssi = link?.rssi;
    final ssid = !_linkRead
        ? '-'
        : link == null
            ? 'Not connected'
            : link.ssid ?? 'Unknown SSID';
    final frequency = link?.frequencyMhz;
    final standard = wifiStandardLabel(_apStandardCode ?? link?.standardCode);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Wi-Fi Scanner'),
        centerTitle: true,
        actions: const [GuideButton(GuideTopic.scanner)],
      ),
      body: RefreshIndicator(
        onRefresh: _pullToRefresh,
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
                          Icon(_signalIcon(rssi), color: purple, size: 22),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  ssid,
                                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                                ),
                                Row(
                                  children: [
                                    Text(
                                      link?.bssid ?? 'BSSID unavailable',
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
                              value: rssi != null ? '$rssi dBm' : '-',
                              sub: _signalLabel(rssi),
                              subColor: _signalColor(rssi),
                              bgColor: const Color(0xFFEEF0FF),
                              textColor: purple,
                              info: kRssiInfo,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: _buildStatCard(
                              label: 'MCS (~est.)',
                              value: _mcs != null
                                  ? '${_mcs!.exact ? '' : '≈ '}MCS ${_mcs!.best.mcs}'
                                  : '-',
                              sub: _mcs != null
                                  ? '${_mcs!.best.modulation} · ${_streamsLabel(_mcs!.best.streams)}'
                                  : '-',
                              subColor: Colors.deepOrange,
                              bgColor: const Color(0xFFFFF3E0),
                              textColor: Colors.deepOrange.shade700,
                              sub2: _mcsDetails(),
                              sub2Color: Colors.orange.shade800,
                              info: kMcsInfo,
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
                              value: channelWidthLabel(_apWidthCode) ?? '-',
                              sub: [
                                if (frequency != null) _channelText(frequency),
                                ?standard,
                              ].join(' • '),
                              subColor: Colors.teal,
                              bgColor: const Color(0xFFE0F2F1),
                              textColor: Colors.teal.shade700,
                              info: kChannelWidthInfo,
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
                                    : _noUtilizationReason(),
                                subColor: util != null
                                    ? _utilizationColor(util)
                                    : Colors.grey.shade500,
                                bgColor: const Color(0xFFF3E5F5),
                                textColor: Colors.deepPurple.shade700,
                                info: kUtilizationInfo,
                              );
                            }),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                        decoration: BoxDecoration(
                          color: _isGoodQuality(rssi) ? Colors.green.shade50 : Colors.orange.shade50,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: _isGoodQuality(rssi) ? Colors.green.shade200 : Colors.orange.shade200,
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              _isGoodQuality(rssi) ? Icons.check_circle : Icons.warning_amber_rounded,
                              color: _isGoodQuality(rssi) ? Colors.green : Colors.orange,
                              size: 18,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                _linkQualityMessage(rssi),
                                style: TextStyle(
                                  fontSize: 13,
                                  color: _isGoodQuality(rssi) ? Colors.green.shade800 : Colors.orange.shade800,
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
                    Text(
                      '${_nearbyNetworks.length} found${_resultsAge()}',
                      style: const TextStyle(fontSize: 12, color: Colors.grey),
                    ),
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
                                  '${_channelText(ap.frequency)} • ${wifiBand(ap.frequency) ?? '?'} • ${_security(ap.capabilities)}',
                                  style: const TextStyle(fontSize: 12),
                                ),
                                Text(
                                  '${wifiStandardLabel(_standardCodeOf(ap)) ?? '-'} • '
                                  '${channelWidthLabel(_widthCodeOf(ap)) ?? '-'}${_apUtil(ap)}',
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
    required MetricInfo info, // shown when the card is tapped
    String? sub2,
    Color? sub2Color,
  }) =>
      Material(
        color: bgColor,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => showMetricInfo(context, info),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(label, style: const TextStyle(fontSize: 11, color: Colors.grey)),
                    ),
                    Icon(Icons.info_outline, size: 14, color: Colors.grey.shade500),
                  ],
                ),
                const SizedBox(height: 4),
                Text(value, style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: textColor)),
                if (sub.isNotEmpty)
                  Text(sub, style: TextStyle(fontSize: 11, color: subColor, fontWeight: FontWeight.w600)),
                if (sub2 != null && sub2.isNotEmpty)
                  Text(sub2, style: TextStyle(fontSize: 11, color: sub2Color ?? subColor, fontWeight: FontWeight.w600)),
              ],
            ),
          ),
        ),
      );
}
