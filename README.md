# SignalScout

**Wi-Fi diagnostics and indoor signal mapping on a single Android phone.**

SignalScout is a Flutter app for Android that shows *why* a Wi-Fi connection performs the way it does and *where* coverage is weak. It reads four metrics of the connected link, measures internet performance, and maps signal strength onto an imported floor plan, either by tapping measurement points or by walking with pedestrian dead reckoning (PDR). Areas below −75 dBm are marked as dead zones.

It was developed as the senior project *Wireless Signal Strength Mapping and Dead Zone Detection System* for 977-401 Digital Engineering Project II at the College of Computing, Prince of Songkla University, Phuket Campus.

## Features

### Wi-Fi Scanner

- **Network Status Card** with four metrics of the connected link side by side: RSSI, estimated MCS index, channel width and channel utilization, plus a link-quality message.
- **MCS estimation** from the reported link speed using the IEEE 802.11 PHY rate formula for Wi-Fi 4 to Wi-Fi 7, showing modulation, spatial streams, guard interval and an alternative when two combinations give the same rate.
- **Channel utilization** from the BSS Load element that access points broadcast (Android 11+).
- **Nearby networks** sorted by RSSI, each with SSID, BSSID, channel, band, security, Wi-Fi standard, channel width and utilization. Wi-Fi 7 and 320 MHz channels are recognised on Android 11+.

### Speed Test

- Ping, jitter, download and upload measured against Cloudflare's public speed-test endpoints, so no custom server is needed.
- **Ping:** 17 requests; the first, which includes the TCP and TLS set-up, is discarded. The result is the median of the other 16, and jitter is the mean difference between consecutive samples.
- **Throughput:** a 1 MB warm-up chooses the load (from 4 × 1 MB up to 8 × 25 MB parallel streams), then 4 rounds are reported as a trimmed mean with the lowest and highest round.
- A live ping every 1.5 s while the tab is open, shown apart from the last test result.

### Wi-Fi Mapper

- Import a floor plan (PNG or JPG) and optionally set its scale to turn the grid into metres: mark two points a known distance apart, such as the ends of a wall, dragging them into place under a magnifier, and enter that distance; type the plan's real width; or, for a plan drawn to scale, enter how many centimetres one pixel stands for.
- **Tap to measure:** the app waits for a fresh RSSI reading, collects readings for 3 s and stores their median together with the access point they came from.
- Smooth IDW heatmap on a continuous −30 to −90 dBm scale, switchable heatmap and grid layers, and a long-press probe that shows the interpolated value at any spot.
- **Map layers:** the legend's title switches the heatmap, the dots and the probe between signal (dBm), link speed (Mbps, on a log scale) and MCS. The MCS is worked out from each point's link speed with the 802.11 rate formula, using the negotiated Wi-Fi standard and the AP's channel width saved with the point; surveys saved before this layer have neither, so their estimate tries the newest standard first.
- **Measured area only:** a third layer chip greys out the floor more than 3 m from every point (15% of the plan's width until the scale is set), so the heatmap does not claim coverage far from any measurement. The probe shows "Not measured" there, with the distance to the nearest point.
- An alert when the phone roams to another access point; a point never mixes readings from two access points.
- **Access points:** once the points come from two or more APs, an AP chip above the map shows one AP's points and heatmap at a time. Arrow badges mark the points where the phone switched to another AP.

### Wi-Fi Tracker

- Records RSSI automatically while you walk, without GPS: step detection from the accelerometer and gyroscope, and the compass heading, move the position one stride per step.
- **Stride:** 0.75 m until you set your own with the Stride chip, either by walking a straight stretch of known length (stride = distance ÷ steps counted, with the same step detector the walk uses; the user can correct the count before saving) or by typing it. The stride is kept on the phone, not in a survey, and must be between 0.30 and 1.20 m.
- A step records a point only when a new RSSI reading has come in since the last point, so no two points share one reading. The position still moves on every step.
- Walked path and heading arrow drawn on the plan. Tap your true position to correct drift: the correction is spread back along the path walked since the start or the last correction, in proportion to the distance walked, and the points on it move too. Undo removes the last point and the path walked since the point before it, and the position steps back there.
- The AP chip and the arrow badges work as in the Mapper.

### Guide and saved surveys

- A welcome screen on the first launch explains the location permission before Android asks for it.
- **?** on the Scanner and Speed Test tabs, and **How to use** in the **⋮** menu of the Mapper and Tracker, open a guide for that tab. Tapping a metric card on the Scanner explains what the value means.
- **Save survey** in the **⋮** menu of the Mapper and Tracker stores the floor plan, scale and points under a name. **Open survey** lists the saved surveys, which can be opened, renamed or deleted, and which are still there after the app is closed.

### Summary and export

- Average, strongest and weakest RSSI, and the share of the floor area in each quality band (in m² once the scale is set). With the measured-area layer on, the floor beyond the 3 m reach counts as Not measured in the summary and the reports, and the bands and Not measured add up to 100%.
- An access point table: band and channel, number of points, and average, best and worst RSSI for each AP, plus how many times the phone switched AP. The report image shows it in smaller type under the summary (up to 8 APs, with the floor plan at its usual size), and the PDF report lists every AP.
- With one AP picked on the map, the summary and every export except the ZIP cover that AP's points; the access point table still lists every AP.
- Save a PNG report (floor plan, heatmap, legend and summary) to the gallery, or share it.
- Share every measurement as a CSV file (see [CSV format](#csv-format)).
- **More** menu: save the report as a JPG to the gallery, the CSV or a PDF report (report image plus tables of the access points and of every point) to `Download/SignalScout`, or everything in one ZIP. Whichever AP is picked, the ZIP holds the PNG, CSV and PDF for every AP together. With two or more APs those files end in `_all_aps`, and the ZIP adds a PNG and PDF for each AP on its own (`…_ap1_c8-6a-20`, `…_ap2_…`), numbered in the order of the access point table. The JPG is left out of the ZIP, as it is the same picture as the PNG.
- **Geotagged exports:** every point stores the phone's location, and every exported file carries the survey location:

  | File | Where the location is |
  | ---- | --------------------- |
  | JPG  | EXIF GPS tags, so Google Photos shows the report on a map |
  | PNG  | Printed in the header, and EXIF in an `eXIf` chunk, which Google Photos also reads |
  | CSV  | `lat`, `lon`, `gps_accuracy_m` and `gps_mock` for each point |
  | PDF  | Printed on the table pages, and in the document's subject and keywords |
  | ZIP  | The PNG, CSV and PDF inside, plus the location in the ZIP comment |

  The survey location is the most accurate fix among the points. Locations from a mock-location app are flagged as possibly simulated.

## Requirements

| Item        | Requirement                                                                            |
| ----------- | -------------------------------------------------------------------------------------- |
| Phone       | Android 10 (API 29) or later                                                           |
| All metrics | Android 11 (API 30) or later for channel utilization and the negotiated Wi-Fi standard |
| Sensors     | Accelerometer, gyroscope and compass, for the Tracker                                  |
| Development | Flutter 3.41 (stable channel), Dart 3.11, Android SDK                                  |

iOS is not supported, because iOS does not let third-party apps scan nearby Wi-Fi networks.

## Getting started

```bash
git clone <repository-url>
cd <repository-folder>
flutter pub get
flutter run --release          # with an Android phone connected over USB
```

To build an installable APK:

```bash
flutter build apk --release
# → build/app/outputs/flutter-apk/app-release.apk
```

Release builds are currently signed with the debug key. Set up a release signing key before publishing to an app store.

On first launch, allow the location permission and keep Location turned on. Android returns scan results, SSID and BSSID only to apps with location access, and the Mapper and Tracker use the location to geotag the exports. The **GPS** chip above the plan shows whether new points get a location; tap it to turn Location on or grant the permission.

## Using the app

**Mapper**

1. Tap **Import Floor Plan** and pick an image.
2. Optionally tap **Set Scale**. Choose **Measure a known distance** and tap near both ends of something whose length you know, such as a wall or a door. Hold and drag each end into place; a magnifier shows the spot under your finger. Tap **Done** and enter the length in metres. Or choose **Enter the plan's width** and type the real width of the whole plan. For a plan drawn with a fixed size per pixel, choose **Plan drawn to scale** and enter how many centimetres one pixel stands for (1 by default).
3. Stand at a spot, tap it on the plan and hold still until the point appears (3–6 s).
4. Repeat across the area, then open the summary (chart icon) to save or share the results.

**Tracker**

1. Import a floor plan and set its scale as in the Mapper (required for walking).
2. Tap **Set Start**, then tap your position on the plan.
3. Face the direction that is "up" on the plan and tap **Calibrate Heading**.
   Optional: tap **Stride**, choose **Walk a known distance**, walk a measured straight stretch (10 m or more), tap **Done** and enter the distance. The steps start at the app's count; change them if your own count differs.
4. Tap **Start Walking** and hold the phone flat in front of you, pointing where you walk. Keep the screen on.
5. Tap your true position whenever the marker drifts. Tap **Stop Walking**, then open the summary.

## Permissions

| Permission                                                       | Purpose                                                                             |
| ---------------------------------------------------------------- | ----------------------------------------------------------------------------------- |
| `ACCESS_FINE_LOCATION`, `ACCESS_COARSE_LOCATION`             | Required by Android to read scan results, SSID and BSSID; also geotags the exports. Used only while the app is open. |
| `ACCESS_WIFI_STATE`, `CHANGE_WIFI_STATE`                     | Read the connected link and request Wi-Fi scans                                     |
| `NEARBY_WIFI_DEVICES` (Android 13+, `neverForLocation`)      | Wi-Fi scanning on Android 13 and later                                              |
| `INTERNET`, `ACCESS_NETWORK_STATE`, `CHANGE_NETWORK_STATE` | Speed test and network state                                                        |
| `WRITE_EXTERNAL_STORAGE` (Android 10 and earlier only)         | Save exported reports to the gallery. Files go to Downloads without any permission. |

The accelerometer, gyroscope and compass need no permission.

## How it works

```mermaid
flowchart LR
  subgraph Screens
    Scanner[Wi-Fi Scanner]
    Speed[Speed Test]
    Mapper[Wi-Fi Mapper]
    Tracker[Wi-Fi Tracker]
  end
  subgraph Logic
    Link["wifi_link.dart<br/>link reader"]
    MCS["mcs.dart<br/>MCS estimator"]
    Heat["heatmap.dart<br/>IDW heatmap"]
    Step["step_detector.dart<br/>step detection"]
    Geo["geotag.dart<br/>location, EXIF"]
    Report["map_report.dart, pdf_report.dart<br/>summary, CSV, PNG, PDF"]
  end
  subgraph Platform
    Native["MainActivity.kt<br/>WifiManager, JPEG, Downloads"]
    Scan[wifi_scan]
    Sensors["sensors_plus<br/>flutter_compass"]
    Loc["geolocator<br/>fused location"]
    CF["Cloudflare<br/>speed test"]
  end
  Scanner --> Link & MCS & Scan & Native
  Speed --> CF
  Mapper --> Link & Heat & Geo & Report
  Tracker --> Link & Heat & Step & Geo & Report & Sensors
  Link --> Native
  Geo --> Loc
  Report --> Native
```

**Reading the connected link.** One native call (`getLinkInfo` in `MainActivity.kt`) returns RSSI, link speed, frequency, SSID, BSSID and the negotiated Wi-Fi standard from `WifiManager`, so all values describe the same moment. `getScanDetails` adds per-AP values that no Flutter package exposes: BSS Load channel utilization and the raw Wi-Fi standard and channel width codes.

**MCS estimation** (`lib/mcs.dart`). Android reports the link speed L but not the MCS index. The app evaluates

```
Rate = N_SD × N_BPSCS × R × N_SS ÷ (T_DFT + T_GI)
```

for every candidate generation, channel width, guard interval, one or two spatial streams and MCS, and keeps the combinations whose rate falls in [L − 0.5, L + 1) Mbps, because Android truncates the link speed. Among the matches it prefers the negotiated generation, then the AP's channel width, then the lowest MCS, then the standard guard interval. For example, 433 Mbps on Wi-Fi 5 at 80 MHz is 234 × 8 × 5/6 × 1 ÷ 3.6 µs = 433.3 Mbps: MCS 9, one stream, 0.4 µs guard interval.

**Heatmap** (`lib/heatmap.dart`). Inverse distance weighting with power 2, with distances corrected for the plan's aspect ratio, evaluated on a 60-column mesh whose colours the GPU blends. With the measured-area layer on, a mesh vertex farther than the reach R from its nearest point (3 m, or 15% of the plan's width without a scale) turns grey, fading in over 0.2 R so the edge does not show the mesh's steps. The Mapper and Tracker rate coverage as Excellent ≥ −55 dBm, Good ≥ −65, Fair ≥ −75 and Dead zone below −75. The Scanner rates the connected link on its own scale: Excellent ≥ −50, Good ≥ −60, Fair ≥ −70, Weak below −70.

**Floor plan scale** (`lib/scale_tool.dart`). Positions are stored as fractions of the plan's width and height, and the scale is the plan's real width W. Two points d metres apart, Δx and Δy apart as fractions of the plan, give W = d ÷ √(Δx² + (Δy·r)²), where r is the image's height ÷ width. The two points must be at least 40 px apart on screen, because over a short line a slip of the finger changes the scale a lot. A plan drawn at c centimetres per pixel and N pixels wide is W = N × c ÷ 100 metres wide; this holds only for plans drawn to that scale, not for photos, scans or screenshots of a plan.

**Spot measurement** (`lib/signal_point.dart`). Android refreshes RSSI only every few seconds, so the value at the moment of a tap can belong to the previous spot. After a tap the app waits until the reading or the access point changes, or 3 s pass, then reads every 0.5 s for 3 s and stores the median, minimum and maximum with the access point details.

**Tracker points** (`lib/signal_point.dart`). The Tracker reads RSSI every 0.5 s while walking. A reading counts as new when its value or access point changes, when the phone reconnects, or when it has stayed the same for 3 s since the last point. A step takes the newest reading if it is new, and records it as a point; otherwise the step only moves the position. Because Android refreshes RSSI every 3–5 s, this gives roughly one point per 4–6 steps.

**Pedestrian dead reckoning** (`lib/step_detector.dart`, `lib/track_mapper_page.dart`). A complementary filter keeps track of which way is up: the gyroscope turns the estimate as the phone turns (du/dt = u × ω) and the accelerometer pulls it back towards gravity (α = 0.02). The acceleration along that axis is smoothed (EMA, α = 0.3) and a slow gravity baseline (α = 0.02) is subtracted. A step counts when the difference rises above 0.9 m/s², at least 400 ms after the previous step. Once the walker keeps a steady pace, the gap must also be at least half the usual interval (the median of the last three), so a stumble right after a step does not count twice. While the phone rotates faster than 1.5 rad/s or accelerates by more than 8 m/s², and for 1 s afterwards, no steps count. Each step moves the position by the stride L (0.75 m, or the user's own from `lib/stride.dart`: L = d / n for n steps counted over a measured d metres) along θ, the compass heading minus the calibration offset: Δx = L·sin θ / W and Δy = −L·cos θ / H, where W and H are the plan's width and height in metres.

**Battery.** Only the visible tab runs its timers and sensors. Everything pauses while the app is in the background, except a Tracker walk in progress.

## CSV format

One row per measurement. The position columns depend on whether the floor-plan scale is set. An empty cell means the value is unknown, for example the SSID and BSSID when location access is denied.

| Column                         | Meaning                                                                            |
| ------------------------------ | ---------------------------------------------------------------------------------- |
| `no`                         | Point number                                                                       |
| `x_m`, `y_m`               | Position in metres from the top-left corner of the plan (scale set)                |
| `cell`, `x_pct`, `y_pct` | Grid cell (columns A–J, rows 1, 2, 3 …) and position as % of the plan (no scale) |
| `rssi_dbm`                   | RSSI in dBm; the median when several readings were combined                        |
| `rssi_min`, `rssi_max`     | Lowest and highest reading at the point                                            |
| `readings`                   | Number of readings combined                                                        |
| `quality`                    | Excellent, Good, Fair or Dead zone                                                 |
| `ssid`, `bssid`            | Network and access point the reading came from                                     |
| `band_ghz`, `channel`      | Band (2.4, 5 or 6) and channel number                                              |
| `link_mbps`                  | Link speed reported by Android                                                     |
| `time`                       | When the point was measured                                                        |
| `lat`, `lon`                 | Phone location in degrees (WGS 84), from the fused location provider              |
| `gps_accuracy_m`             | Location accuracy in metres (68% confidence radius)                                |
| `gps_mock`                   | `true` when a mock-location app supplied the location                              |

## Project structure

```
lib/
├── main.dart               App shell: four tabs, only the visible one runs
├── wifi_page.dart          Wi-Fi Scanner and Network Status Card
├── speed_test_page.dart    Speed Test
├── mapper_page.dart        Wi-Fi Mapper (tap to measure)
├── track_mapper_page.dart  Wi-Fi Tracker (walk with PDR)
├── wifi_link.dart          Connected-link reader, channel and band helpers
├── guide.dart              In-app guide, metric explanations and welcome screen
├── survey_store.dart       Saving and reopening surveys (one ZIP each)
├── survey_dialogs.dart     Save, open, rename and delete dialogs
├── signal_point.dart       Measurement model and spot measurement
├── access_points.dart      Per-AP summary, roaming points and the AP filter
├── mcs.dart                MCS estimator (802.11 rate formula)
├── heatmap.dart            IDW, colour scale, grid, probe and legend
├── scale_tool.dart         Floor plan scale from two points or the plan's width
├── step_detector.dart      Step detection from the accelerometer and gyroscope
├── stats.dart              Median, trimmed mean and jitter
├── geotag.dart             Location fixes, GPS chip, EXIF for JPG and PNG
├── map_report.dart         Summary, measurement table, CSV and PNG report
├── pdf_report.dart         PDF report
├── export_files.dart       JPEG encoding, saving to Downloads, ZIP
└── summary_sheet.dart      Summary sheet with save, share and the More menu
android/app/src/main/kotlin/com/example/my_first_app/MainActivity.kt
                            Native WifiManager access, JPEG encoding and
                            saving to Downloads over two MethodChannels
test/                       Unit tests
```

Internal identifiers still use the template name: the Dart package is `my_first_app` and the Android application ID is `com.example.my_first_app`. The app is displayed as SignalScout.

## Testing

```bash
flutter analyze
flutter test
```

146 unit tests cover the MCS estimator, step detection, the floor plan scale, spot measurement, the Tracker's choice of new readings, the measured-area reach, the access point table and roaming, link parsing and the channel plan, statistics, the summary, CSV export, PNG rendering, the EXIF GPS tags (read back with an independent parser), the PDF report and the ZIP. Behaviour that depends on Wi-Fi hardware and sensors is checked on a physical device. The GitLab pipeline includes SAST and secret detection.

## Known limitations

- Android lets a foreground app start only 4 Wi-Fi scans in 2 minutes. The app requests a scan every 30 s; between scans the list shows the latest results.
- Channel utilization and the negotiated Wi-Fi standard need Android 11, and utilization appears only for access points that broadcast the BSS Load element.
- The MCS is an estimate: some link speeds fit more than one combination, such as 390 Mbps at 80 MHz. On the map, the channel width comes from the scan results Android already holds, so a point may have no width when the AP is not in them; the estimate then allows any width.
- There is no channel utilization layer: utilization needs a Wi-Fi scan at every point, and Android allows only 4 scans in 2 minutes.
- PDR error grows with the distance walked: every step counts as one stride, although steps shorten at turns and when slowing down, and steel or electronics can bend the compass. The phone must point in the walking direction; tap the true position to correct drift.
- Steps are recognised by the phone's up-and-down motion, so stamping in place at a walking rhythm counts as walking. Running moves the phone as hard as shaking does and is not counted; walk at a normal pace.
- Android stops sending sensor data to apps in the background, so the Tracker stops counting steps if the screen turns off.
- Android refreshes RSSI only every 3–5 s, so the Tracker's points are 2–4 m apart at a normal pace. When the signal holds steady, a point may repeat the previous value because the 3 s rule counts it as new; the app cannot tell a steady signal from a reading Android has not refreshed.
- IDW does not model walls. Switch the heatmap off to see only the measured points.
- Unsaved measurements are lost when the app is closed; use **Save survey** to keep them.
- Indoors the location comes mostly from Wi-Fi and cell towers. In testing it was accurate to ±6–10 m, and the fixes from a walk around an 8 m room all fell within a 3.5 m square: enough to show which building a survey was made in, not where in the room. A rooted or modified phone can still fake it.
- Saving files to Downloads needs Android 10 or later; on older versions use Share.
- The PDF uses the built-in PDF fonts, so characters outside Latin-1, such as a Thai SSID, show as "?" in its table. The report image on the first page shows them correctly.

## Roadmap

- More map layers, such as access point coverage

## Acknowledgements

- Speed-test endpoints: [Cloudflare Speed Test](https://speed.cloudflare.com)
- PHY rate formula and MCS tables: IEEE Std 802.11-2024
- Flutter packages: [wifi_scan](https://pub.dev/packages/wifi_scan), [network_info_plus](https://pub.dev/packages/network_info_plus), [permission_handler](https://pub.dev/packages/permission_handler), [image_picker](https://pub.dev/packages/image_picker), [flutter_compass](https://pub.dev/packages/flutter_compass), [sensors_plus](https://pub.dev/packages/sensors_plus), [gal](https://pub.dev/packages/gal), [share_plus](https://pub.dev/packages/share_plus), [path_provider](https://pub.dev/packages/path_provider)

## Author

**Patcharakorn Zoonboon** (6630613034)
College of Computing, Prince of Songkla University, Phuket Campus · Semester 1/2026

- Advisor: Mr. Kullawat Chaowanawatee
- Co-advisors: Dr. Komsan Kanjanasit, Mr. Wisarut Chantara
