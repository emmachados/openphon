import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/src/analysis/analysis_controller.dart'
    show TimeSelection;
import 'package:openphon/src/data/database.dart';
import 'package:openphon/src/ui/analysis/tool_button.dart';
import 'package:openphon/src/ui/analysis/transport_bar.dart';

import 'analysis_harness.dart';
import 'support/editor_screen.dart';

void main() {
  setUpAll(loadRoboto);
  late AppDatabase db;
  setUp(() => db = AppDatabase.forTesting(NativeDatabase.memory()));
  tearDown(() => db.close());

  const phone = Size(411, 850);

  testWidgets('Annotate says how to start while there is no TextGrid', (
    tester,
  ) async {
    const hint = 'To annotate, create or import a TextGrid.';
    final c = longRecording();
    await pumpEditorScreen(tester, c, db: db, window: phone);
    await showTab(tester, ToolTab.annotate);
    expect(find.text(hint), findsOneWidget);
    c.newAnnotation();
    await tester.pump();
    expect(find.text(hint), findsNothing);
  });

  testWidgets('Measure says why Export is not available', (tester) async {
    const needsGrid = 'Export needs a TextGrid; Save WAV, a selected stretch.';
    const wait = 'Measurements are unavailable until all analyses finish.';
    final gate = Completer<void>();
    final loader = FakeTrackLoader(
      f0: candidates(times: frameTimes(3), f0: [200, 200, 200]),
    )..pitchGate = gate;
    final c = TestController(trackLoader: loader);
    await pumpEditorScreen(tester, c, db: db, window: phone);
    await showTab(tester, ToolTab.measure);
    expect(find.text(needsGrid), findsOneWidget);
    c.newAnnotation();
    await tester.pump();
    expect(find.text(needsGrid), findsNothing);
    expect(find.text(wait), findsOneWidget);
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text(wait), findsNothing);
    expect(isEnabled(tester, 'Export measurements…'), isTrue);
  });

  testWidgets('Measure says why Save WAV is not available', (tester) async {
    const needsBoth = 'Export needs a TextGrid; Save WAV, a selected stretch.';
    const needsGrid = 'To export, create or import a TextGrid in Annotate.';
    const needsStretch = 'To save a WAV, select a stretch.';
    final c = longRecording();
    await pumpEditorScreen(tester, c, db: db, window: phone);
    await tester.pumpAndSettle();
    await showTab(tester, ToolTab.measure);
    expect(find.text(needsBoth), findsOneWidget);
    c.newAnnotation();
    await tester.pumpAndSettle();
    expect(isEnabled(tester, 'Save selection as WAV'), isFalse);
    expect(find.text(needsStretch), findsOneWidget);
    c.setSelection(const TimeSelection(1, 2));
    await tester.pump();
    expect(isEnabled(tester, 'Save selection as WAV'), isTrue);
    expect(find.byType(ToolHint), findsNothing);
    c.annotation = null;
    c.setSelection(const TimeSelection(1, 3));
    await tester.pump();
    expect(find.text(needsGrid), findsOneWidget);
  });

  testWidgets('candidates are mentioned only where they show', (tester) async {
    const pick = 'Tap a candidate to choose it, or select a stretch.';
    const zoom = 'Spread two fingers to see candidates, or select a stretch.';
    // Frames of 10 ms are 3 px apart from 1.2 s in the 367 px of this plot.
    final c = TestController(
      openDurationS: 3,
      trackLoader: FakeTrackLoader(
        f0: candidates(
          times: frameTimes(300),
          f0: List.filled(300, 200),
          perFrame: List.filled(300, [200, 400]),
        ),
      ),
    );
    await pumpEditorScreen(tester, c, db: db, window: phone);
    await showTab(tester, ToolTab.f0);
    Future<void> tapCandidate() async {
      final g = ViewportGeometry.of(tester);
      final span = c.pitchCeilingHz - c.pitchFloorHz;
      final at = g.at(0.5, c.viewport, frac: (400 - c.pitchFloorHz) / span);
      await tester.tapAt(at, kind: PointerDeviceKind.touch);
      await tester.pump(const Duration(milliseconds: 400));
    }

    expect(find.text(zoom), findsOneWidget);
    expect(find.text(pick), findsNothing);
    await tapCandidate();
    expect(c.f0EditedMask, isNull);
    expect(c.cursorTimeS, closeTo(0.5, 0.01));

    c.setViewport(0, 1);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text(pick), findsOneWidget);
    await tapCandidate();
    expect(c.f0EditedMask, contains(true));
  });

  testWidgets('every hint fits one line of a phone', (tester) async {
    for (final language in ['en', 'es']) {
      final c = longRecording();
      await pumpEditorScreen(
        tester,
        c,
        db: db,
        window: const Size(360, 780),
        language: language,
      );
      Future<void> expectOneLine(ToolTab tab) async {
        await showTab(tester, tab);
        final hint = tester.getSize(find.byType(ToolHint));
        expect(hint.height, lessThan(30), reason: '$language $tab');
      }

      await expectOneLine(ToolTab.annotate);
      await expectOneLine(ToolTab.measure);
      await expectOneLine(ToolTab.f0);
      final gesture = language == 'es' ? 'dos dedos' : 'two fingers';
      expect(find.textContaining(gesture), findsOneWidget);
      c.newAnnotation();
      await expectOneLine(ToolTab.measure);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 200));
    }
  });

  testWidgets('the octave tools have different names', (tester) async {
    for (final (language, down, up) in [
      ('en', '−1 octave', '+1 octave'),
      ('es', '−1 octava', '+1 octava'),
    ]) {
      final c = longRecording();
      await pumpEditorScreen(
        tester,
        c,
        db: db,
        window: phone,
        language: language,
      );
      await showTab(tester, ToolTab.f0);
      expect(find.text(down), findsOneWidget);
      expect(find.text(up), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 200));
    }
  });

  testWidgets('keys have the names of a Spanish keyboard', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final c = longRecording();
    await pumpEditorScreen(tester, c, db: db, window: phone, language: 'es');
    await showTab(tester, ToolTab.annotate);
    expect(find.byTooltip(RegExp(r'\(Intro\)$')), findsOneWidget);
    expect(find.byTooltip(RegExp(r'\(Supr\)$')), findsOneWidget);
    debugDefaultTargetPlatformOverride = null;
  });
}
