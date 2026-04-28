import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_internet_speed_test/flutter_internet_speed_test.dart';

class SpeedTestPage extends StatefulWidget {
  const SpeedTestPage({super.key});

  @override
  State<SpeedTestPage> createState() => _SpeedTestPageState();
}

class _SpeedTestPageState extends State<SpeedTestPage> {
  final _speedTest = FlutterInternetSpeedTest();

  double _downloadSpeed = 0;
  double _uploadSpeed = 0;
  int? _ping; // ms
  bool _isTesting = false;
  double _testProgress = 0;
  String _currentPhase = '';

  // Ping test: average of 5 socket connections to a reliable host
  static const _pingHost = 'google.com';
  static const _pingPort = 80;
  static const _pingRounds = 5;

  Future<int?> _measurePing() async {
    final times = <int>[];
    for (int i = 0; i < _pingRounds; i++) {
      final sw = Stopwatch()..start();
      try {
        final socket = await Socket.connect(
          _pingHost,
          _pingPort,
          timeout: const Duration(seconds: 3),
        );
        sw.stop();
        socket.destroy();
        times.add(sw.elapsedMilliseconds);
      } catch (_) {
        // skip failed round
      }
    }
    if (times.isEmpty) return null;
    return (times.reduce((a, b) => a + b) / times.length).round();
  }

  Future<void> _startTest() async {
    setState(() {
      _downloadSpeed = 0;
      _uploadSpeed = 0;
      _ping = null;
      _testProgress = 0;
      _isTesting = true;
      _currentPhase = 'กำลังวัด Ping...';
    });

    // 1) Ping first
    final ping = await _measurePing();
    if (!mounted) return;
    setState(() {
      _ping = ping;
      _currentPhase = 'กำลังวัด Download...';
    });

    // 2) Download + Upload
    _speedTest.startTesting(
      onStarted: () {},
      onCompleted: (TestResult download, TestResult upload) {
        if (!mounted) return;
        setState(() {
          _downloadSpeed = download.transferRate;
          _uploadSpeed = upload.transferRate;
          _isTesting = false;
          _currentPhase = 'เสร็จสิ้น';
        });
      },
      onProgress: (double percent, TestResult data) {
        if (!mounted) return;
        setState(() {
          _testProgress = percent;
          if (data.type == TestType.download) {
            _downloadSpeed = data.transferRate;
            _currentPhase = 'กำลังวัด Download...';
          }
          if (data.type == TestType.upload) {
            _uploadSpeed = data.transferRate;
            _currentPhase = 'กำลังวัด Upload...';
          }
        });
      },
      onError: (String errorMessage, String speedTestError) {
        if (!mounted) return;
        setState(() {
          _isTesting = false;
          _currentPhase = 'เกิดข้อผิดพลาด';
        });
      },
    );
  }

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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final purple = theme.colorScheme.primary;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Speed Test'),
        centerTitle: true,
      ),
      body: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            // --- Ping card ---
            Card(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 24),
                child: Row(
                  children: [
                    Icon(Icons.timer_outlined, color: purple),
                    const SizedBox(width: 12),
                    const Text('Ping', style: TextStyle(fontSize: 16, color: Colors.grey)),
                    const Spacer(),
                    Text(
                      _ping != null ? '$_ping ms' : '-',
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.bold,
                        color: _pingColor(_ping),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      _pingLabel(_ping),
                      style: TextStyle(
                        fontSize: 13,
                        color: _pingColor(_ping),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),

            const SizedBox(height: 24),

            // --- Download / Upload gauges ---
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                _buildSpeedGauge('Download', _downloadSpeed, Colors.green, Icons.download),
                _buildSpeedGauge('Upload', _uploadSpeed, const Color(0xFF6B4FA8), Icons.upload),
              ],
            ),

            const SizedBox(height: 32),

            // --- Progress ---
            if (_isTesting) ...[
              Text(_currentPhase, style: const TextStyle(fontSize: 15, color: Colors.grey)),
              const SizedBox(height: 12),
              LinearProgressIndicator(
                value: _currentPhase.contains('Ping') ? null : _testProgress / 100,
                minHeight: 8,
                borderRadius: BorderRadius.circular(4),
              ),
              const SizedBox(height: 6),
              if (!_currentPhase.contains('Ping'))
                Text('${_testProgress.toInt()}%',
                    style: const TextStyle(fontWeight: FontWeight.bold)),
            ] else ...[
              Text(
                _currentPhase,
                style: TextStyle(
                  fontSize: 15,
                  color: _currentPhase == 'เสร็จสิ้น' ? Colors.green : Colors.grey,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],

            const SizedBox(height: 32),

            // --- Button ---
            SizedBox(
              width: double.infinity,
              height: 52,
              child: ElevatedButton.icon(
                onPressed: _isTesting ? null : _startTest,
                icon: const Icon(Icons.speed),
                label: Text(
                  _isTesting ? 'กำลังทดสอบ...' : 'เริ่ม Speed Test',
                  style: const TextStyle(fontSize: 16),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSpeedGauge(String label, double speed, Color color, IconData icon) =>
      Column(
        children: [
          Icon(icon, color: color, size: 28),
          const SizedBox(height: 6),
          Text(label, style: const TextStyle(color: Colors.grey, fontSize: 14)),
          const SizedBox(height: 4),
          Text(
            speed.toStringAsFixed(1),
            style: TextStyle(fontSize: 44, fontWeight: FontWeight.bold, color: color),
          ),
          const Text('Mbps', style: TextStyle(color: Colors.grey, fontSize: 13)),
        ],
      );
}
