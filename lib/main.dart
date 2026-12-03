import 'package:flutter/material.dart';
import 'guide.dart';
import 'wifi_page.dart';
import 'speed_test_page.dart';
import 'mapper_page.dart';
import 'track_mapper_page.dart';

void main() {
  runApp(
    MaterialApp(
      title: 'SignalScout',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF6B4FA8),
          primary: const Color(0xFF6B4FA8),
        ),
        useMaterial3: true,
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xFF6B4FA8),
          foregroundColor: Colors.white,
          centerTitle: true,
          elevation: 0,
        ),
      ),
      home: const AppShell(),
    ),
  );
}

class AppShell extends StatefulWidget {
  const AppShell({super.key});

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> with WidgetsBindingObserver {
  int _currentIndex = 0;
  bool _foreground = true;

  // null until the first-launch check has finished
  bool? _showWelcome;
  WelcomeFlag? _welcomeFlag;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _checkFirstLaunch();
  }

  Future<void> _checkFirstLaunch() async {
    var show = false;
    try {
      final flag = await WelcomeFlag.open().timeout(const Duration(seconds: 2));
      _welcomeFlag = flag;
      show = !await flag.seen;
    } catch (_) {
      // The flag cannot be read: go straight to the app
    }
    if (mounted) setState(() => _showWelcome = show);
  }

  Future<void> _closeWelcome() async {
    setState(() => _showWelcome = false);
    try {
      await _welcomeFlag?.markSeen();
    } catch (_) {
      // Not saved: the welcome screen shows again on the next launch
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // `inactive` still counts as visible: it is also the state while a
  // permission dialog sits over the app
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final visible =
        state == AppLifecycleState.resumed || state == AppLifecycleState.inactive;
    if (visible != _foreground) setState(() => _foreground = visible);
  }

  bool _isActive(int index) => _foreground && _currentIndex == index;

  @override
  Widget build(BuildContext context) {
    // The tabs are built only after the welcome screen, so its note about the
    // location permission comes before Android asks for it
    final showWelcome = _showWelcome;
    if (showWelcome == null) return const Scaffold();
    if (showWelcome) return WelcomeScreen(onDone: _closeWelcome);

    return Scaffold(
      // IndexedStack keeps every tab's state; only the visible tab runs its
      // timers and sensors
      body: IndexedStack(
        index: _currentIndex,
        children: [
          WifiPage(active: _isActive(0)),
          SpeedTestPage(active: _isActive(1)),
          MapperPage(active: _isActive(2)),
          TrackMapperPage(active: _isActive(3)),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _currentIndex,
        onDestinationSelected: (index) => setState(() => _currentIndex = index),
        indicatorColor: const Color(0xFF6B4FA8),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.wifi_outlined),
            selectedIcon: Icon(Icons.wifi, color: Colors.white),
            label: 'Scanner',
          ),
          NavigationDestination(
            icon: Icon(Icons.speed_outlined),
            selectedIcon: Icon(Icons.speed, color: Colors.white),
            label: 'Speed',
          ),
          NavigationDestination(
            icon: Icon(Icons.map_outlined),
            selectedIcon: Icon(Icons.map, color: Colors.white),
            label: 'Mapper',
          ),
          NavigationDestination(
            icon: Icon(Icons.directions_walk_outlined),
            selectedIcon: Icon(Icons.directions_walk, color: Colors.white),
            label: 'Tracker',
          ),
        ],
      ),
    );
  }
}
