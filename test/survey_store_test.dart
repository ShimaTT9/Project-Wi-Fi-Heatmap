import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:my_first_app/geotag.dart';
import 'package:my_first_app/signal_point.dart';
import 'package:my_first_app/survey_store.dart';

void main() {
  final t0 = DateTime(2026, 11, 15, 10, 30, 12, 345);
  final plan = Uint8List.fromList(List.generate(2000, (i) => i % 251));

  final full = SignalPoint(
    0.25,
    0.75,
    -61.5,
    time: t0,
    ssid: 'PSU WiFi (802.1x)',
    bssid: '94:64:24:c8:6a:20',
    frequencyMhz: 5220,
    linkMbps: 433,
    standardCode: 6,
    widthMhz: 80,
    readings: 4,
    rssiMin: -64,
    rssiMax: -59,
    geo: GeoFix(latitude: 7.894586, longitude: 98.352382, accuracyM: 10.7, time: t0, mocked: true),
  );
  const bare = SignalPoint(0.5, 0.5, -70);

  Survey mapper({String name = 'Room 101', DateTime? savedAt, List<SignalPoint>? points}) => Survey(
        kind: SurveyKind.mapper,
        name: name,
        savedAt: savedAt ?? t0,
        floorPlan: plan,
        points: points ?? [full, bare],
        widthMeters: 7.9,
        showGrid: false,
        showHeatmap: true,
        measuredOnly: false,
      );

  Survey tracker() => Survey(
        kind: SurveyKind.tracker,
        name: 'ทางเดินชั้น 2',
        savedAt: t0,
        floorPlan: plan,
        points: [full, bare],
        path: const [Offset(0.1, 0.9), Offset(0.1, 0.8), Offset(0.1, 0.7), Offset(0.2, 0.7)],
        pointPathIndex: const [1, 3],
        position: const Offset(0.2, 0.7),
        headingOffsetDeg: 123.5,
      );

  Uint8List zipOf(Map<String, dynamic> json) {
    final bytes = utf8.encode(jsonEncode(json));
    final archive = Archive()
      ..addFile(ArchiveFile.bytes('survey.json', bytes))
      ..addFile(ArchiveFile.bytes('plan', plan));
    return ZipEncoder().encodeBytes(archive);
  }

  group('encodeSurvey / decodeSurvey', () {
    test('a Mapper survey comes back the same', () {
      final s = decodeSurvey(encodeSurvey(mapper()));
      expect(s.kind, SurveyKind.mapper);
      expect(s.name, 'Room 101');
      expect(s.savedAt, t0);
      expect(s.floorPlan, plan);
      expect(s.points, [full, bare]);
      expect(s.widthMeters, 7.9);
      expect(s.showGrid, isFalse);
      expect(s.showHeatmap, isTrue);
      expect(s.measuredOnly, isFalse);
      expect(s.path, isEmpty);
      expect(s.position, isNull);
    });

    test('a Tracker survey keeps the path, position and heading', () {
      final s = decodeSurvey(encodeSurvey(tracker()));
      expect(s.kind, SurveyKind.tracker);
      expect(s.name, 'ทางเดินชั้น 2');
      expect(s.points, [full, bare]);
      expect(s.path, tracker().path);
      expect(s.pointPathIndex, [1, 3]);
      expect(s.position, const Offset(0.2, 0.7));
      expect(s.headingOffsetDeg, 123.5);
      expect(s.widthMeters, isNull);
    });

    test('a Tracker survey after Set Start again opens: the earlier dots hang on the start', () {
      // Set Start leaves a one-vertex path and points every earlier dot at it
      final restarted = Survey(
        kind: SurveyKind.tracker,
        name: 'Second walk',
        savedAt: t0,
        floorPlan: plan,
        points: [full, bare],
        path: const [Offset(0.6, 0.4)],
        pointPathIndex: const [0, 0],
        position: const Offset(0.6, 0.4),
      );
      final s = decodeSurvey(encodeSurvey(restarted));
      expect(s.points, [full, bare]);
      expect(s.path, const [Offset(0.6, 0.4)]);
      expect(s.pointPathIndex, [0, 0]);
    });

    test('bytes that are not a survey are refused', () {
      expect(() => decodeSurvey(Uint8List.fromList([1, 2, 3, 4])), throwsFormatException);
      expect(() => decodeSurvey(zipOf({'format': 'something-else', 'version': 1})),
          throwsFormatException);
      // The right format, but fields are missing
      expect(() => decodeSurvey(zipOf({'format': 'signalscout-survey', 'version': 1})),
          throwsFormatException);
    });

    test('a survey from a newer version is refused with a reason', () {
      expect(
        () => decodeSurvey(zipOf({'format': 'signalscout-survey', 'version': 2})),
        throwsA(isA<FormatException>()
            .having((e) => e.message, 'message', contains('newer version'))),
      );
    });

    test('a survey saved before the MCS layer opens without standard and width', () {
      final json = jsonDecode(utf8.decode(
              ZipDecoder().decodeBytes(encodeSurvey(mapper())).find('survey.json')!.content))
          as Map<String, dynamic>;
      for (final p in json['points'] as List) {
        (p as Map<String, dynamic>)
          ..remove('standard')
          ..remove('widthMhz');
      }
      final points = decodeSurvey(zipOf(json)).points;
      expect(points.first.linkMbps, 433);
      expect(points.first.standardCode, isNull);
      expect(points.first.widthMhz, isNull);
    });

    test('a Tracker survey whose points do not match the path is refused', () {
      final json = jsonDecode(utf8.decode(
              ZipDecoder().decodeBytes(encodeSurvey(tracker())).find('survey.json')!.content))
          as Map<String, dynamic>;
      json['pointPathIndex'] = [1, 9];
      expect(() => decodeSurvey(zipOf(json)), throwsFormatException);
    });
  });

  group('SurveyStore', () {
    late Directory temp;
    late SurveyStore store;

    setUp(() {
      temp = Directory.systemTemp.createTempSync('survey_store_test');
      // Not created yet, as on first use
      store = SurveyStore(Directory('${temp.path}/surveys'));
    });
    tearDown(() => temp.deleteSync(recursive: true));

    test('nothing is listed before the first save', () async {
      expect(await store.list(SurveyKind.mapper), isEmpty);
    });

    test('saved surveys are listed by kind, newest first, and load back', () async {
      final older = await store.save(mapper(name: 'Older'));
      final newer = await store.save(
          mapper(name: 'Newer', savedAt: t0.add(const Duration(hours: 1)), points: [bare]));
      await store.save(tracker());

      final mappers = await store.list(SurveyKind.mapper);
      expect([for (final s in mappers) s.id], [newer, older]);
      expect(mappers.first.name, 'Newer');
      expect(mappers.first.pointCount, 1);
      expect(mappers.last.pointCount, 2);
      expect(mappers.last.savedAt, t0);

      final trackers = await store.list(SurveyKind.tracker);
      expect(trackers.single.name, 'ทางเดินชั้น 2');

      final loaded = await store.load(older);
      expect(loaded.points, [full, bare]);
      expect(loaded.floorPlan, plan);
    });

    test('saving with an id replaces that survey', () async {
      final id = await store.save(mapper());
      expect(await store.save(mapper(points: [bare]), id: id), id);
      final listed = await store.list(SurveyKind.mapper);
      expect(listed.single.pointCount, 1);
      expect(temp.listSync(recursive: true).whereType<File>(), hasLength(1)); // no .tmp left
    });

    test('rename keeps everything else', () async {
      final id = await store.save(mapper());
      await store.rename(id, 'Lab');
      final listed = (await store.list(SurveyKind.mapper)).single;
      expect(listed.name, 'Lab');
      expect(listed.savedAt, t0);
      expect((await store.load(id)).points, [full, bare]);
    });

    test('delete removes the survey', () async {
      final id = await store.save(mapper());
      await store.delete(id);
      expect(await store.list(SurveyKind.mapper), isEmpty);
      await store.delete(id); // already gone: no error
    });

    test('a damaged file is left out of the list', () async {
      await store.save(mapper());
      File('${store.dir.path}/mapper_1.zip').writeAsBytesSync([1, 2, 3, 4]);
      expect(await store.list(SurveyKind.mapper), hasLength(1));
    });
  });

  test('default name carries the date and time', () {
    expect(defaultSurveyName(DateTime(2026, 1, 5, 9, 7)), 'Survey 2026-01-05 09:07');
  });
}
