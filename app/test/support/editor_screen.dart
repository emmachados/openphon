import 'dart:io';

import 'package:flutter/material.dart' hide Interval;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/l10n/app_localizations.dart';
import 'package:openphon/src/annotation/annotation_editor.dart';
import 'package:openphon/src/annotation/annotation_model.dart';
import 'package:openphon/src/data/database.dart';
import 'package:openphon/src/ui/analysis/analysis_view.dart';
import 'package:openphon/src/ui/analysis/transport_bar.dart';

import '../analysis_harness.dart';

/// The font of Android: the default test font is about twice as wide.
Future<void> loadRoboto() async {
  final flutter =
      Platform.environment['FLUTTER_ROOT'] ??
      File(Platform.resolvedExecutable).parent.parent.parent.parent.parent.path;
  final loader = FontLoader('Roboto');
  for (final weight in ['Regular', 'Medium', 'Bold']) {
    final file = File(
      '$flutter/bin/cache/artifacts/material_fonts/Roboto-$weight.ttf',
    );
    loader.addFont(file.readAsBytes().then(ByteData.sublistView));
  }
  await loader.load();
}

/// One frame of every track on 20 minutes of sound.
TestController longRecording() => TestController(
  openDurationS: 1205,
  trackLoader: FakeTrackLoader(
    f0: candidates(times: frameTimes(3), f0: [200, 200, 200]),
    intensityTrack: intensityData(frameTimes(3), [60, 60, 60]),
    formantTrack: formantData(frameTimes(3), [
      for (var i = 0; i < 3; i++) [512, 1520, 2530, 3500, 4500],
    ]),
  ),
);

/// Tiers with one boundary in the middle, not saved yet.
AnnotationEditor tiers(int count, double durationS) => AnnotationEditor.unsaved(
  AnnotationDoc(
    xmin: 0,
    xmax: durationS,
    tiers: [
      for (var i = 0; i < count; i++)
        IntervalTierModel(
          name: 'tier$i',
          intervals: [
            Interval(0, durationS / 2, 'a'),
            Interval(durationS / 2, durationS, 'b'),
          ],
        ),
    ],
  ),
);

/// The editor on a phone, with status bar, app bar and gesture bar.
Future<void> pumpEditorScreen(
  WidgetTester tester,
  TestController c, {
  required AppDatabase db,
  required Size window,
  double textScale = 1,
  String language = 'en',
}) async {
  setWindowSize(tester, window);
  final padding = FakeViewPadding(
    top: 24,
    bottom: window.shortestSide < 340 ? 0 : 24,
  );
  tester.view.padding = padding;
  tester.view.viewPadding = padding;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      locale: Locale(language),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: Scaffold(
        appBar: AppBar(
          toolbarHeight: window.height < 480 ? 40 : null,
          title: const Text('take'),
        ),
        body: SafeArea(
          top: false,
          child: AnalysisView(
            recording: testRecording,
            db: db,
            prefs: MemoryPrefs(),
            controllerFactory: (_) => c,
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

/// Opens [tab] in any language.
Future<void> showTab(WidgetTester tester, ToolTab tab) async {
  tester
      .widget<SegmentedButton<ToolTab>>(find.byType(SegmentedButton<ToolTab>))
      .onSelectionChanged!({tab});
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

/// Font size of [text] after any shrinking to fit.
double paintedFontSize(WidgetTester tester, Finder text) {
  final size = tester.widget<Text>(text).style?.fontSize ?? 14;
  final context = tester.element(text);
  final shrunk = tester
      .renderObject<RenderBox>(text)
      .getTransformTo(null)
      .entry(0, 0);
  return MediaQuery.textScalerOf(context).scale(size) * shrunk;
}
