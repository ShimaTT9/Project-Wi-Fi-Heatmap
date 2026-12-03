import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:my_first_app/guide.dart';
import 'package:my_first_app/heatmap.dart';
import 'package:my_first_app/survey_dialogs.dart';

void main() {
  // A small phone with the system font size turned up
  Future<void> pumpOnSmallPhone(WidgetTester tester, Widget home) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(1.3)),
        child: child!,
      ),
      home: home,
    ));
    await tester.pumpAndSettle();
  }

  GuideTopic shownTopic(WidgetTester tester) => GuideTopic
      .values[DefaultTabController.of(tester.element(find.byType(TabBarView))).index];

  group('guide content', () {
    test('every topic has steps or an explanation', () {
      for (final topic in GuideTopic.values) {
        expect(guideBlocks(topic), isNotEmpty, reason: topic.name);
      }
      for (final topic in [GuideTopic.scanner, GuideTopic.speed, GuideTopic.mapper, GuideTopic.tracker]) {
        expect(guideBlocks(topic).whereType<GuideSteps>(), isNotEmpty, reason: topic.name);
      }
    });

    test('bold markers come in pairs', () {
      for (final topic in GuideTopic.values) {
        for (final block in guideBlocks(topic)) {
          for (final text in block.texts) {
            expect('**'.allMatches(text).length.isEven, isTrue, reason: text);
          }
        }
      }
    });

    test('the map bands are the ones the map and the summary use', () {
      final bands = guideBlocks(GuideTopic.results).whereType<GuideBands>().single.bands;
      expect(
        [for (final b in bands) b.name],
        [for (final b in kQualityBands) b.$1, 'Not measured'],
      );
      expect(bands.first.range, '≥ -55 dBm');
      expect(bands[3].range, '< -75 dBm');
    });

    test('the texts name the measured-area chip as the map shows it', () {
      expect(measuredReachLabel(10), '3 m');
      expect(measuredReachLabel(null), '15% of width');
    });

    test('the Scanner explains its four values', () {
      final explained = guideBlocks(GuideTopic.scanner).whereType<GuideMetric>();
      expect([for (final m in explained) m.info], kScannerMetrics);
      expect(kScannerMetrics, hasLength(4));
    });
  });

  group('guide screen', () {
    for (final topic in GuideTopic.values) {
      testWidgets('the ${topic.label} tab fits a small phone with large text', (tester) async {
        await pumpOnSmallPhone(tester, GuideScreen(initial: topic));
        expect(tester.takeException(), isNull);
        expect(shownTopic(tester), topic);
      });
    }

    testWidgets('the ? button opens the guide on its topic', (tester) async {
      await pumpOnSmallPhone(
        tester,
        Scaffold(appBar: AppBar(actions: const [GuideButton(GuideTopic.speed)])),
      );
      await tester.tap(find.byIcon(Icons.help_outline));
      await tester.pumpAndSettle();
      expect(shownTopic(tester), GuideTopic.speed);
      expect(find.textContaining('Start Speed Test', findRichText: true), findsOneWidget);
    });

    testWidgets('the page menu of the Mapper and Tracker has the guide', (tester) async {
      var opened = 0;
      await pumpOnSmallPhone(
        tester,
        Scaffold(
          appBar: AppBar(actions: [
            SurveyMenuButton(onSave: null, onOpen: () {}, onGuide: () => opened++),
          ]),
        ),
      );
      await tester.tap(find.byType(SurveyMenuButton));
      await tester.pumpAndSettle();
      await tester.tap(find.text('How to use'));
      await tester.pumpAndSettle();
      expect(opened, 1);
    });

    for (final info in kScannerMetrics) {
      testWidgets('${info.title} is explained in a sheet', (tester) async {
        await pumpOnSmallPhone(
          tester,
          Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showMetricInfo(context, info),
                child: const Text('open'),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text(info.title), findsOneWidget);
      });
    }
  });

  group('first launch', () {
    testWidgets('Get started closes the welcome screen', (tester) async {
      var done = 0;
      await pumpOnSmallPhone(tester, WelcomeScreen(onDone: () => done++));
      expect(tester.takeException(), isNull);
      expect(find.text('Scanner'), findsOneWidget);
      expect(find.text('Tracker'), findsOneWidget);
      await tester.tap(find.text('Get started'));
      expect(done, 1);
    });

    test('the welcome flag is remembered', () async {
      final temp = Directory.systemTemp.createTempSync('guide_test');
      addTearDown(() => temp.deleteSync(recursive: true));
      // The folder does not exist yet, as on a first launch
      final flag = WelcomeFlag(File('${temp.path}/support/welcome_seen'));
      expect(await flag.seen, isFalse);
      await flag.markSeen();
      expect(await flag.seen, isTrue);
      await flag.markSeen(); // again: no error
      expect(await WelcomeFlag(flag.file).seen, isTrue);
    });
  });
}
