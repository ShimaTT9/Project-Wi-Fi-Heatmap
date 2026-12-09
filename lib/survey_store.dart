import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Offset;
import 'package:archive/archive_io.dart';
import 'package:path_provider/path_provider.dart';
import 'geotag.dart';
import 'signal_point.dart';

/// Which page a survey belongs to; each page lists and opens only its own.
enum SurveyKind { mapper, tracker }

/// Everything needed to carry on with a survey later: the floor plan, the
/// points, the scale and the map layers. A Tracker survey also keeps the
/// walked path, the position and the heading calibration.
class Survey {
  final SurveyKind kind;
  final String name;
  final DateTime savedAt;
  final Uint8List floorPlan; // the image file as it was imported
  final List<SignalPoint> points;
  final double? widthMeters;
  final bool showGrid;
  final bool showHeatmap;
  final bool measuredOnly;

  // Tracker only
  final List<Offset> path;
  final List<int> pointPathIndex; // where in [path] each point was recorded
  final Offset? position;
  final double? headingOffsetDeg;

  const Survey({
    required this.kind,
    required this.name,
    required this.savedAt,
    required this.floorPlan,
    required this.points,
    this.widthMeters,
    this.showGrid = true,
    this.showHeatmap = true,
    this.measuredOnly = true,
    this.path = const [],
    this.pointPathIndex = const [],
    this.position,
    this.headingOffsetDeg,
  });

  Survey renamed(String newName) => Survey(
        kind: kind,
        name: newName,
        savedAt: savedAt,
        floorPlan: floorPlan,
        points: points,
        widthMeters: widthMeters,
        showGrid: showGrid,
        showHeatmap: showHeatmap,
        measuredOnly: measuredOnly,
        path: path,
        pointPathIndex: pointPathIndex,
        position: position,
        headingOffsetDeg: headingOffsetDeg,
      );
}

/// What the list of saved surveys shows, read without loading the floor plan.
class SurveyInfo {
  final String id;
  final SurveyKind kind;
  final String name;
  final DateTime savedAt;
  final int pointCount;

  const SurveyInfo({
    required this.id,
    required this.kind,
    required this.name,
    required this.savedAt,
    required this.pointCount,
  });
}

/// "2026-11-15 10:30"
String surveyStamp(DateTime t) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
}

String defaultSurveyName(DateTime now) => 'Survey ${surveyStamp(now)}';

// A survey is one ZIP: the details as JSON and the floor plan image
const _format = 'signalscout-survey';
const _version = 1;
const _jsonName = 'survey.json';
const _planName = 'plan';

Uint8List encodeSurvey(Survey s) {
  final json = utf8.encode(jsonEncode(_toJson(s)));
  final archive = Archive()
    ..addFile(ArchiveFile.bytes(_jsonName, json))
    // Images are compressed already
    ..addFile(ArchiveFile.noCompress(_planName, s.floorPlan.length, s.floorPlan));
  return ZipEncoder().encodeBytes(archive);
}

/// Throws a [FormatException] when the bytes are not a survey this version
/// can read.
Survey decodeSurvey(Uint8List bytes) {
  try {
    final archive = ZipDecoder().decodeBytes(bytes);
    final json = archive.find(_jsonName);
    final plan = archive.find(_planName);
    if (json == null || plan == null) throw const FormatException('Not a SignalScout survey');
    return _fromJson(_readJson(json.content), plan.content);
  } on FormatException {
    rethrow;
  } catch (_) {
    // A damaged ZIP, or JSON with a missing or mistyped field
    throw const FormatException('Not a SignalScout survey');
  }
}

Map<String, dynamic> _readJson(Uint8List bytes) {
  final json = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
  if (json['format'] != _format) throw const FormatException('Not a SignalScout survey');
  if ((json['version'] as int) > _version) {
    throw const FormatException('Saved by a newer version of SignalScout');
  }
  return json;
}

List<double> _xy(Offset o) => [o.dx, o.dy];
Offset _offset(dynamic j) => Offset(((j as List)[0] as num).toDouble(), (j[1] as num).toDouble());

Map<String, dynamic> _toJson(Survey s) => {
      'format': _format,
      'version': _version,
      'kind': s.kind.name,
      'name': s.name,
      'savedAt': s.savedAt.toIso8601String(),
      'widthMeters': s.widthMeters,
      'layers': {'grid': s.showGrid, 'heatmap': s.showHeatmap, 'measuredOnly': s.measuredOnly},
      'points': [for (final p in s.points) _pointToJson(p)],
      if (s.kind == SurveyKind.tracker) ...{
        'path': [for (final o in s.path) _xy(o)],
        'pointPathIndex': s.pointPathIndex,
        'position': s.position == null ? null : _xy(s.position!),
        'headingOffsetDeg': s.headingOffsetDeg,
      },
    };

Survey _fromJson(Map<String, dynamic> j, Uint8List floorPlan) {
  final kind = SurveyKind.values.byName(j['kind'] as String);
  final layers = j['layers'] as Map<String, dynamic>;
  final points = [for (final p in j['points'] as List) _pointFromJson(p as Map<String, dynamic>)];
  final path = [for (final o in j['path'] as List? ?? const []) _offset(o)];
  final index = [for (final i in j['pointPathIndex'] as List? ?? const []) i as int];
  if (kind == SurveyKind.tracker &&
      (index.length != points.length || index.any((i) => i < 0 || i >= path.length))) {
    throw const FormatException('Not a SignalScout survey');
  }
  return Survey(
    kind: kind,
    name: j['name'] as String,
    savedAt: DateTime.parse(j['savedAt'] as String),
    floorPlan: floorPlan,
    points: points,
    widthMeters: (j['widthMeters'] as num?)?.toDouble(),
    showGrid: layers['grid'] as bool,
    showHeatmap: layers['heatmap'] as bool,
    measuredOnly: layers['measuredOnly'] as bool,
    path: path,
    pointPathIndex: index,
    position: j['position'] == null ? null : _offset(j['position']),
    headingOffsetDeg: (j['headingOffsetDeg'] as num?)?.toDouble(),
  );
}

Map<String, dynamic> _pointToJson(SignalPoint p) => {
      'x': p.x,
      'y': p.y,
      'rssi': p.rssi,
      'time': p.time?.toIso8601String(),
      'ssid': p.ssid,
      'bssid': p.bssid,
      'frequencyMhz': p.frequencyMhz,
      'linkMbps': p.linkMbps,
      'standard': p.standardCode,
      'widthMhz': p.widthMhz,
      'readings': p.readings,
      'rssiMin': p.rssiMin,
      'rssiMax': p.rssiMax,
      'geo': p.geo == null
          ? null
          : {
              'lat': p.geo!.latitude,
              'lon': p.geo!.longitude,
              'accuracyM': p.geo!.accuracyM,
              'time': p.geo!.time.toIso8601String(),
              'mocked': p.geo!.mocked,
            },
    };

SignalPoint _pointFromJson(Map<String, dynamic> j) {
  final geo = j['geo'] as Map<String, dynamic>?;
  final time = j['time'] as String?;
  return SignalPoint(
    (j['x'] as num).toDouble(),
    (j['y'] as num).toDouble(),
    (j['rssi'] as num).toDouble(),
    time: time == null ? null : DateTime.parse(time),
    ssid: j['ssid'] as String?,
    bssid: j['bssid'] as String?,
    frequencyMhz: j['frequencyMhz'] as int?,
    linkMbps: j['linkMbps'] as int?,
    // Missing in surveys saved before the MCS layer
    standardCode: j['standard'] as int?,
    widthMhz: j['widthMhz'] as int?,
    readings: j['readings'] as int,
    rssiMin: j['rssiMin'] as int?,
    rssiMax: j['rssiMax'] as int?,
    geo: geo == null
        ? null
        : GeoFix(
            latitude: (geo['lat'] as num).toDouble(),
            longitude: (geo['lon'] as num).toDouble(),
            accuracyM: (geo['accuracyM'] as num).toDouble(),
            time: DateTime.parse(geo['time'] as String),
            mocked: geo['mocked'] as bool,
          ),
  );
}

/// The surveys saved on this phone, one ZIP each in [dir]. They live in the
/// app's own storage, so Android removes them when the app is uninstalled.
class SurveyStore {
  final Directory dir;
  SurveyStore(this.dir);

  static Future<SurveyStore> open() async =>
      SurveyStore(Directory('${(await getApplicationDocumentsDirectory()).path}/surveys'));

  File _file(String id) => File('${dir.path}/$id.zip');

  /// Saved surveys of one kind, newest first. Files that can't be read are
  /// left out.
  Future<List<SurveyInfo>> list(SurveyKind kind) async {
    if (!await dir.exists()) return [];
    final infos = <SurveyInfo>[];
    await for (final entry in dir.list()) {
      final name = entry.uri.pathSegments.last;
      if (entry is! File || !name.startsWith('${kind.name}_') || !name.endsWith('.zip')) continue;
      final info = _readInfo(entry, name.substring(0, name.length - 4));
      if (info != null && info.kind == kind) infos.add(info);
    }
    return infos..sort((a, b) => b.savedAt.compareTo(a.savedAt));
  }

  // Reads only survey.json from the ZIP, not the floor plan
  SurveyInfo? _readInfo(File file, String id) {
    final input = InputFileStream(file.path);
    try {
      final entry = ZipDecoder().decodeStream(input).find(_jsonName);
      if (entry == null) return null;
      final json = _readJson(entry.content);
      return SurveyInfo(
        id: id,
        kind: SurveyKind.values.byName(json['kind'] as String),
        name: json['name'] as String,
        savedAt: DateTime.parse(json['savedAt'] as String),
        pointCount: (json['points'] as List).length,
      );
    } catch (_) {
      return null;
    } finally {
      input.closeSync();
    }
  }

  /// Saves the survey and returns its id. With [id], replaces that survey.
  Future<String> save(Survey survey, {String? id}) async {
    await dir.create(recursive: true);
    final saveId = id ?? '${survey.kind.name}_${DateTime.now().microsecondsSinceEpoch}';
    // Written beside the survey and renamed over it, so a failed write
    // leaves the old copy whole
    final temp = File('${dir.path}/$saveId.tmp');
    await temp.writeAsBytes(encodeSurvey(survey), flush: true);
    await temp.rename(_file(saveId).path);
    return saveId;
  }

  Future<Survey> load(String id) async => decodeSurvey(await _file(id).readAsBytes());

  Future<void> rename(String id, String name) async =>
      save((await load(id)).renamed(name), id: id);

  Future<void> delete(String id) async {
    final file = _file(id);
    if (await file.exists()) await file.delete();
  }
}
