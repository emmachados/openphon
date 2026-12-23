import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart' hide Interval;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:openphon/src/analysis/analysis_controller.dart';
import 'package:openphon/src/annotation/annotation_model.dart';
import 'package:openphon/src/data/database.dart';
import 'package:openphon/src/ui/analysis/readout_panel.dart';
import 'package:openphon/src/ui/analysis/spectrogram_view.dart';
import 'package:openphon/src/ui/analysis/tier_view.dart';
import 'package:openphon/src/ui/analysis/transport_bar.dart';

import 'analysis_harness.dart';

List<int> bounds(TestController c) => [
  for (final iv
      in (c.annotation!.doc.tiers.first as IntervalTierModel).intervals.skip(1))
    (iv.xmin * 1000).round(),
];
List<String> labels(TestController c) => [
  for (final iv
      in (c.annotation!.doc.tiers.first as IntervalTierModel).intervals)
    iv.text,
];

void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase.forTesting(NativeDatabase.memory()));
  tearDown(() => db.close());

  Future<TestController> open(
    WidgetTester tester, {
    Size window = const Size(1200, 900),
  }) async {
    final c = TestController(
      trackLoader: FakeTrackLoader(
        f0: candidates(
          times: frameTimes(5, step: 0.1),
          f0: List.filled(5, 200),
        ),
      ),
    );
    await pumpAnalysisView(tester, c, db: db, window: window);
    c.newAnnotation();
    c.setCursor(0.5);
    c.annotationInsertAtCursor();
    await tester.pump();
    return c;
  }

  Future<void> editLabel(WidgetTester tester, double frac) async {
    final r = tester.getRect(find.byType(TierView));
    final at = Offset(r.left + 44 + (r.width - 44) * frac, r.top + 18);
    await tester.tapAt(at, kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(at, kind: PointerDeviceKind.mouse);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(TextField), findsOneWidget);
  }

  testWidgets('Backspace in a label leaves the selected boundary', (
    tester,
  ) async {
    final c = await open(tester);
    c.annotationTap(0, 0.5, tolS: 0.01);
    await tester.pump();
    await editLabel(tester, 0.25);
    await tester.enterText(find.byType(TextField), 'ab');
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump();
    expect(bounds(c), [500]);
  });

  testWidgets('Enter in a label inserts no boundary', (tester) async {
    final c = await open(tester);
    c.setCursor(0.8);
    await tester.pump();
    await editLabel(tester, 0.25);
    await tester.enterText(find.byType(TextField), 'ab');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(bounds(c), [500]);
  });

  testWidgets('Ctrl+Z in a label leaves the boundaries', (tester) async {
    final c = await open(tester);
    await editLabel(tester, 0.25);
    await tester.enterText(find.byType(TextField), 'ab');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(bounds(c), [500]);
  });

  testWidgets('lifting the fingers of a pinch keeps the selection', (
    tester,
  ) async {
    final c = await open(tester, window: const Size(411, 800));
    c.setSelection(const TimeSelection(0.2, 0.3));
    await tester.pump();
    final r = tester.getRect(find.byType(SpectrogramView));
    final y = r.center.dy;
    final g1 = await tester.startGesture(
      Offset(180, y),
      kind: PointerDeviceKind.touch,
      pointer: 71,
    );
    final g2 = await tester.startGesture(
      Offset(260, y),
      kind: PointerDeviceKind.touch,
      pointer: 72,
    );
    for (var i = 0; i < 6; i++) {
      await g1.moveBy(const Offset(-15, 0));
      await g2.moveBy(const Offset(15, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await g2.up();
    await tester.pump(const Duration(milliseconds: 16));
    await g1.moveBy(const Offset(2, 0));
    await tester.pump(const Duration(milliseconds: 16));
    await g1.up();
    await tester.pump(const Duration(milliseconds: 200));
    expect(c.selection!.t0, 0.2);
    expect(c.selection!.t1, 0.3);
  });

  testWidgets('a tap on a tier shows no frequency', (tester) async {
    final c = await open(tester);
    c.setCursor(0.1, freqHz: 2500);
    await tester.pump();
    c.annotationTap(0, 0.9);
    await tester.pump();
    final texts = [
      for (final t in tester.widgetList<Text>(
        find.descendant(
          of: find.byType(ReadoutPanel),
          matching: find.byType(Text),
        ),
      ))
        t.data,
    ];
    expect(texts.first, isNot(contains('2500')));
  });

  testWidgets('Delete does not reach the boundaries from the F0 tab', (
    tester,
  ) async {
    final c = await open(tester);
    c.annotationTap(0, 0.5, tolS: 0.01);
    await tester.pump();
    await openTab(tester, 'F0');
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(bounds(c), [500]);
  });

  testWidgets('Enter on a focused button presses it', (tester) async {
    final c = await open(tester);
    c.setCursor(0.8);
    await tester.pump();
    final tab = find.descendant(
      of: find.byType(SegmentedButton<ToolTab>),
      matching: find.text('Measure'),
    );
    Focus.of(tester.element(tab)).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(bounds(c), [500]);
    expect(find.byTooltip('Voice report'), findsOneWidget);
  });

  testWidgets('shortcuts keep working after changing tab', (tester) async {
    final c = await open(tester);
    c.setCursor(0.8);
    await openTab(tester, 'Annotate');
    await tester.tap(
      find.byTooltip('Undo (Ctrl+Z)').evaluate().isEmpty
          ? find.byTooltip('Undo')
          : find.byTooltip('Undo (Ctrl+Z)'),
    );
    await tester.pump();
    await openTab(tester, 'View');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyY);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(bounds(c), [500]);
  });

  testWidgets('two quick candidate taps do not zoom out', (tester) async {
    final c = await open(tester);
    c.setViewport(0.0, 0.5);
    await openTab(tester, 'F0');
    await tester.pump(const Duration(milliseconds: 150));
    final g = ViewportGeometry.of(tester);
    final frac = (200 - c.pitchFloorHz) / (c.pitchCeilingHz - c.pitchFloorHz);
    await tester.tapAt(
      g.at(0.1, c.viewport, frac: frac),
      kind: PointerDeviceKind.touch,
    );
    await tester.pump(const Duration(milliseconds: 150));
    await tester.tapAt(
      g.at(0.12, c.viewport, frac: frac),
      kind: PointerDeviceKind.touch,
    );
    await tester.pump(const Duration(milliseconds: 400));
    expect(c.viewport.t1, 0.5);
  });

  testWidgets('F0 is not called unvoiced before it is known', (tester) async {
    final c = TestController(
      trackLoader: FakeTrackLoader()..pitchError = StateError('x'),
    );
    await pumpAnalysisView(tester, c, db: db);
    c.setCursor(0.5);
    await tester.pump();
    expect(find.text('F0 unvoiced'), findsNothing);
  });

  testWidgets('typing a label and pressing Enter commits only the label', (
    tester,
  ) async {
    final c = await open(tester);
    final r = tester.getRect(find.byType(TierView));
    Offset at(double f) => Offset(r.left + 44 + (r.width - 44) * f, r.top + 18);
    await tester.tapAt(at(0.2), kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 400));
    await editLabel(tester, 0.3);
    await tester.enterText(find.byType(TextField), 'ab');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.tapAt(at(0.9), kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 400));
    expect(bounds(c), [500]);
  });

  group('the line on the plots is where boundaries go', () {
    testWidgets('after a pause it is the cursor', (tester) async {
      final c = await open(tester);
      c.setCursor(0.2);
      await c.togglePlay();
      c.fakePlayback.position.value = const Duration(milliseconds: 800);
      await c.togglePlay();
      expect(c.cursorTimeS, 0.8);
      c.annotationInsertAtCursor();
      expect(bounds(c), [500, 800]);
    });

    testWidgets('while playing it is the sound', (tester) async {
      final c = await open(tester);
      c.setCursor(0.2);
      await c.togglePlay();
      c.fakePlayback.position.value = const Duration(milliseconds: 700);
      c.annotationInsertAtCursor();
      expect(bounds(c), [500, 700]);
      expect(c.cursorTimeS, 0.2);
    });

    testWidgets('a tap on a tier moves both', (tester) async {
      final c = await open(tester);
      c.annotationTap(0, 0.3);
      expect(c.fakePlayback.seeks.last, const Duration(milliseconds: 300));
    });
  });

  testWidgets('a new boundary is selected', (tester) async {
    final c = await open(tester);
    expect(c.annotationHit?.index, 1);
    c.setCursor(0.25);
    c.annotationInsertAtCursor();
    expect(c.annotationHit?.index, 1);
    c.annotationDeleteHit();
    expect(bounds(c), [500]);
  });

  testWidgets('undo during a drag drops the drag', (tester) async {
    final c = await open(tester);
    c.startAnnotationDrag(0, 1, isPoint: false);
    c.updateAnnotationDrag(0.6);
    c.annotationUndo();
    c.updateAnnotationDrag(0.7);
    c.endAnnotationDrag();
    expect(bounds(c), isEmpty);
  });

  testWidgets('undo with a finger still on a boundary', (tester) async {
    final c = await open(tester);
    final r = tester.getRect(find.byType(TierView));
    final x = r.left + 44 + (r.width - 44) * 0.5;
    final g = await tester.startGesture(Offset(x, r.top + 18));
    await g.moveBy(const Offset(40, 0));
    await tester.pump();
    expect(c.annotationDrag, isNotNull);
    c.annotationUndo();
    await tester.pump();
    await g.moveBy(const Offset(10, 0));
    await g.up();
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
    expect(bounds(c), isEmpty);
  });
}
