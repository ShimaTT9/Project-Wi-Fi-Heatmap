import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/material.dart';

enum _Phase { idle, ping, download, upload, done, error }

class SpeedTestPage extends StatefulWidget {
  const SpeedTestPage({super.key});

  @override
  State<SpeedTestPage> createState() => _SpeedTestPageState();
}

class _SpeedTestPageState extends State<SpeedTestPage> {
  double _downloadMbps = 0;
  double _uploadMbps = 0;
  int? _pingMs;
  int? _jitterMs;

  int? _pingMin;
  int? _pingMax;
  double? _downloadMin;
  double? _downloadMax;
  double? _uploadMin;
  double? _uploadMax;

  bool _isTesting = false;
  bool _isPinging = false;
  double _progress = 0;
  _Phase _phase = _Phase.idle;
  Timer? _pingTimer;
  final HttpClient _pingClient = HttpClient();

  static const _host = 'speed.cloudflare.com';

  @override
  void initState() {
    super.initState();
    _measureLivePing();
    _pingTimer = Timer.periodic(
      const Duration(milliseconds: 1500),
      (_) => _measureLivePing(),
    );
  }

  @override
  void dispose() {
    _pingTimer?.cancel();
    _pingClient.close(force: true);
    super.dispose();
  }

  // ── Live ping ────────────────────────────────────────────────────────────

  Future<void> _measureLivePing() async {
    if (_isTesting || _isPinging) return;
    if (mounted) setState(() => _isPinging = true);
    try {
      final sw = Stopwatch()..start();
      final req = await _pingClient.getUrl(
        Uri.https(_host, '/__down', {'bytes': '0'}),
      );
      final res = await req.close();
      await res.drain<void>();
      sw.stop();
      final ms = sw.elapsedMilliseconds;
      if (mounted) {
        setState(() {
          _pingMs = ms;
          if (_pingMin == null || ms < _pingMin!) _pingMin = ms;
          if (_pingMax == null || ms > _pingMax!) _pingMax = ms;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _pingMs = null);
    } finally {
      if (mounted) setState(() => _isPinging = false);
    }
  }

  // ── Speed test phases ────────────────────────────────────────────────────

  // 16 samples (skip first for TCP+TLS warmup), reports median + jitter
  Future<({int? median, int? jitter})> _runPing() async {
    final client = HttpClient();
    final latencies = <int>[];
    try {
      for (int i = 0; i < 17; i++) {
        try {
          final sw = Stopwatch()..start();
          final req = await client.getUrl(
            Uri.https(_host, '/__down', {'bytes': '0'}),
          );
          final res = await req.close();
          await res.drain<void>();
          sw.stop();
          if (i > 0) latencies.add(sw.elapsedMilliseconds);
        } catch (_) {}
      }
    } finally {
      client.close();
    }
    if (latencies.isEmpty) return (median: null, jitter: null);

    // Jitter = mean absolute difference between consecutive samples (insertion order)
    int jitterSum = 0;
    for (int i = 1; i < latencies.length; i++) {
      jitterSum += (latencies[i] - latencies[i - 1]).abs();
    }
    final jitter = latencies.length > 1 ? jitterSum ~/ (latencies.length - 1) : 0;

    final sorted = List.of(latencies)..sort();
    return (median: sorted[sorted.length ~/ 2], jitter: jitter);
  }

  // ── Parallel stream helpers ───────────────────────────────────────────────

  // Adaptive payload: scale up streams + size based on warmup speed
  ({int streams, int bytes}) _adaptiveParams(double warmupMbps) {
    if (warmupMbps < 10) return (streams: 4, bytes: 1000000);
    if (warmupMbps < 50) return (streams: 4, bytes: 5000000);
    if (warmupMbps < 200) return (streams: 6, bytes: 10000000);
    return (streams: 8, bytes: 25000000);
  }

  // Trimmed mean: drop highest + lowest when ≥ 3 samples
  double _trimmedMean(List<double> values) {
    if (values.length <= 2) return values.reduce((a, b) => a + b) / values.length;
    final sorted = List.of(values)..sort();
    final trimmed = sorted.sublist(1, sorted.length - 1);
    return trimmed.reduce((a, b) => a + b) / trimmed.length;
  }

  Future<double> _parallelDownloadRound(int streams, int bytesPerStream) async {
    final sw = Stopwatch()..start();
    final futures = List.generate(streams, (_) async {
      final client = HttpClient();
      try {
        final req = await client.getUrl(
          Uri.parse('https://$_host/__down?bytes=$bytesPerStream'),
        );
        final res = await req.close();
        int received = 0;
        await for (final chunk in res) {
          received += chunk.length;
        }
        return received;
      } finally {
        client.close();
      }
    });
    final results = await Future.wait(futures);
    sw.stop();
    final totalBytes = results.fold<int>(0, (a, b) => a + b);
    final secs = sw.elapsedMilliseconds / 1000;
    return (totalBytes * 8) / (secs * 1e6);
  }

  Future<double> _parallelUploadRound(int streams, int bytesPerStream) async {
    final data = Uint8List(bytesPerStream);
    final sw = Stopwatch()..start();
    final futures = List.generate(streams, (_) async {
      final client = HttpClient();
      try {
        final req = await client.postUrl(Uri.parse('https://$_host/__up'));
        req.headers.set(HttpHeaders.contentTypeHeader, 'application/octet-stream');
        req.contentLength = bytesPerStream;
        req.add(data);
        await req.flush();
        final res = await req.close();
        await res.drain<void>();
        return bytesPerStream;
      } finally {
        client.close();
      }
    });
    final results = await Future.wait(futures);
    sw.stop();
    final totalBytes = results.fold<int>(0, (a, b) => a + b);
    final secs = sw.elapsedMilliseconds / 1000;
    return (totalBytes * 8) / (secs * 1e6);
  }

  Future<double> _runDownload() async {
    final warmupMbps = await _parallelDownloadRound(1, 1000000);
    final params = _adaptiveParams(warmupMbps);

    const rounds = 4;
    final roundSpeeds = <double>[];

    for (int i = 0; i < rounds; i++) {
      if (!mounted) break;
      final mbps = await _parallelDownloadRound(params.streams, params.bytes);
      roundSpeeds.add(mbps);

      if (mounted) {
        setState(() {
          _downloadMbps = _trimmedMean(roundSpeeds);
          _progress = (i + 1) / rounds;
          _downloadMin = roundSpeeds.reduce(min);
          _downloadMax = roundSpeeds.reduce(max);
        });
      }
    }
    return _trimmedMean(roundSpeeds);
  }

  Future<double> _runUpload() async {
    final warmupMbps = await _parallelUploadRound(1, 1000000);
    final params = _adaptiveParams(warmupMbps);

    const rounds = 4;
    final roundSpeeds = <double>[];

    for (int i = 0; i < rounds; i++) {
      if (!mounted) break;
      final mbps = await _parallelUploadRound(params.streams, params.bytes);
      roundSpeeds.add(mbps);

      if (mounted) {
        setState(() {
          _uploadMbps = _trimmedMean(roundSpeeds);
          _progress = (i + 1) / rounds;
          _uploadMin = roundSpeeds.reduce(min);
          _uploadMax = roundSpeeds.reduce(max);
        });
      }
    }
    return _trimmedMean(roundSpeeds);
  }

  Future<void> _startTest() async {
    setState(() {
      _downloadMbps = 0;
      _uploadMbps = 0;
      _pingMs = null;
      _jitterMs = null;
      _pingMin = null;
      _pingMax = null;
      _downloadMin = null;
      _downloadMax = null;
      _uploadMin = null;
      _uploadMax = null;
      _progress = 0;
      _isTesting = true;
      _phase = _Phase.ping;
    });
    try {
      final pingResult = await _runPing();
      if (!mounted) return;
      setState(() {
        _pingMs = pingResult.median;
        _jitterMs = pingResult.jitter;
        _pingMin = pingResult.median;
        _pingMax = pingResult.median;
        _phase = _Phase.download;
        _progress = 0;
      });

      final dl = await _runDownload();
      if (!mounted) return;
      setState(() {
        _downloadMbps = dl;
        _phase = _Phase.upload;
        _progress = 0;
      });

      final ul = await _runUpload();
      if (!mounted) return;
      setState(() {
        _uploadMbps = ul;
        _phase = _Phase.done;
      });
    } catch (e) {
      debugPrint('speed test error: $e');
      if (!mounted) return;
      setState(() => _phase = _Phase.error);
    } finally {
      if (mounted) setState(() => _isTesting = false);
    }
  }

  // ── Helpers ───────────────────────────────────────────────────────────────

  String _phaseLabel() => switch (_phase) {
        _Phase.idle => 'Tap to start',
        _Phase.ping => 'Measuring ping…',
        _Phase.download => 'Downloading…',
        _Phase.upload => 'Uploading…',
        _Phase.done => 'Test complete',
        _Phase.error => 'Test failed — tap to retry',
      };

  String _pingLabel(int? ms) {
    if (ms == null) return '-';
    if (ms <= 20) return 'Excellent';
    if (ms <= 50) return 'Good';
    if (ms <= 100) return 'Fair';
    return 'Poor';
  }

  Color _pingColor(int? ms) {
    if (ms == null) return Colors.grey;
    if (ms <= 20) return Colors.green;
    if (ms <= 50) return Colors.lightGreen;
    if (ms <= 100) return Colors.orange;
    return Colors.red;
  }

  String _speedQuality(double mbps, {required bool download}) {
    if (mbps <= 0) return '';
    if (download) {
      if (mbps < 5) return 'Poor — basic browsing only';
      if (mbps < 25) return 'Fair — HD streaming possible';
      if (mbps < 100) return 'Good — 4K & multiple devices';
      return 'Excellent — very fast connection';
    } else {
      if (mbps < 2) return 'Poor — video calls may struggle';
      if (mbps < 10) return 'Fair — standard uploads';
      if (mbps < 50) return 'Good — fast uploads';
      return 'Excellent — very fast upload';
    }
  }

  Color _speedQualityColor(double mbps, {required bool download}) {
    if (mbps <= 0) return Colors.grey;
    final thresholds = download ? [5.0, 25.0, 100.0] : [2.0, 10.0, 50.0];
    if (mbps < thresholds[0]) return Colors.red;
    if (mbps < thresholds[1]) return Colors.orange;
    return Colors.green;
  }

  // ── Build ─────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final purple = theme.colorScheme.primary;
    final hasDownloadStats = _downloadMin != null;
    final hasUploadStats = _uploadMin != null;

    return Scaffold(
      appBar: AppBar(title: const Text('Speed Test'), centerTitle: true),
      body: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
        child: Column(
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(Icons.cloud, color: Colors.orange.shade400, size: 16),
                const SizedBox(width: 4),
                Text(
                  'Powered by Cloudflare Speed Test',
                  style: TextStyle(fontSize: 12, color: Colors.grey.shade500),
                ),
              ],
            ),
            const SizedBox(height: 16),

            // ── Ping card ──────────────────────────────────────────────────
            Card(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 20),
                child: Column(
                  children: [
                    Row(
                      children: [
                        Icon(Icons.timer_outlined, color: purple),
                        const SizedBox(width: 12),
                        const Text('Ping',
                            style: TextStyle(fontSize: 16, color: Colors.grey)),
                        const SizedBox(width: 6),
                        if (!_isTesting)
                          _isPinging
                              ? const SizedBox(
                                  width: 10,
                                  height: 10,
                                  child: CircularProgressIndicator(strokeWidth: 2),
                                )
                              : Container(
                                  width: 8,
                                  height: 8,
                                  decoration: const BoxDecoration(
                                    color: Colors.green,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                        const Spacer(),
                        Text(
                          _pingMs != null ? '$_pingMs ms' : '-',
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.bold,
                            color: _pingColor(_pingMs),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          _pingLabel(_pingMs),
                          style: TextStyle(
                            fontSize: 13,
                            color: _pingColor(_pingMs),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                    if (_pingMin != null) ...[
                      const SizedBox(height: 10),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          _statChip('Lowest', '$_pingMin ms', Colors.green.shade700),
                          if (_jitterMs != null) ...[
                            const SizedBox(width: 20),
                            _statChip('Jitter', '$_jitterMs ms', Colors.orange.shade700),
                          ],
                          const SizedBox(width: 20),
                          _statChip('Highest', '$_pingMax ms', Colors.red.shade400),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),

            const SizedBox(height: 20),

            // ── Download / Upload live gauges ──────────────────────────────
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                _buildGauge('Download', _downloadMbps, Colors.green, Icons.download,
                    download: true),
                _buildGauge('Upload', _uploadMbps, purple, Icons.upload,
                    download: false),
              ],
            ),

            // ── Stats card ────────────────────────────────────────────────
            if (hasDownloadStats || hasUploadStats) ...[
              const SizedBox(height: 16),
              Card(
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Row(
                    children: [
                      if (hasDownloadStats)
                        Expanded(
                          child: _buildSpeedStats(
                            label: 'Download',
                            avg: _downloadMbps,
                            min: _downloadMin!,
                            max: _downloadMax!,
                            color: Colors.green,
                            download: true,
                          ),
                        ),
                      if (hasDownloadStats && hasUploadStats)
                        Container(width: 1, height: 90, color: Colors.grey.shade200),
                      if (hasUploadStats)
                        Expanded(
                          child: _buildSpeedStats(
                            label: 'Upload',
                            avg: _uploadMbps,
                            min: _uploadMin!,
                            max: _uploadMax!,
                            color: purple,
                            download: false,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],

            const SizedBox(height: 20),

            // ── Phase label + progress ─────────────────────────────────────
            Text(
              _phaseLabel(),
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: _phase == _Phase.done
                    ? Colors.green
                    : _phase == _Phase.error
                        ? Colors.red
                        : Colors.grey,
              ),
            ),
            const SizedBox(height: 12),
            if (_isTesting) ...[
              LinearProgressIndicator(
                value: _phase == _Phase.ping ? null : _progress,
                minHeight: 8,
                borderRadius: BorderRadius.circular(4),
              ),
              const SizedBox(height: 6),
              if (_phase != _Phase.ping)
                Text(
                  '${(_progress * 100).toInt()}%',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
            ],

            const SizedBox(height: 24),

            // ── Start button ───────────────────────────────────────────────
            SizedBox(
              width: double.infinity,
              height: 52,
              child: ElevatedButton.icon(
                onPressed: _isTesting ? null : _startTest,
                icon: const Icon(Icons.speed),
                label: Text(
                  _isTesting ? 'Testing…' : 'Start Speed Test',
                  style: const TextStyle(fontSize: 16),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── Widget helpers ────────────────────────────────────────────────────────

  Widget _buildGauge(
    String label,
    double speed,
    Color color,
    IconData icon, {
    required bool download,
  }) =>
      Column(
        children: [
          Icon(icon, color: color, size: 28),
          const SizedBox(height: 6),
          Text(label, style: const TextStyle(color: Colors.grey, fontSize: 14)),
          const SizedBox(height: 4),
          Text(
            speed > 0 ? speed.toStringAsFixed(1) : '-',
            style: TextStyle(fontSize: 44, fontWeight: FontWeight.bold, color: color),
          ),
          const Text('Mbps', style: TextStyle(color: Colors.grey, fontSize: 13)),
          if (speed > 0) ...[
            const SizedBox(height: 4),
            Text(
              _speedQuality(speed, download: download).split(' — ').first,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: _speedQualityColor(speed, download: download),
              ),
            ),
          ],
        ],
      );

  Widget _buildSpeedStats({
    required String label,
    required double avg,
    required double min,
    required double max,
    required Color color,
    required bool download,
  }) =>
      Column(
        children: [
          Text(label,
              style: const TextStyle(
                  fontSize: 12, color: Colors.grey, fontWeight: FontWeight.w600)),
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
            children: [
              _statChip('Lowest', min.toStringAsFixed(1), Colors.blue.shade400),
              _statChip('Average', avg.toStringAsFixed(1), color),
              _statChip('Highest', max.toStringAsFixed(1), Colors.orange.shade700),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            _speedQuality(avg, download: download),
            style: TextStyle(
              fontSize: 11,
              color: _speedQualityColor(avg, download: download),
              fontWeight: FontWeight.w600,
            ),
            textAlign: TextAlign.center,
          ),
        ],
      );

  Widget _statChip(String label, String value, Color color) => Column(
        children: [
          Text(label, style: const TextStyle(fontSize: 10, color: Colors.grey)),
          Text(value,
              style: TextStyle(
                  fontSize: 13, fontWeight: FontWeight.bold, color: color)),
        ],
      );
}
