import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/src/analysis/analysis_settings.dart';
import 'package:openphon/src/data/database.dart';
import 'package:openphon/src/ui/analysis/settings_sheet.dart';
import 'package:openphon/src/ui/analysis/spectrogram_view.dart';
import 'package:openphon/src/ui/analysis/waveform_view.dart';
import 'package:openphon/src/ui/breakpoints.dart';

import 'analysis_harness.dart';

void main() {
  testWidgets('two panes need width and height', (tester) async {
    Future<bool> expanded(Size size) async {
      setWindowSize(tester, size);
      late bool result;
      await tester.pumpWidget(
        localizedApp(
          Builder(
            builder: (context) {
              result = isExpanded(context);
              return const SizedBox();
            },
          ),
        ),
      );
      return result;
    }

    expect(await expanded(const Size(411, 914)), isFalse);
    expect(await expanded(const Size(914, 411)), isFalse);
    expect(await expanded(const Size(1280, 800)), isTrue);
    expect(await expanded(const Size(840, 480)), isTrue);
  });

  testWidgets('a phone held sideways keeps a readable spectrogram', (
    tester,
  ) async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final c = TestController(trackLoader: FakeTrackLoader());
    await pumpAnalysisView(tester, c, db: db, window: const Size(914, 340));
    c
      ..newAnnotation()
      ..setCursor(0.5);
    await tester.pump();
    expect(tester.takeException(), isNull);
    final spectrogram = tester.getSize(find.byType(SpectrogramView)).height;
    final waveform = tester.getSize(find.byType(WaveformView)).height;
    expect(spectrogram, greaterThan(100));
    expect(waveform, greaterThan(30));
    expect(waveform, lessThan(spectrogram));
  });

  testWidgets('the settings sheet stays below the status bar', (tester) async {
    setWindowSize(tester, const Size(411, 914));
    tester.view.padding = const FakeViewPadding(top: 48);
    tester.view.viewPadding = const FakeViewPadding(top: 48);
    addTearDown(tester.view.resetPadding);
    addTearDown(tester.view.resetViewPadding);
    await tester.pumpWidget(
      localizedApp(
        Builder(
          builder: (context) => TextButton(
            onPressed: () =>
                showAnalysisSettings(context, const AnalysisSettings()),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.drag(find.text('Analysis settings'), const Offset(0, -600));
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.text('Adult male')).dy,
      greaterThanOrEqualTo(48),
    );
    expect(
      tester.getTopLeft(find.byType(DraggableScrollableSheet)).dy,
      greaterThanOrEqualTo(48),
    );
  });

  testWidgets('shortcuts are named only where there is a keyboard', (
    tester,
  ) async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    for (final (platform, tooltip) in [
      (TargetPlatform.android, 'Insert boundary at cursor'),
      (TargetPlatform.macOS, 'Insert boundary at cursor (Enter)'),
    ]) {
      debugDefaultTargetPlatformOverride = platform;
      final c = TestController(trackLoader: FakeTrackLoader());
      await pumpAnalysisView(tester, c, db: db);
      c.newAnnotation();
      await openTab(tester, 'Annotate');
      expect(find.byTooltip(tooltip), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    }
    debugDefaultTargetPlatformOverride = null;
  });
}
