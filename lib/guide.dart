import 'dart:io';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'heatmap.dart';
import 'map_report.dart';

// The in-app guide: a welcome screen on the first launch, a guide with one tab
// per topic, and an explanation of each value on the Scanner.
//
// In the texts, **two asterisks** around words show them in bold. They mark
// the names of buttons and labels as they appear on screen.

/// The tabs of the guide, in the order shown.
enum GuideTopic {
  overview('Overview'),
  scanner('Scanner'),
  speed('Speed'),
  mapper('Mapper'),
  tracker('Tracker'),
  results('Results');

  final String label;
  const GuideTopic(this.label);
}

/// One row of a rating table: the colour the app uses for it (if any), its
/// name, the values it covers and what it means in use.
typedef GuideBand = ({Color? color, String name, String range, String meaning});

/// What one measured value is and how to read it.
class MetricInfo {
  final String title;
  final String what;
  final List<GuideBand> bands;
  final List<String> notes;

  const MetricInfo({
    required this.title,
    required this.what,
    this.bands = const [],
    this.notes = const [],
  });

  Iterable<String> get texts => [
        title,
        what,
        for (final b in bands) ...[b.name, b.range, b.meaning],
        ...notes,
      ];
}

// ── Content blocks ───────────────────────────────────────────────────────────

sealed class GuideBlock {
  const GuideBlock();

  /// Every text in the block, so the content can be checked as a whole.
  Iterable<String> get texts;
}

class GuideHeading extends GuideBlock {
  final String text;
  const GuideHeading(this.text);

  @override
  Iterable<String> get texts => [text];
}

class GuideText extends GuideBlock {
  final String text;
  const GuideText(this.text);

  @override
  Iterable<String> get texts => [text];
}

class GuideSteps extends GuideBlock {
  final List<String> steps;
  const GuideSteps(this.steps);

  @override
  Iterable<String> get texts => steps;
}

class GuideBullets extends GuideBlock {
  final List<String> items;
  const GuideBullets(this.items);

  @override
  Iterable<String> get texts => items;
}

class GuideBands extends GuideBlock {
  final List<GuideBand> bands;
  const GuideBands(this.bands);

  @override
  Iterable<String> get texts => [
        for (final b in bands) ...[b.name, b.range, b.meaning],
      ];
}

class GuideMetric extends GuideBlock {
  final MetricInfo info;
  const GuideMetric(this.info);

  @override
  Iterable<String> get texts => info.texts;
}

/// The four tabs of the app and what each one does.
class GuideAppTabs extends GuideBlock {
  const GuideAppTabs();

  @override
  Iterable<String> get texts => [
        for (final t in _appTabs) ...[t.name, t.what],
      ];
}

// ── Texts ────────────────────────────────────────────────────────────────────

const _appTabs = [
  (
    icon: Icons.wifi,
    name: 'Scanner',
    what: 'Shows the Wi-Fi you are connected to: signal strength, estimated MCS, channel width '
        'and how busy the channel is. Lists the networks nearby.',
  ),
  (
    icon: Icons.speed,
    name: 'Speed',
    what: 'Measures ping, jitter, download and upload speed to the internet.',
  ),
  (
    icon: Icons.map,
    name: 'Mapper',
    what: 'You tap spots on a floor plan to measure them. The app draws a signal map and marks '
        'the dead zones.',
  ),
  (
    icon: Icons.directions_walk,
    name: 'Tracker',
    what: 'You walk, and the app measures along the way. It follows your steps on the floor '
        'plan without GPS.',
  ),
];

const _locationNote = 'The app needs the location permission. If Android asks, choose Allow: '
    'Android gives Wi-Fi names and scan results only to apps with location access. The app '
    'also stores the location with each measurement, and uses it only while the app is open.';

// The Scanner rates the connected link with these limits (wifi_page.dart)
const kRssiInfo = MetricInfo(
  title: 'RSSI',
  what: 'Signal strength of the access point as the phone receives it, in dBm. The number is '
      'negative, and closer to 0 is stronger: -50 dBm is strong, -80 dBm is weak. Every 10 dB '
      'down is one tenth of the power.',
  bands: [
    (
      color: Colors.green,
      name: 'Excellent',
      range: '≥ -50 dBm',
      meaning: 'Strong signal and a high transmission rate.',
    ),
    (
      color: Color(0xFF4CAF50),
      name: 'Good',
      range: '-60 to -51 dBm',
      meaning: 'A reliable connection.',
    ),
    (
      color: Colors.orange,
      name: 'Fair',
      range: '-70 to -61 dBm',
      meaning: 'Acceptable for most tasks.',
    ),
    (
      color: Colors.red,
      name: 'Weak',
      range: '< -70 dBm',
      meaning: 'Consider moving closer to the access point.',
    ),
  ],
  notes: [
    'RSSI depends on distance and on the walls in between. It does not show how busy the '
        'channel is, so a strong signal can still be slow. Read it together with the other '
        'three values.',
    'The Mapper and Tracker rate coverage on their own scale, 5 dB lower. See the **Results** '
        'tab of the guide.',
  ],
);

const kMcsInfo = MetricInfo(
  title: 'MCS (estimated)',
  what: 'Modulation and Coding Scheme: how much data the phone and the access point put into '
      'each radio signal. A higher index is faster but needs a cleaner signal, so the two sides '
      'lower it when the signal gets weak or noisy.',
  bands: [
    (
      color: null,
      name: 'MCS 0 to 2',
      range: 'BPSK, QPSK',
      meaning: 'Slowest. Typical of a weak or noisy signal.',
    ),
    (color: null, name: 'MCS 3 to 4', range: '16-QAM', meaning: 'Low speed.'),
    (
      color: null,
      name: 'MCS 5 to 7',
      range: '64-QAM',
      meaning: 'Medium speed. The top of Wi-Fi 4.',
    ),
    (
      color: null,
      name: 'MCS 8 to 9',
      range: '256-QAM',
      meaning: 'High speed. Wi-Fi 5 and later.',
    ),
    (
      color: null,
      name: 'MCS 10 to 11',
      range: '1024-QAM',
      meaning: 'Very high speed. Wi-Fi 6 and later.',
    ),
    (
      color: null,
      name: 'MCS 12 to 13',
      range: '4096-QAM',
      meaning: 'Highest speed. Wi-Fi 7 only.',
    ),
  ],
  notes: [
    'Android does not report the MCS. The app works it out from the link speed with the IEEE '
        '802.11 rate formula, which is why the card says **est.**',
    'Under the index the card shows the modulation and the number of spatial streams, then '
        'the link speed, the Wi-Fi generation, the channel width and the guard interval (GI).',
    '**≈** in front means no combination gives exactly that link speed, and the nearest one '
        'is shown. A line starting with **or** means a second combination gives the same '
        'speed, and the app cannot tell which one is in use.',
    'A low MCS while the RSSI is strong often points to interference or a busy channel '
        'rather than distance.',
    'The link speed is the rate the phone sends at, so the estimate describes that direction.',
    '**-** means an old 802.11a/b/g link, which has no MCS, or that the phone gives no link '
        'speed.',
  ],
);

const kChannelWidthInfo = MetricInfo(
  title: 'Channel width',
  what: 'How wide a slice of radio spectrum the access point uses: 20, 40, 80, 160 or 320 MHz. '
      'Doubling the width roughly doubles the top speed.',
  notes: [
    'A wider channel also picks up more noise and overlaps more neighbouring networks, so it '
        'needs a stronger signal to keep the same MCS.',
    'On 2.4 GHz a 40 MHz channel takes up most of the band, so 20 MHz is the usual choice '
        'there. 80 MHz and wider exist only on 5 and 6 GHz.',
    'The line below the width shows the channel number and the Wi-Fi generation of the '
        'access point.',
    'The width comes from the scan results, so **-** shows until a scan has found your '
        'access point.',
  ],
);

const kUtilizationInfo = MetricInfo(
  title: 'Channel utilization',
  what: 'The share of time the channel is busy, measured by the access point itself and '
      'broadcast to every device (the BSS Load element). 0% is an idle channel. At 100% there '
      'is no free airtime left.',
  bands: [
    (
      color: Colors.green,
      name: 'Low load',
      range: '0 to 25%',
      meaning: 'Plenty of free airtime.',
    ),
    (
      color: Colors.orange,
      name: 'Moderate',
      range: '26 to 50%',
      meaning: 'Normal for a shared network.',
    ),
    (
      color: Colors.deepOrange,
      name: 'High load',
      range: '51 to 75%',
      meaning: 'Slowdowns are likely at busy times.',
    ),
    (
      color: Colors.red,
      name: 'Very busy',
      range: '76 to 100%',
      meaning: 'Devices wait for their turn. Expect lag.',
    ),
  ],
  notes: [
    'High utilization with a strong RSSI means the network is slow because it is crowded, '
        'not because you are far away. Moving closer will not help; a quieter channel or '
        'another access point will.',
    '**N/A** means the access point does not broadcast this value, or the phone runs Android '
        '10 or older.',
  ],
);

/// The four values of the Scanner's connected network card.
const kScannerMetrics = [kRssiInfo, kMcsInfo, kChannelWidthInfo, kUtilizationInfo];

// The Speed tab rates its results with these limits (speed_test_page.dart)
const _pingInfo = MetricInfo(
  title: 'Ping',
  what: 'The time a small request takes to reach the server and come back, in milliseconds. '
      'The result is the middle value (median) of 16 requests.',
  bands: [
    (color: Colors.green, name: 'Excellent', range: '≤ 20 ms', meaning: 'Feels instant.'),
    (
      color: Colors.lightGreen,
      name: 'Good',
      range: '21 to 50 ms',
      meaning: 'Fine for video calls and online games.',
    ),
    (
      color: Colors.orange,
      name: 'Fair',
      range: '51 to 100 ms',
      meaning: 'A small delay in calls and games.',
    ),
    (
      color: Colors.red,
      name: 'Poor',
      range: '> 100 ms',
      meaning: 'A clear delay. Calls and games lag.',
    ),
  ],
  notes: [
    'Under the result, **Lowest** and **Highest** are the fastest and the slowest of the 16 '
        'requests.',
  ],
);

const _jitterInfo = MetricInfo(
  title: 'Jitter',
  what: 'How much the ping changes from one request to the next. A low jitter means a steady '
      'connection. A high jitter breaks up calls and video even when the ping itself is low.',
);

const _downloadInfo = MetricInfo(
  title: 'Download',
  what: 'How fast data comes from the internet to the phone, in Mbps, measured in 4 rounds.',
  bands: [
    (color: Colors.red, name: 'Poor', range: '< 5 Mbps', meaning: 'Basic browsing only.'),
    (
      color: Colors.orange,
      name: 'Fair',
      range: '5 to 25 Mbps',
      meaning: 'HD streaming is possible.',
    ),
    (
      color: Colors.green,
      name: 'Good',
      range: '25 to 100 Mbps',
      meaning: '4K video and several devices.',
    ),
    (
      color: Colors.green,
      name: 'Excellent',
      range: '≥ 100 Mbps',
      meaning: 'A very fast connection.',
    ),
  ],
);

const _uploadInfo = MetricInfo(
  title: 'Upload',
  what: 'How fast data goes from the phone to the internet, in Mbps, also measured in 4 rounds.',
  bands: [
    (
      color: Colors.red,
      name: 'Poor',
      range: '< 2 Mbps',
      meaning: 'Video calls may struggle.',
    ),
    (color: Colors.orange, name: 'Fair', range: '2 to 10 Mbps', meaning: 'Standard uploads.'),
    (color: Colors.green, name: 'Good', range: '10 to 50 Mbps', meaning: 'Fast uploads.'),
    (
      color: Colors.green,
      name: 'Excellent',
      range: '≥ 50 Mbps',
      meaning: 'Very fast uploads.',
    ),
  ],
  notes: [
    'For download and upload, **Average** leaves out the fastest and the slowest round. '
        '**Lowest** and **Highest** show how far apart the rounds were.',
  ],
);

const List<GuideBlock> _overview = [
  GuideText('SignalScout shows how good your Wi-Fi is, why it is fast or slow, and where the '
      'signal is weak. It has four tabs:'),
  GuideAppTabs(),
  GuideHeading('A typical survey'),
  GuideSteps([
    'In **Scanner**, check that the phone is on the network you want to survey.',
    'In **Mapper** or **Tracker**, import a floor plan and measure the area.',
    'Open the summary to see the dead zones, then save or share the report.',
    'In **Speed**, run a test at a weak spot and at a strong spot to compare them.',
  ]),
  GuideHeading('Before you start'),
  GuideBullets([
    'Allow the location permission and keep Location on. Android gives Wi-Fi names and scan '
        'results only to apps with location access.',
    'The app also stores the location with every measurement, so a report shows where the '
        'survey was made. Location is used only while the app is open.',
    'To open this guide again, tap **?** at the top of the Scanner and Speed tabs, or **⋮** '
        'then **How to use** on the Mapper and Tracker.',
  ]),
];

const List<GuideBlock> _scanner = [
  GuideText('The Scanner shows the Wi-Fi link your phone is using now, and the networks '
      'around you.'),
  GuideHeading('How to use'),
  GuideSteps([
    'Connect the phone to the Wi-Fi network you want to check.',
    'Read the four values in the **Connected network** card. They refresh every 5 seconds. '
        'Tap a value to see what it means.',
    'Scroll down to **Nearby networks**: every network the phone can hear, strongest first. '
        'Pull down to scan again.',
  ]),
  GuideHeading('The four values'),
  GuideMetric(kRssiInfo),
  GuideMetric(kMcsInfo),
  GuideMetric(kChannelWidthInfo),
  GuideMetric(kUtilizationInfo),
  GuideHeading('Nearby networks'),
  GuideBullets([
    'Each row shows the channel, band, security, Wi-Fi generation, channel width and the '
        'address of the access point (BSSID). Where the access point reports it, the row '
        'also shows the channel utilization.',
    'Networks on the same channel as yours share its airtime with you.',
    'Android lets an app scan only 4 times in 2 minutes. The app scans every 30 seconds and '
        'shows how old the list is next to the number of networks found.',
  ]),
];

const List<GuideBlock> _speed = [
  GuideText('The Speed tab measures your connection to the internet: from the phone, through '
      "the Wi-Fi and the router, to Cloudflare's test servers."),
  GuideHeading('How to use'),
  GuideSteps([
    'Connect to the Wi-Fi you want to test and stand where you normally use it.',
    'Tap **Start Speed Test** and keep the app open until it says **Test complete**. The '
        'test measures ping, then download, then upload.',
    'Results change from run to run, so repeat the test two or three times.',
  ]),
  GuideHeading('What the results mean'),
  GuideMetric(_pingInfo),
  GuideMetric(_jitterInfo),
  GuideMetric(_downloadInfo),
  GuideMetric(_uploadInfo),
  GuideHeading('Good to know'),
  GuideBullets([
    'Before a test, the ping shown is live: the app measures it every 1.5 seconds while this '
        'tab is open. After a test, the large number is the result of the test and the live '
        'value moves to **Live now**.',
    'The test covers the whole path to the internet, not only the Wi-Fi. If the RSSI is '
        'strong and the speed is still low, the limit may be the internet line or a busy '
        'network.',
    'A test moves a lot of data: about 160 MB on a 20 Mbps connection, and 1 GB or more '
        'above 200 Mbps. If the phone is not on Wi-Fi, the test runs over mobile data.',
  ]),
];

const List<GuideBlock> _mapper = [
  GuideText('The Mapper builds a signal map of a floor. You stand at a spot, tap that spot on '
      'the floor plan, and the app measures the Wi-Fi there.'),
  GuideHeading('What you need'),
  GuideBullets([
    'A picture of the floor plan on the phone, as a PNG or JPG. A photo of a printed plan, a '
        'screenshot or a simple sketch works.',
    'The phone connected to the Wi-Fi network you want to survey.',
  ]),
  GuideHeading('Steps'),
  GuideSteps([
    'Tap **Import Floor Plan** and pick the picture.',
    'Tap **Set Scale** so the app knows the real size of the plan. Choose **Measure a known '
        'distance**, tap both ends of something you know the length of, such as a wall, and '
        'drag each end into place. Tap **Done** and type the length in metres.',
    'Stand at a spot. Tap the same spot on the plan and hold still until the dot appears, '
        'about 3 to 6 seconds. The bar at the top says **Measuring…** meanwhile.',
    'Move 2 to 3 metres and repeat. Cover the whole area, including the corners and the far '
        'side of walls.',
    'Tap the chart icon at the top to open the summary. There you can save or share the '
        'report.',
    'To keep the survey and continue it later, tap **⋮** and then **Save survey**.',
  ]),
  GuideHeading('Tools on the map'),
  GuideBullets([
    'Long-press anywhere on the plan to see the estimated signal at that spot.',
    'Tap the title of the colour bar under the map, **Signal (dBm)**, to switch the map to '
        '**Link speed** or **MCS**. Both come from the link speed Android reports at each '
        'dot; the MCS is worked out from it, so it is an estimate. Dots without the value '
        'are grey.',
    'The arrow at the top removes the last dot, or cancels a measurement in progress. The '
        'bin removes every dot.',
    '**Grid**, **Heatmap** and **3 m** switch the layers on and off. With **3 m** on, floor '
        'more than 3 m from every dot turns grey, because nothing was measured there. Until '
        'the scale is set, this chip reads **15% of width**.',
    '**All APs** appears once the dots come from two or more access points. Tap it to see '
        'one access point at a time. Arrow badges mark the dots where the phone switched to '
        'another access point.',
    '**GPS** shows whether new dots get a location. When it is red, tap it to turn Location '
        'on or to allow the permission.',
  ]),
  GuideHeading('Good to know'),
  GuideBullets([
    'Android refreshes the signal reading only every few seconds. After a tap the app waits '
        'for a new reading, then takes the middle value of 3 seconds of readings, so it is '
        'important to stand still.',
    '**Set Scale** offers two other ways: type the real width of the whole plan, or, for a '
        'plan drawn to scale, how many centimetres one pixel stands for. Without a scale the '
        'map still works, but the summary shows areas in % only.',
    'Importing another floor plan removes the dots on the map. Save the survey first.',
    'Saved surveys stay on this phone, and are removed if the app is uninstalled.',
  ]),
];

const List<GuideBlock> _tracker = [
  GuideText('The Tracker measures while you walk. It counts your steps with the motion '
      'sensors, reads your direction from the compass, and moves your position one stride for '
      'each step: 0.75 m, or your own stride once you set it. GPS is not used for the position.'),
  GuideHeading('Steps'),
  GuideSteps([
    'Tap **Import Floor Plan**, then **Set Scale**. The Tracker needs the scale to turn your '
        'steps into distance on the plan.',
    'Tap **Set Start**, then tap the spot on the plan where you are standing.',
    'Hold the phone flat and face the direction that is up on the plan. Tap **Calibrate '
        'Heading**.',
    'Optional: tap **Stride** to use the length of your own step. Choose **Walk a known '
        'distance**, walk a straight stretch you know the length of, such as 10 m of corridor, '
        'then tap **Done** and enter the distance. If you counted a different number of steps '
        'than the app, change the steps too. The stride stays on this phone until you '
        'change it.',
    'Tap **Start Walking**. Hold the phone flat in front of you, pointing the way you walk. '
        'Walk at a normal pace and keep the screen on.',
    'When the marker drifts away from where you really are, tap your true position on the '
        'plan. The path and the dots since the start, or since your last tap, move with it: '
        'the further along the path, the more they move.',
    'Tap **Stop Walking**, then open the summary with the chart icon at the top.',
  ]),
  GuideHeading('While you walk'),
  GuideBullets([
    'The bar at the top counts your steps and the distance walked.',
    'A dot is added only when Android delivers a new signal reading, about one for every 4 '
        'to 6 steps. Walk slowly where you want more dots.',
    '**Moving too fast, steps paused** means the phone was shaken or turned sharply. Steps '
        'do not count for about a second. Hold the phone steady and keep walking.',
    'The arrow at the top removes the last dot and the path walked since the dot before it. '
        'The marker steps back there, so you can walk that part again.',
  ]),
  GuideHeading('Limits'),
  GuideBullets([
    'The position drifts more the further you walk. Steel furniture, lifts and electronics '
        'bend the compass. Tap your true position to correct it, or calibrate the heading '
        'again.',
    'Every step moves the marker by the same stride. Steps that are shorter or longer, such '
        'as when you turn or slow down, make the path too long or too short.',
    'The phone must point the way you walk. Walking sideways, or with the phone in a '
        'pocket, gives a wrong path.',
    'If the screen turns off, Android stops the sensors and the steps stop counting.',
    'Stepping on the spot counts as walking. Running does not count.',
  ]),
];

// One for each band of [kQualityBands]
const _mapBandMeanings = [
  'Strong signal for any use.',
  'Reliable for video calls and streaming.',
  'Works, but the speed drops and video may stutter.',
  'Slow or unstable. Connections may drop.',
];

List<GuideBlock> _results() => [
      const GuideText('The Mapper and the Tracker show their results in the same way: as '
          'colours on the floor plan, and as numbers in the summary.'),
      const GuideHeading('Colours on the map'),
      const GuideText('Each dot is a measured value. The colour between the dots is an '
          'estimate the app makes from the dots around it.'),
      GuideBands([
        for (var i = 0; i < kQualityBands.length; i++)
          (
            color: qualityBandColor(i),
            name: kQualityBands[i].$1,
            range: qualityBandRange(i),
            meaning: _mapBandMeanings[i],
          ),
        (
          color: kNotMeasuredColor,
          name: 'Not measured',
          range: 'grey',
          meaning: 'More than 3 m from every dot, with the **3 m** layer on. The app does '
              'not estimate there.',
        ),
      ]),
      const GuideBullets([
        'The estimate does not know about walls. A wall between two dots can hide a sharper '
            'drop than the map shows. Turn **Heatmap** off to see only the measured dots.',
        'More dots give a truer map. Measure again around a dead zone that only one dot '
            'shows.',
        'With **Link speed** or **MCS** picked under the map, green is fast and red is slow. '
            'The summary and the reports always use the signal.',
      ]),
      const GuideHeading('Summary'),
      const GuideText('Open it with the chart icon at the top of the Mapper or Tracker. The '
          'icon appears once the map has a dot.'),
      const GuideBullets([
        '**Average**, **Strongest** and **Weakest** are taken over the measured dots.',
        '**Floor area by signal quality** is how much of the floor falls in each band, in % '
            'and, once the scale is set, in m². The share in **Dead zone** is the part that '
            'needs attention.',
        '**Access points** lists, for each access point, the band and channel, the number '
            'of dots, and the average, best and worst signal. The line under it says how '
            'many times the phone switched access point.',
        'With one access point picked on the map, the summary covers the dots of that '
            'access point only.',
      ]),
      const GuideHeading('Saving and sharing'),
      const GuideBullets([
        '**Save Image to Gallery** saves the report as a picture: floor plan, heatmap, '
            'legend and summary.',
        '**Share Image** and **Share CSV** send the picture, or a table of every '
            'measurement, to another app.',
        '**More** saves the report as a JPG to the gallery, or the CSV, a PDF report or '
            'everything in one ZIP to the folder **Download/SignalScout**.',
        'Every exported file carries the location of the survey, so it shows where the '
            'measurements were made.',
        'The report is a snapshot. To continue measuring later, use **Save survey** in the '
            '**⋮** menu.',
      ]),
    ];

/// The content of one tab of the guide.
List<GuideBlock> guideBlocks(GuideTopic topic) => switch (topic) {
      GuideTopic.overview => _overview,
      GuideTopic.scanner => _scanner,
      GuideTopic.speed => _speed,
      GuideTopic.mapper => _mapper,
      GuideTopic.tracker => _tracker,
      GuideTopic.results => _results(),
    };

// ── First launch ─────────────────────────────────────────────────────────────

/// Remembers that the welcome screen has been shown, as an empty file.
class WelcomeFlag {
  final File file;
  const WelcomeFlag(this.file);

  static Future<WelcomeFlag> open() async =>
      WelcomeFlag(File('${(await getApplicationSupportDirectory()).path}/welcome_seen'));

  Future<bool> get seen => file.exists();

  Future<void> markSeen() async {
    await file.create(recursive: true);
  }
}

/// Shown once, before the app asks for any permission.
class WelcomeScreen extends StatelessWidget {
  final VoidCallback onDone;
  const WelcomeScreen({super.key, required this.onDone});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final purple = theme.colorScheme.primary;
    final grey = Colors.grey.shade700;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(24, 32, 24, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.wifi_find, size: 48, color: purple),
                    const SizedBox(height: 12),
                    Text('Welcome to SignalScout',
                        style: theme.textTheme.headlineSmall
                            ?.copyWith(fontWeight: FontWeight.bold)),
                    const SizedBox(height: 6),
                    Text('See how good your Wi-Fi is, and where the signal is weak.',
                        style: TextStyle(fontSize: 15, color: grey)),
                    const SizedBox(height: 24),
                    const _AppTabsList(),
                    const SizedBox(height: 4),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: purple.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(Icons.location_on_outlined, color: purple, size: 20),
                          const SizedBox(width: 10),
                          const Expanded(
                            child: Text(_locationNote,
                                style: TextStyle(fontSize: 13, height: 1.4)),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
              child: Column(
                children: [
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: onDone,
                      style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 14)),
                      child: const Text('Get started', style: TextStyle(fontSize: 16)),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'To read the guide later, tap ? on the Scanner and Speed tabs, or ⋮ on '
                    'the Mapper and Tracker.',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 12, color: grey),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Guide screen ─────────────────────────────────────────────────────────────

void openGuide(BuildContext context, GuideTopic topic) {
  Navigator.of(context).push(
    MaterialPageRoute<void>(builder: (_) => GuideScreen(initial: topic)),
  );
}

/// The "?" of an app bar; opens the guide on [topic].
class GuideButton extends StatelessWidget {
  final GuideTopic topic;
  const GuideButton(this.topic, {super.key});

  @override
  Widget build(BuildContext context) => IconButton(
        icon: const Icon(Icons.help_outline),
        tooltip: 'How to use',
        onPressed: () => openGuide(context, topic),
      );
}

class GuideScreen extends StatelessWidget {
  final GuideTopic initial;
  const GuideScreen({super.key, this.initial = GuideTopic.overview});

  @override
  Widget build(BuildContext context) => DefaultTabController(
        length: GuideTopic.values.length,
        initialIndex: initial.index,
        child: Scaffold(
          appBar: AppBar(
            title: const Text('How to use'),
            bottom: TabBar(
              isScrollable: true,
              tabAlignment: TabAlignment.start,
              labelColor: Colors.white,
              unselectedLabelColor: Colors.white70,
              indicatorColor: Colors.white,
              dividerColor: Colors.transparent,
              tabs: [for (final t in GuideTopic.values) Tab(text: t.label)],
            ),
          ),
          body: TabBarView(
            children: [
              for (final t in GuideTopic.values)
                SafeArea(
                  top: false,
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [for (final b in guideBlocks(t)) _BlockView(b)],
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
}

/// Explains one value in a sheet, for the values that can be tapped.
void showMetricInfo(BuildContext context, MetricInfo info) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (context) => SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.8),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(info.title,
                  style: Theme.of(context)
                      .textTheme
                      .titleLarge
                      ?.copyWith(fontWeight: FontWeight.bold)),
              const SizedBox(height: 10),
              _MetricBody(info),
            ],
          ),
        ),
      ),
    ),
  );
}

// ── Widgets for the blocks ───────────────────────────────────────────────────

const _body = TextStyle(fontSize: 14.5, height: 1.45);

// Shows the words between ** pairs in bold
Widget _rich(String text, {TextStyle style = _body}) {
  final parts = text.split('**');
  return Text.rich(
    TextSpan(children: [
      for (var i = 0; i < parts.length; i++)
        TextSpan(
          text: parts[i],
          style: i.isOdd ? const TextStyle(fontWeight: FontWeight.w700) : null,
        ),
    ]),
    style: style,
  );
}

class _BlockView extends StatelessWidget {
  final GuideBlock block;
  const _BlockView(this.block);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return switch (block) {
      GuideHeading(:final text) => Padding(
          padding: const EdgeInsets.only(top: 20, bottom: 10),
          child: Text(text,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.bold,
                color: theme.colorScheme.primary,
              )),
        ),
      GuideText(:final text) => Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: _rich(text),
        ),
      GuideSteps(:final steps) => _StepList(steps),
      GuideBullets(:final items) => _BulletList(items),
      GuideBands(:final bands) => _BandTable(bands),
      GuideMetric(:final info) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 8, bottom: 6),
              child: Text(info.title,
                  style: theme.textTheme.titleSmall
                      ?.copyWith(fontWeight: FontWeight.bold, fontSize: 15)),
            ),
            _MetricBody(info),
            const SizedBox(height: 8),
          ],
        ),
      GuideAppTabs() => const _AppTabsList(),
    };
  }
}

class _StepList extends StatelessWidget {
  final List<String> steps;
  const _StepList(this.steps);

  @override
  Widget build(BuildContext context) {
    final purple = Theme.of(context).colorScheme.primary;
    return Column(
      children: [
        for (var i = 0; i < steps.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 24,
                  height: 24,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: purple, shape: BoxShape.circle),
                  child: Text(
                    '${i + 1}',
                    textScaler: TextScaler.noScaling,
                    style: const TextStyle(
                        color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(child: _rich(steps[i])),
              ],
            ),
          ),
      ],
    );
  }
}

class _BulletList extends StatelessWidget {
  final List<String> items;
  const _BulletList(this.items);

  @override
  Widget build(BuildContext context) => Column(
        children: [
          for (final item in items)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(9, 8, 13, 0),
                    child: Container(
                      width: 6,
                      height: 6,
                      decoration:
                          BoxDecoration(color: Colors.grey.shade500, shape: BoxShape.circle),
                    ),
                  ),
                  Expanded(child: _rich(item)),
                ],
              ),
            ),
        ],
      );
}

class _BandTable extends StatelessWidget {
  final List<GuideBand> bands;
  const _BandTable(this.bands);

  @override
  Widget build(BuildContext context) {
    final grey = Colors.grey.shade700;
    final line = Colors.grey.shade300;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        border: Border.all(color: line),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        children: [
          for (var i = 0; i < bands.length; i++) ...[
            if (i > 0) Divider(height: 1, thickness: 1, color: line),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (bands[i].color case final color?)
                    Padding(
                      padding: const EdgeInsets.only(top: 4, right: 10),
                      child: Container(
                        width: 12,
                        height: 12,
                        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
                      ),
                    ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // One text, so a long range wraps instead of overflowing
                        Text.rich(TextSpan(children: [
                          TextSpan(
                              text: bands[i].name,
                              style: const TextStyle(fontWeight: FontWeight.w700)),
                          TextSpan(
                              text: '   ${bands[i].range}',
                              style: TextStyle(fontSize: 13, color: grey)),
                        ])),
                        const SizedBox(height: 2),
                        _rich(bands[i].meaning,
                            style: TextStyle(fontSize: 13, height: 1.35, color: grey)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _MetricBody extends StatelessWidget {
  final MetricInfo info;
  const _MetricBody(this.info);

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _rich(info.what),
          ),
          if (info.bands.isNotEmpty) _BandTable(info.bands),
          if (info.notes.isNotEmpty) _BulletList(info.notes),
        ],
      );
}

class _AppTabsList extends StatelessWidget {
  const _AppTabsList();

  @override
  Widget build(BuildContext context) {
    final purple = Theme.of(context).colorScheme.primary;
    return Column(
      children: [
        for (final t in _appTabs)
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: purple.withValues(alpha: 0.1),
                    shape: BoxShape.circle,
                  ),
                  child: Icon(t.icon, color: purple, size: 22),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(t.name,
                          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                      const SizedBox(height: 2),
                      Text(t.what, style: const TextStyle(fontSize: 14, height: 1.4)),
                    ],
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}
